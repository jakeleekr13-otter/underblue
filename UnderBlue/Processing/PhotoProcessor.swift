import CoreImage
import ImageIO
import Vision
import UniformTypeIdentifiers
import os

enum PhotoPipelineVariant: String, CaseIterable, Sendable {
    case original, current, restoration, combined

    #if DEBUG
    static var selected: Self {
        let prefix = "--photo-pipeline="
        guard let value = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) })?.dropFirst(prefix.count),
              let variant = Self(rawValue: String(value)) else { return .combined }
        return variant
    }
    #endif
}

/// The precise model is not on the device yet (PreciseModelLoader). The picker waits, and there is no lift.
enum SubjectModelError: Error, Equatable { case notReady }

actor PhotoProcessor {
    let engine: FilterEngine
    private let diagnostics: DiagnosticRecorder?
    private let depthEstimator = DepthEstimator()
    private let waterEstimator = WaterModelEstimator()
    private let restorationEngine = RestorationEngine()
    private let photoHDR = PhotoHDR()
    private struct Prepared { let analysis: WaterAnalysis; let plan: RestorationPlan? }
    /// Orbs per photo (PhotoOrbs), found on first use while the Labs switch is on. Nil inside: none found.
    private var orbs: [URL: PhotoOrbs?] = [:]
    /// Keyed by photo so a batch can switch between photos without repeating depth analysis.
    private var prepared: [URL: Prepared] = [:]
    /// The analysis running for a URL. A second caller waits for it instead of starting the depth model again, and a
    /// caller's cancellation (a newer preview) no longer throws away work the next call needs. forget(_:) stops it.
    private var preparing: [URL: (id: UUID, task: Task<Prepared, Error>)] = [:]
    /// The pickable subject groups per photo. Made on the first request, because Vision runs again for them.
    /// A photo with no subject is stored as nil, so it is not tried twice.
    private var candidates: [URL: SubjectCandidates?] = [:]
    /// Tier maps per photo, nil when a photo has none. Made once: they do not follow the preset.
    private var tierMaps: [URL: SubjectTiers?] = [:]
    /// Recent previews before the LUT look and the turn, rendered into buffers, newest first.
    /// Both steps come last in preview(), so a pad drag or a turn only redoes them, not the whole correction.
    /// More than one is kept because the batch screen renders its 400 px thumbnails and a 1600 px detail through
    /// one processor: with a single slot each pushed the other out and every thumbnail refresh rendered again.
    /// `orbs` is the Labs orb switch, read at render time; the base must follow it. A precise model that arrives
    /// changes Auto's lift without changing the key, so the editor calls `invalidatePreview()` then.
    private struct PreviewBaseKey: Equatable {
        let url: URL; let original: Bool; let settings: FilterSettings; let maxPixel: CGFloat; let subjects: SubjectChoice
        let orbs: Bool
    }
    private var previewBases: [(key: PreviewBaseKey, image: CIImage)] = []
    /// The kept bases hold at most this many pixels in all: two 3200 px previews (an original and a corrected one,
    /// about 110 MB at 8 bytes per pixel), the most the single slots held before.
    private static let previewBasePixels: CGFloat = 2 * 3200 * 2134
    private var recordedRenderFallback = false
    private var recordedKernelFallback = false
    #if DEBUG
    private let logger = Logger(subsystem: "com.underblue.app", category: "photo-restoration")
    #endif

    /// `memoryLimitMB` is the Core Image memory target for one render (FilterEngine). Nil keeps the system default.
    init(diagnostics: DiagnosticRecorder? = nil, memoryLimitMB: Int? = nil) {
        self.diagnostics = diagnostics
        engine = FilterEngine(memoryLimitMB: memoryLimitMB)
    }

    /// Frees Core Image's cached data for this processor (CIContext.clearCaches).
    func clearCaches() { engine.context.clearCaches(); previewBases = [] }
    /// Drops the cached preview bases, so the next preview renders again. For a change the key cannot see:
    /// the precise model arriving (Auto's lift), or the Labs orb switch.
    func invalidatePreview() { previewBases = [] }

    func open(_ url: URL) throws -> CIImage {
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true { return try openRAW(url) }
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true, .expandToHDR: true]),
              image.extent.width > 0, image.extent.height > 0 else { throw UnderBlueError.unreadable }
        return image
    }
    /// Camera RAW needs CIRAWFilter. On iOS, CIImage(contentsOf:) returned only the small embedded
    /// preview (1616 px long side for a 5472 px Sony ARW). The filter's default output is Apple's standard
    /// SDR rendering, upright. A RAW this device can't decode is reported as unsupported, not exported small.
    /// The photo decoded at most `maxPixel` on its long side, for a save made smaller when memory is low. Decoding at the
    /// small size keeps the full-size decode out of memory: with a full decode scaled down, a 48 MP photo reduced to 38 MP
    /// ended the app with 2024 MB free (iPhone 17, 15 Dec 2026). HDR stays: on a 48 MP photo with a gain map the small
    /// decode had headroom 3.336, the full one 3.334 (Mac).
    func open(_ url: URL, maxPixel: CGFloat) throws -> CIImage {
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true {
            guard let filter = CIRAWFilter(imageURL: url) else { throw UnderBlueError.unsupported }
            let size = filter.nativeSize
            filter.scaleFactor = Float(min(1, maxPixel / max(size.width, size.height)))
            guard let image = filter.outputImage, image.extent.width > 0, image.extent.height > 0 else { throw UnderBlueError.unsupported }
            return image
        }
        let options: [CFString: Any] = [kCGImageSourceThumbnailMaxPixelSize: maxPixel, kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw UnderBlueError.unreadable }
        let image = CIImage(cgImage: decoded, options: [.expandToHDR: true])
        return decoded.contentHeadroom > 1 ? image.settingContentHeadroom(decoded.contentHeadroom) : image
    }
    private func openRAW(_ url: URL) throws -> CIImage {
        guard let image = CIRAWFilter(imageURL: url)?.outputImage, image.extent.width > 0, image.extent.height > 0 else {
            throw UnderBlueError.unsupported
        }
        return image
    }

    /// The image Vision reads. For a RAW it is the camera's embedded preview, upright. Only the subject
    /// search uses it. The colour correction still runs on the neutral RAW rendering. The masks are in
    /// 0 to 1 coordinates, so the smaller size does not matter. On the RAW rendering Vision found the
    /// two white fish on DSC03545 and lost the divers, at every size tried. On the preview it found
    /// the divers, as on the camera's JPEG: share 0.0252 against 0.0255. The size was not the cause:
    /// the JPEG at 1616 px gave 0.0248 (24 Oct 2026).
    private func visionImage(_ url: URL, source: CIImage) throws -> CIImage {
        guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true,
              let filter = CIRAWFilter(imageURL: url), let preview = filter.previewImage,
              preview.extent.width > 0, preview.extent.height > 0 else { return source }
        let upright = preview.oriented(filter.orientation)
        // A preview with another shape is a crop or a thumbnail strip. Its masks would not line up.
        let a = upright.extent.width / upright.extent.height, b = source.extent.width / source.extent.height
        guard abs(a - b) / b < 0.02 else { return source }
        return engine.sdr(upright)
    }

    func analyze(_ url: URL) async throws -> WaterAnalysis {
        let source = engine.sdr(try open(url))
        return try await prepare(url: url, source: source).analysis
    }
    /// The groups the user can pick from, or nil when Vision finds no usable subject.
    func subjectCandidates(_ url: URL) async throws -> SubjectCandidates? {
        if let known = candidates[url] { return known }
        try Task.checkCancellation()
        // On 27 the groups need the precise model. Until it is on the device the picker waits and there is
        // no lift. Nothing is cached, so the next call after the download builds the groups.
        if #available(iOS 27, macOS 27, *) {
            guard case .ready = await SubjectMask.preciseModelStatus() else { throw SubjectModelError.notReady }
        }
        let seen = try visionImage(url, source: engine.sdr(try open(url)))
        var found = SubjectCandidates.estimate(seen)
        if #available(iOS 27, macOS 27, *), let coarse = found { found = await precise(coarse, image: seen) }
        candidates[url] = .some(found)
        return found
    }

    /// Each group's mask from the precise segmentation, seeded by the group's box. Manual picking only
    /// makes sense with the precise mask (Jake, 24 Oct 2026). A group whose segmentation fails is left out.
    /// The coarse mask is never used instead: its lift is the one Jake rejected (E23). Nil when every
    /// group fails. A neighbour inside a group's box was not pulled in on r07 and aquafix_20
    /// (subject-lift session, 24 Oct 2026).
    @available(iOS 27, macOS 27, *)
    private func precise(_ coarse: SubjectCandidates, image: CIImage) async -> SubjectCandidates? {
        var kept: [SubjectGroup] = [], masks: [SubjectMask] = []
        for group in coarse.groups {
            let b = group.bounds
            // Vision's normalized space has its origin at the bottom left.
            let box = NormalizedRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
            guard let mask = await SubjectMask.precise(image, box: box, context: engine.context) else { continue }
            kept.append(group); masks.append(mask)
        }
        guard !kept.isEmpty else { return nil }
        return SubjectCandidates(width: coarse.width, height: coarse.height, groups: kept, merged: coarse.merged)
            .replacingMasks(masks)
    }

    /// Manual mode: the subject under a press at `point` (0...1, top left origin), on the image Vision reads,
    /// so its grid matches the Semi-auto groups. One request with the seed alone, so the added-points trap does
    /// not apply (docs/ManualSubject.md). About 0.1-0.25 s on an iPhone 17 (R8). Nil when nothing is found.
    func pressMask(_ url: URL, at point: CGPoint) async throws -> SubjectMask? {
        try Task.checkCancellation()
        guard #available(iOS 27, macOS 27, *) else { return nil }
        guard case .ready = await SubjectMask.preciseModelStatus() else { throw SubjectModelError.notReady }
        let seen = try visionImage(url, source: engine.sdr(try open(url)))
        let seed = NormalizedPoint(x: min(1, max(0, point.x)), y: 1 - min(1, max(0, point.y)))
        guard let mask = await SubjectMask.precise(seen, point: seed, context: engine.context),
              mask.values.contains(where: { $0 > 0.5 }) else { return nil }
        return mask
    }
    /// Tiers two and three on the candidates' grid: the soft map the lift reads and the picker's outline.
    /// Nil without a plan (no depth fit), or when no region is left. Made once per photo with Natural's
    /// correction, so a preset change does not move the regions. Preview and export make the same map.
    func subjectTiers(_ url: URL) async throws -> SubjectTiers? {
        if let known = tierMaps[url] { return known }
        try Task.checkCancellation()
        let source = engine.sdr(try open(url))
        let prepared = try await prepare(url: url, source: source)
        guard let plan = prepared.plan else { tierMaps[url] = .some(nil); return nil }
        let settings = FilterSettings(preset: .natural, intensity: FilterSettings.defaultIntensity,
                                      analysis: prepared.analysis, adjustments: .zero)
        // A fixed grid: the precise groups are on a 2048 grid, and the CPU work grows with the area.
        let long = max(source.extent.width, source.extent.height)
        let width = Int((source.extent.width / long * CGFloat(SubjectCandidates.drawingSide)).rounded())
        let height = Int((source.extent.height / long * CGFloat(SubjectCandidates.drawingSide)).rounded())
        guard width > 1, height > 1 else { return nil }
        let small = source.transformed(by: CGAffineTransform(scaleX: CGFloat(width) / source.extent.width,
                                                             y: CGFloat(height) / source.extent.height),
                                       highQualityDownsample: true)
        let current = restorationEngine.corrections(settings: settings, plan: plan).current
        guard let share = engine.waterShare(small, correction: current),
              let transmission = restorationEngine.contrastTransmission(small, plan: plan) else { return nil }
        // The share is in alpha. Red holds luminance times the share (UnderBlueCalmShare).
        let shareValues = SubjectTiers.channel(share, 3, width: width, height: height, context: engine.context)
        let tValues = SubjectTiers.channel(transmission, 0, width: width, height: height, context: engine.context)
        let map = plan.depth
        let depthData = map.values.withUnsafeBytes { Data($0) }
        let depthImage = CIImage(bitmapData: depthData, bytesPerRow: map.width * MemoryLayout<Float>.size,
                                 size: CGSize(width: map.width, height: map.height), format: .Rf, colorSpace: nil)
        let depthValues = SubjectTiers.channel(depthImage, 0, width: width, height: height, context: engine.context)
        let c = engine.context
        let red = SubjectTiers.channel(small, 0, width: width, height: height, context: c)
        let green = SubjectTiers.channel(small, 1, width: width, height: height, context: c)
        let blue = SubjectTiers.channel(small, 2, width: width, height: height, context: c)
        let luma = (0..<(width * height)).map { i in pow(max(0, 0.2126 * red[i] + 0.7152 * green[i] + 0.0722 * blue[i]), 1 / 2.2) }
        let made = SubjectTiers.make(waterShare: shareValues, transmission: tValues, depth: depthValues,
                                     texture: SubjectTiers.texture(luma: luma, width: width, height: height),
                                     width: width, height: height)
        let tiers = made?.isEmpty == false ? made : nil
        tierMaps[url] = .some(tiers)
        return tiers
    }

    /// The plan for a subject choice, with the tier map on the lift when the lift is on.
    private func plan(for url: URL, source: CIImage, subjects: SubjectChoice) async throws -> RestorationPlan? {
        let base = try await prepare(url: url, source: source).plan
        let auto = subjects == .auto ? try await autoLiftMask(url) : nil
        var plan = Self.applying(subjects, to: base, autoLift: auto)
        if plan?.subjectLift != nil, let tiers = try await subjectTiers(url) {
            var off: Set<Int> = []
            if case .picked(_, let tiersOff, _) = subjects { off = tiersOff }
            // The same pieces as the picker: outside every group. Preview and export build them alike.
            var pieces: SubjectTiers.Pieces?
            if !off.isEmpty, let found = try? await subjectCandidates(url) {
                pieces = tiers.pieces(excluding: found.mask(picking: Set(found.groups.map(\.id))))
            }
            plan?.subjectLift?.tiers = tiers.map(excluding: off, pieces: pieces)
        }
        return plan
    }
    /// `rotation` turns only the finished image. Analysis, subjects and orbs stay on the file's own orientation.
    func preview(_ url: URL, settings: FilterSettings, original: Bool, maxPixel: CGFloat = 1600,
                 subjects: SubjectChoice = .off, rotation: VideoRotation = .none) async throws -> CGImage {
        try Task.checkCancellation()
        var plain = settings
        plain.look = .zero
        let key = PreviewBaseKey(url: url, original: original, settings: original ? FilterSettings() : plain, maxPixel: maxPixel,
                                 subjects: original ? .off : subjects, orbs: !original && PhotoOrbs.isEnabled())
        let base: CIImage
        if let index = previewBases.firstIndex(where: { $0.key == key }) {
            base = previewBases.remove(at: index).image
            previewBases.insert((key, base), at: 0)
        } else {
            let source = engine.sdr(try open(url))
            let plan = original ? nil : try await plan(for: url, source: source, subjects: subjects)
            let small = FilterEngine.downscaled(source, maxPixel: maxPixel)
            let chosen = Self.settings(plain, for: subjects) { engine.analyze(source, subjects: $0) }
            let made = original ? small : processed(cleaned(small, source: source, url: url, settings: chosen, plan: plan),
                                                    settings: chosen, plan: plan)
            try Task.checkCancellation()
            base = engine.materializedIfLarge(made, above: 0)
            keepPreviewBase(key, base)
        }
        let result = rotation.apply(original ? base : LookTable.applied(to: base, settings: settings))
        guard let rendered = engine.context.createCGImage(result, from: result.extent, format: .RGBA8, colorSpace: FilterEngine.photoSpace) else { throw UnderBlueError.unreadable }
        return rendered
    }
    /// Newest first. Bases of the same photo, side and size with other settings are replaced, so a slider drag does not
    /// fill the cache; older entries go once the pixel budget is spent.
    private func keepPreviewBase(_ key: PreviewBaseKey, _ image: CIImage) {
        previewBases.removeAll { $0.key.url == key.url && $0.key.original == key.original && $0.key.maxPixel == key.maxPixel }
        previewBases.insert((key, image), at: 0)
        var pixels: CGFloat = 0
        previewBases = previewBases.enumerated().filter { index, entry in
            pixels += entry.image.extent.width * entry.image.extent.height
            return index == 0 || pixels <= Self.previewBasePixels
        }.map(\.element)
    }
    /// Headroom above SDR white. Above 1, the photo can export as HDR. RAW opens as SDR.
    func headroom(_ url: URL) throws -> Float { try open(url).contentHeadroom }

    /// `keepHDR` adds a gain map when the source is HDR. SDR sources always export SDR.
    /// Quality is 1 in both formats. Below it, ImageIO wrote JPEG with half-resolution colour (4:2:0).
    /// In both formats, quality 0.95 to 0.99 barely changed the error (measured 28 Sep 2026).
    /// A JPEG source is already compressed, so each save must add as little loss as possible.
    func export(_ url: URL, settings: FilterSettings, keepHDR: Bool = false,
                format: ExportOptions.PhotoFormat = .jpeg, subjects: SubjectChoice = .off, watermark: Bool = false,
                rotation: VideoRotation = .none, minimumPixels: Int? = nil) async throws -> URL {
        try Task.checkCancellation()
        // Read before the open: opening a 48 MP file took about 190 MB for a moment, so the size chosen after it fell
        // below the one the notice before the save named (PhotoProcessor.reducedSize; iPhone 17, 15 Dec 2026).
        let freeBeforeOpen = VideoExporter.availableMemoryBytes()
        var original = try open(url)
        // A large photo needs free memory of 1000 MiB plus 40 bytes per pixel (fullSizeNeed). The previous export's memory
        // can take seconds to come back; the next 48 MP export, started at once, was killed for memory (iPhone 17,
        // 26 Oct 2026). So free what this processor keeps, and wait for the rest.
        let pixels = Int(original.extent.width) * Int(original.extent.height)
        // A caller's strip size (StripRenderTests) stays; the low-memory paths below set their own.
        var strips = FilterEngine.stripPixels
        Self.mark?("opened")
        if pixels > FilterEngine.materializeAbove {
            let needed = Self.fullSizeNeed(pixels)
            if VideoExporter.availableMemoryBytes() < needed { clearCaches() }
            #if os(iOS)
            for _ in 0..<150 where VideoExporter.availableMemoryBytes() < needed { try await Task.sleep(for: .milliseconds(100)) }
            Self.mark?("waited")
            if VideoExporter.availableMemoryBytes() >= needed {
                // Enough memory: the normal save, with or without the Labs switch.
            } else if Self.fullSizeEnabled() {
                // Labs (Jake, 16 Dec 2026): full size in strips instead of a smaller photo. Below about 2 GB free a 48 MP
                // save was ended by the system in 5 of 5 runs; the switch's text says so.
                strips = Self.fullSizeStripPixels
            } else {
                // Still too little: the render would end the app with no message. Save a smaller photo instead, or say so
                // when not even the smallest size fits.
                // A smaller photo only when the user agreed to it, and never smaller than the size the notice named
                // (`minimumPixels`; nil: no notice was shown). Otherwise the memory message (Jake, 16 Dec 2026).
                guard let minimumPixels,
                      let fit = Self.exportPixels(for: pixels, free: max(freeBeforeOpen, VideoExporter.availableMemoryBytes())),
                      fit >= minimumPixels else {
                    throw Failure(kind: .memoryPressure, domain: "UnderBlue", code: 0)
                }
                let side = max(original.extent.width, original.extent.height) * (Double(fit) / Double(pixels)).squareRoot()
                original = try open(url, maxPixel: side.rounded(.down))
                strips = Self.fullSizeStripPixels
                Self.mark?("reduced open")
            }
            #else
            // macOS swaps to disk instead of ending the app, so the save goes on after 3 s (Jake, 13 Dec 2026).
            for _ in 0..<30 where VideoExporter.availableMemoryBytes() < needed { try await Task.sleep(for: .milliseconds(100)) }
            #endif
        }
        let failure = FilterEngine.RenderFailure()
        let output = try await FilterEngine.$renderFailure.withValue(failure) {
            try await FilterEngine.$stripPixels.withValue(strips) {
                try await render(url, original: original, pixels: pixels, settings: settings, keepHDR: keepHDR, format: format,
                                 subjects: subjects, watermark: watermark, rotation: rotation)
            }
        }
        if failure.failed { TemporaryFiles.remove(output); throw UnderBlueError.exportFailed }
        return output
    }

    /// The render and write of export, after the memory check. `original` may be the photo made smaller.
    private func render(_ url: URL, original: CIImage, pixels: Int, settings: FilterSettings, keepHDR: Bool,
                        format: ExportOptions.PhotoFormat, subjects: SubjectChoice, watermark: Bool,
                        rotation: VideoRotation) async throws -> URL {
        // A RAW is decoded once into a buffer, and the correction reads that. With the RAW decode inside the render,
        // a 20 MP ARW (RX100 V, 5472 x 3648) failed on the iPhone 17: "failure to allocate intermediate"
        // (8 Dec 2026). So a RAW of any size is decoded first.
        let isRAW = UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true
        // So is every large photo since 13 Dec 2026: a 48 MP HEIC failed the same way, and a 24.5 MP export used less memory.
        // A large photo made smaller keeps the cuts of a large one. Without them, a 48 MP photo saved at 8.5 or 13.9 MP
        // rendered the whole correction in the file write, and the app was ended there with 820 and 1180 MB still free
        // (iPhone 17, 15 Dec 2026).
        let cut = pixels > FilterEngine.materializeAbove ? 0 : FilterEngine.materializeAbove
        let source = engine.materializedIfLarge(engine.sdr(original), above: isRAW ? 0 : cut)
        Self.mark?("source")
        FilterEngine.roiProbe?("<source>", source)
        let plan = try await plan(for: url, source: source, subjects: subjects)
        Self.mark?("plan")
        // The rest runs synchronously in its own autorelease pool. Core Image's objects (and the big buffers a 48 MP render
        // holds) were otherwise freed only later, so the next export started 2.4 GB higher and was killed for memory
        // (iPhone 17, 26 Oct 2026).
        defer { if pixels > FilterEngine.materializeAbove { engine.context.clearCaches() } }
        return try autoreleasepool {
            // In a pool and a closure of its own: the correction's buffers (780 MB at 48 MP) are freed before the file is written.
            let image = autoreleasepool { () -> CIImage in
                let chosen = Self.settings(settings, for: subjects) { engine.analyze(source, subjects: $0) }
                // The turn comes before the watermark, so the mark sits in the corner of the turned photo.
                let corrected = rotation.apply(processed(cleaned(source, source: source, url: url, settings: chosen, plan: plan),
                                                         settings: chosen, plan: plan))
                let marked = watermark ? Watermark.apply(to: corrected) : corrected
                // The gain map needs the whole photo in one piece. With the correction still in that render, a 48 MP photo got
                // an empty map and was black on an HDR screen, with only a Core Image log line (iPhone 17, 13 Dec 2026). So the
                // result of a large photo is rendered into a buffer first. A higher memory limit instead broke 12 to 28 MP.
                // SDR too: with 1308 MB free, a 24.5 MP photo was saved only this way.
                FilterEngine.roiProbe?("result (before its cut)", marked)
                PhotoProcessor.mark?("before result")
                let made = engine.materializedIfLarge(marked, above: cut)
                Self.mark?("result")
                return made
            }
            // The SDR image in the file is the normal export. The HDR version (PhotoHDR) becomes its gain map.
            var hdr: CIImage?
            if keepHDR, original.contentHeadroom > 1 {
                // The HDR kernel reads the three images pixel by pixel, so all three need the same turn.
                guard let expanded = photoHDR.reexpand(image, original: rotation.apply(original), toneMapped: rotation.apply(source))
                else { throw UnderBlueError.exportFailed }
                hdr = expanded
            }
            Self.mark?("before write")
            let tagged = image.settingProperties(Self.metadata(from: url))
            guard let hdr else { return try write(tagged, hdr: nil, format: format) }
            // An SDR photo is better than none, or than a black one.
            do { return try write(tagged, hdr: hdr, format: format) } catch {
                try Task.checkCancellation()
                return try write(tagged, hdr: nil, format: format)
            }
        }
    }

    private func write(_ image: CIImage, hdr: CIImage?, format: ExportOptions.PhotoFormat) throws -> URL {
        let target = try TemporaryFiles.makeExportURL(extension: format.fileExtension)
        do {
            var options: [CIImageRepresentationOption: Any] = [Self.quality: 1.0]
            if let hdr { options[.hdrImage] = hdr }
            switch format {
            case .jpeg:
                try engine.context.writeJPEGRepresentation(of: image, to: target, colorSpace: FilterEngine.photoSpace, options: options)
            case .heic:
                try engine.context.writeHEIF10Representation(of: image, to: target, colorSpace: FilterEngine.photoSpace, options: options)
            }
            try Task.checkCancellation()
            try Self.check(target, format: format, size: image.extent.size, hdr: hdr != nil, context: engine.context)
            return target
        } catch { TemporaryFiles.remove(target); throw error }
    }

    private static let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
    /// Free memory a normal full-size save above FilterEngine.materializeAbove needs: 1000 MiB plus 40 bytes per pixel, so
    /// 1935 MiB at 24.5 MP and 2861 MiB at 48.8 MP. iPhone 17, Release, 16 Dec 2026, kernel footprint peaks over the start:
    /// a 24.5 MP HDR HEIC used 1426 MiB and 48.8 MP HDR JPEGs 2351-2410 MiB in a fresh app, about 500 MiB plus 40 bytes per
    /// pixel. Right after another 48 MP save, the same save peaked 64 MiB under the 3376 MiB limit (about 250 MiB more), so
    /// the base has that margin too. The rule before (56 bytes per pixel, 1309 MiB at 24.5 MP) let a 24.5 MP save start with
    /// 1525 MiB free, and it peaked 99 MiB under the limit. With less memory the photo is saved smaller (exportPixels).
    static let fullSizeBaseBytes: UInt64 = 1000 << 20
    static let fullSizeBytesPerPixel: UInt64 = 40
    static func fullSizeNeed(_ pixels: Int) -> UInt64 { fullSizeBaseBytes + UInt64(pixels) * fullSizeBytesPerPixel }
    /// The smallest size a large photo is reduced to when memory is low; it needs about 890 MB free. Below it, the save
    /// stops with the memory message, as before. With the buffers between wide stages (FilterEngine.stripCut), reduced
    /// saves finished from 913 to 2023 MB free, 48 MP SDR and HDR, JPEG and HEIC (iPhone 17, 16 Dec 2026). On 15 Dec,
    /// before those buffers, most reduced saves below 1.6 GB free ended the app (docs/Verification.md).
    static let smallestReducedPixels = 8_000_000
    /// Free memory a photo made smaller needs: reducedBytesPerPixel of its own size, plus reducedMargin. iPhone 17, 48 MP
    /// JPEG, 15 Dec 2026: reduced to 17.1 MP from 1223 MB free, it used 1185 MB at its peak (68 bytes per pixel, the open
    /// of the file included) and was saved; the same from 1202 MB free ended the app. A 13 MP save from 1011 MB ended it.
    static let reducedBytesPerPixel: UInt64 = 64
    static let reducedMargin: UInt64 = 400 << 20
    /// The pixel count a photo of `pixels` can be saved at with `free` bytes free: its own, or less when memory is low
    /// (Jake, 15 Dec 2026: a smaller photo is better than no photo). Nil when not even smallestReducedPixels fits.
    static func exportPixels(for pixels: Int, free: UInt64) -> Int? {
        guard pixels > FilterEngine.materializeAbove else { return pixels }
        let fit = free > reducedMargin ? Int((free - reducedMargin) / reducedBytesPerPixel) : 0
        if free >= fullSizeNeed(pixels) || fit >= pixels { return pixels }
        return fit >= smallestReducedPixels ? fit : nil
    }
    /// For the notice before a save (Jake, 15 Dec 2026: tell the user before the save starts): the size this photo
    /// would be saved at now, when that is smaller than its own. iPhone only, and not with the Labs full-size save.
    nonisolated static func reducedSize(for url: URL) -> (pixels: Int, reduced: Int)? {
        #if os(iOS)
        guard !fullSizeEnabled(), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int,
              let fit = exportPixels(for: w * h, free: VideoExporter.availableMemoryBytes()), fit < w * h else { return nil }
        return (w * h, fit)
        #else
        return nil
        #endif
    }
    /// The Labs switch (Help, iPhone): a large photo is always saved at full size, rendered in strips through temporary
    /// files. Slower. iPhone 17, 48 MP JPEG, 15 Dec 2026: saved with 2002 MB free in 17.7 s; the normal render was ended
    /// by the system at 2028 MB. With less free memory the app can still be ended (Jake accepted this for Labs).
    static let fullSizeKey = "photoExport.fullSize"
    nonisolated static func fullSizeEnabled(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: fullSizeKey) }
    /// Pixels per strip of the Labs full-size save: about 500 rows at 48 MP. The only size measured on the device.
    static let fullSizeStripPixels = 4_000_000
    /// Probe marks for LowMemoryExportTests (stage footprints). Remove before this branch ships.
    nonisolated(unsafe) static var mark: ((String) -> Void)?

    private static func mean(_ image: CIImage, _ context: CIContext) -> Float {
        let average = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: image.extent)])
        guard let output = average?.outputImage else { return 0 }
        var pixel = [Float](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: FilterEngine.workingSpace)
        return (pixel[0] + pixel[1] + pixel[2]) / 3
    }

    /// A file reaches the user only if it opens at full size in the chosen format. HEIC must hold 10 bits,
    /// and an HDR export its gain map with headroom above SDR white.
    private static func check(_ url: URL, format: ExportOptions.PhotoFormat, size: CGSize, hdr: Bool, context: CIContext) throws {
        guard let file = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(file) == 1,
              CGImageSourceGetType(file) as String? == format.type.identifier,
              let decoded = CGImageSourceCreateImageAtIndex(file, 0, nil),
              decoded.width == Int(size.width.rounded()), decoded.height == Int(size.height.rounded()),
              format == .jpeg || (CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any])?[kCGImagePropertyDepth] as? Int == 10
        else { throw UnderBlueError.invalidOutput }
        guard hdr else { return }
        guard CGImageSourceCopyAuxiliaryDataInfoAtIndex(file, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil,
              let expanded = CIImage(contentsOf: url, options: [.expandToHDR: true]), expanded.contentHeadroom > 1,
              let base = CIImage(contentsOf: url)
        else { throw UnderBlueError.invalidOutput }
        // An empty gain map has headroom too, but the photo is black on an HDR screen. So compare the mean brightness.
        // A nearly black photo says nothing.
        let sdrMean = mean(base, context), hdrMean = mean(expanded, context)
        guard sdrMean < 0.001 || hdrMean > sdrMean * 0.2 else { throw UnderBlueError.invalidOutput }
    }

    /// Orientation is baked into the pixels, so it is written as 1. The source's capture details are kept: EXIF
    /// (dates with their time-zone offsets, exposure, lens) and the camera's make and model, so a corrected photo sits
    /// next to its original in Photos. Left out on purpose: location (README), pixel dimensions, the EXIF colour space
    /// (the output carries its own Display P3 profile), maker notes, thumbnails and source gain maps.
    private static func metadata(from url: URL) -> [CFString: Any] {
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let original = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return properties }
        if var exif = original[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            for key in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace] {
                exif[key] = nil
            }
            properties[kCGImagePropertyExifDictionary] = exif
        }
        if let aux = original[kCGImagePropertyExifAuxDictionary] { properties[kCGImagePropertyExifAuxDictionary] = aux }
        if let tiff = original[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            var kept: [CFString: Any] = [kCGImagePropertyTIFFOrientation: 1]
            for key in [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime,
                        kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright] { kept[key] = tiff[key] }
            properties[kCGImagePropertyTIFFDictionary] = kept
        }
        return properties
    }

    #if DEBUG
    /// LLDB/tests can render all four variants without adding temporary production UI.
    func comparisonPreviews(_ url: URL, settings: FilterSettings) async throws -> [PhotoPipelineVariant: CGImage] {
        let source = engine.sdr(try open(url))
        let plan = try await prepare(url: url, source: source).plan
        let small = FilterEngine.downscaled(source, maxPixel: 1600)
        var result: [PhotoPipelineVariant: CGImage] = [:]
        for variant in PhotoPipelineVariant.allCases {
            let image = processed(cleaned(small, source: source, url: url, settings: settings, plan: plan), settings: settings,
                                  plan: plan, debugVariant: variant)
            if let rendered = engine.context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: FilterEngine.photoSpace) {
                result[variant] = rendered
            }
        }
        return result
    }
    #endif

    /// Drops a photo's cached analysis once it leaves the session.
    func forget(_ url: URL) { preparing[url]?.task.cancel(); preparing[url] = nil; prepared[url] = nil; candidates[url] = nil; tierMaps[url] = nil; orbs[url] = nil }

    /// The white reference trusts what sits on a subject (FilterEngine.analyze). With picked subjects it
    /// reads the picks, so a group the user cleared is not a subject there either (Jake, 24 Oct 2026).
    /// `analyze` measures the photo with a mask. It samples 48 px, so it is cheap. Auto keeps the
    /// caller's analysis, which `prepare` made with the automatic mask.
    static func settings(_ settings: FilterSettings, for choice: SubjectChoice,
                         analyze: (SubjectMask?) -> WaterAnalysis) -> FilterSettings {
        guard case .picked(let mask, _, _) = choice else { return settings }
        var chosen = settings
        chosen.analysis = analyze(mask)
        return chosen
    }

    /// The one place a subject choice meets the plan, so preview and export get the same mask.
    /// A photo with no mask is not routed differently (liftDark is for video only).
    /// The lift is a Labs feature for 27 (Jake, 24 Oct 2026). Off: no lift, and the veil keeps the automatic
    /// mask, as main ships. Auto: the lift on `autoLift`, all the groups. Picked: the picks for the veil and the lift,
    /// at the user's strength. Strength 0 keeps the picks for the veil and drops the lift.
    static func applying(_ choice: SubjectChoice, to plan: RestorationPlan?, autoLift: SubjectMask? = nil) -> RestorationPlan? {
        guard var plan else { return nil }
        switch choice {
        case .off: plan.subjectLift = nil
        case .auto: plan.subjectLift = autoLift.map { SubjectLift(mask: $0) }
        case .picked(let mask, _, let strength):
            plan.subjectMask = mask
            plan.subjectLift = mask.flatMap { SubjectLift(mask: $0).scaled(strength) }
        }
        return plan
    }

    /// Auto's lift mask: every group, precise on 27, so Auto looks like Manual with all groups picked.
    /// It takes the lift's cap: the veil's 0.25 rejects a reef that is the photo's subject (E2).
    private func autoLiftMask(_ url: URL) async throws -> SubjectMask? {
        #if DEBUG
        // UB_NO_LIFT runs the photo path with no lift, as the control for a device check.
        if ProcessInfo.processInfo.environment["UB_NO_LIFT"] != nil { return nil }
        #endif
        let found: SubjectCandidates?
        do { found = try await subjectCandidates(url) } catch SubjectModelError.notReady { return nil }
        guard let found, let all = found.mask(picking: Set(found.groups.map(\.id))) else { return nil }
        let share = all.values.reduce(0, +) / Float(all.values.count)
        return share >= SubjectMask.minimumShare && share <= SubjectMask.liftMaximumShare ? all : nil
    }

    private func prepare(url: URL, source: CIImage) async throws -> Prepared {
        if let cached = prepared[url] { return cached }
        let task: Task<Prepared, Error>
        if let running = preparing[url] {
            task = running.task
        } else {
            let id = UUID()
            task = Task {
                defer { if preparing[url]?.id == id { preparing[url] = nil } }
                return try await prepareNow(url: url, source: source)
            }
            preparing[url] = (id, task)
        }
        // A cancelled caller still waits for the shared work to end; its own result is then dropped here.
        let result = try await task.value
        try Task.checkCancellation()
        return result
    }

    private func prepareNow(url: URL, source: CIImage) async throws -> Prepared {
        // The mask comes first: the white reference trusts what sits on a subject (FilterEngine.analyze).
        let seen = try visionImage(url, source: source)
        let subjects = SubjectMask.estimate(seen)
        let analysis = engine.analyze(source, subjects: subjects)
        #if DEBUG
        logger.debug("current values(natural): \(ColorCorrection.make(analysis: analysis, preset: .natural).logDescription, privacy: .public)")
        #endif
        if let diagnostics {
            // A real measurement never equals .neutral; it means no usable pixels were found.
            if analysis == .neutral {
                await diagnostics.record(.restorationFallback(.photoNoUsablePixels), operation: .photoRestoration)
            }
            // A missing finishing kernel silently weakens every output, so report it once per processor.
            if !engine.finishingKernelAvailable, !recordedKernelFallback {
                recordedKernelFallback = true
                await diagnostics.record(.restorationFallback(.finishKernel), operation: .photoRestoration)
            }
        }
        recordedRenderFallback = false
        var restorationPlan: RestorationPlan?
        do {
            let depth = try await depthEstimator.estimate(image: source, sourceURL: url)
            try Task.checkCancellation()
            var plan = try waterEstimator.estimate(image: source, depth: depth, legacy: analysis, context: engine.context)
            var natural = FilterSettings()
            natural.analysis = analysis
            plan = WaterModelEstimator.flatteningOpenWater(plan, image: source,
                                                           correction: restorationEngine.corrections(settings: natural, plan: plan).current,
                                                           filter: engine)
            plan.subjectMask = subjects
            plan = restorationEngine.measuringResidualCast(plan, image: source, filter: engine)
            restorationPlan = plan
            #if DEBUG
            logger.debug("Binf=(\(plan.backscatterInfinity.x),\(plan.backscatterInfinity.y),\(plan.backscatterInfinity.z)) betaD=(\(plan.betaDirect.x),\(plan.betaDirect.y),\(plan.betaDirect.z)) betaB=(\(plan.betaBackscatter.x),\(plan.betaBackscatter.y),\(plan.betaBackscatter.z)) confidence=\(plan.confidence) floorPixels=\(plan.transmissionFloorPixelPercentage)% maxGainPixels=\(plan.maximumGainPixelPercentage)%")
            logger.debug("restored values(natural): \(ColorCorrection.make(analysis: analysis, preset: .natural, plan: plan).logDescription, privacy: .public)")
            #endif
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Depth/model/fitting failures deliberately preserve the shipping UnderBlue result.
            if let diagnostics {
                let failure = (error as? RestorationError).map { Failure.restorationFallback(.photoAnalysis, cause: $0) }
                    ?? .restorationFallback(.photoAnalysis)
                await diagnostics.record(failure, operation: .photoRestoration)
            }
            #if DEBUG
            logger.debug("Depth-aware restoration unavailable; using current UnderBlue correction")
            #endif
        }
        let result = Prepared(analysis: analysis, plan: restorationPlan)
        // forget(_:) cancelled this run: the photo is gone, so nothing is kept.
        try Task.checkCancellation()
        prepared[url] = result
        return result
    }

    /// `image` (`source` or a smaller copy) with the photo's orbs taken off (PhotoOrbs), before colour. Only while
    /// the Labs switch is on; the Original preset leaves it as it is. Found once per photo on the full source, so
    /// preview and export take off the same spots. Needs the plan's depth and subjects.
    private func cleaned(_ image: CIImage, source: CIImage, url: URL, settings: FilterSettings, plan: RestorationPlan?) -> CIImage {
        guard settings.preset != .original, PhotoOrbs.isEnabled(), let plan, let analysis = prepared[url]?.analysis else { return image }
        if orbs[url] == nil {
            let correction = restorationEngine.corrections(settings: FilterSettings(preset: .natural, analysis: analysis), plan: plan).current
            let detectionImage = FilterEngine.downscaled(source, maxPixel: PhotoOrbs.detectionSize)
            let found = PhotoOrbs.detect(source, share: engine.waterShare(detectionImage, correction: correction),
                                         subjects: plan.subjectMask, depth: plan.depth, context: engine.context)
            orbs[url] = .some(found)
            #if DEBUG
            logger.debug("photo orbs found: \(found?.count ?? 0)")
            #endif
        }
        guard let found = orbs[url] ?? nil else { return image }
        return found.applied(to: image)
    }

    private func processed(_ source: CIImage, settings: FilterSettings, plan: RestorationPlan?,
                           debugVariant: PhotoPipelineVariant? = nil) -> CIImage {
        // The plain correction is built only where it is the result. Above FilterEngine.materializeAbove, building it
        // renders the photo at full size (materializedIfLarge): about 390 MB at 48 MP that the restoration path,
        // which builds its own, never used.
        let current = { self.engine.apply(source, settings: settings) }
        #if DEBUG
        let variant = debugVariant ?? PhotoPipelineVariant.selected
        #else
        let variant = PhotoPipelineVariant.combined
        #endif
        if variant == .original { return source }
        if variant == .current { return current() }
        guard let plan else { return current() }
        do {
            if variant == .restoration {
                return engine.blend(source, try restorationEngine.restore(source, plan: plan), amount: plan.confidence)
            }
            // The one colour entry point shared with video preview and export. Low-confidence fits
            // approach the exact existing UnderBlue output.
            return try restorationEngine.combined(source, plan: plan, settings: settings, filter: engine,
                                                  subjectLift: plan.subjectLift)
        } catch {
            if !recordedRenderFallback, let diagnostics {
                recordedRenderFallback = true
                Task { await diagnostics.record(.restorationFallback(.photoRender), operation: .photoRestoration) }
            }
            #if DEBUG
            logger.debug("Restoration render failed; using current UnderBlue correction")
            #endif
            return current()
        }
    }
}
