import AVFoundation
import CoreImage
import VideoToolbox
import os

struct VideoExportResult: Sendable {
    let url: URL
    let metadata: VideoMetadata
    let frames: Int
    /// Wall time for the whole export and for the frame loop alone. The difference is fixed setup and checking cost.
    let elapsedSeconds: Double
    let frameLoopSeconds: Double
}

/// Holds a video export between frames while the app is not active. EditorModel sets it.
final class ExportPause: Sendable {
    private struct State { var paused = false, wasPaused = false }
    private let state = OSAllocatedUnfairLock(initialState: State())
    var isPaused: Bool {
        get { state.withLock { $0.paused } }
        set { state.withLock { $0.paused = newValue; $0.wasPaused = $0.wasPaused || newValue } }
    }
    /// True once the export has waited. A writer that fails after that was most likely stopped by iOS.
    var wasPaused: Bool { state.withLock { $0.wasPaused } }
}

actor VideoExporter {
    /// How long an export waits at critical heat before it stops (12 Dec 2026, not measured).
    static let thermalWaitSeconds = 60
    private let restorationEngine = RestorationEngine()
    private let diagnostics: DiagnosticRecorder?
    /// Marine snow removal (ParticleFilter) before colour. SDR only: HDR was never measured. Off with the Original
    /// preset, which leaves the video as it is. docs/RestorationExperiments.md, D2: after colour it removes 65-87% of
    /// the drifting specks that colour leaves, and keeps 99.9% or more of small subjects.
    /// Off by default (Jake, 26 Oct 2026): on an iPhone 17 it made a 1080p export 70% slower and its peak memory
    /// 449 -> 1023 MB; 4K was 15% slower. It goes on when that cost is down to about +20% time and +100 MB.
    /// Planned work (docs/Roadmap.md, row 3.4), not dead code: VideoTests turn it on, and the app does not yet.
    private let removesParticles: Bool
    private let signposter = OSSignposter(subsystem: "com.underblue.app", category: "export")
    #if DEBUG
    private let logger = Logger(subsystem: "com.underblue.app", category: "video-performance")
    #endif

    /// Tests set this to make every audio track fail after its first sample.
    private let audioFault: Failure?
    /// The device heat. Tests pass their own.
    private let thermalState: @Sendable () -> ProcessInfo.ThermalState

    init(diagnostics: DiagnosticRecorder? = nil, removesParticles: Bool = false, audioFault: Failure? = nil,
         thermalState: @escaping @Sendable () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }) {
        self.thermalState = thermalState
        self.diagnostics = diagnostics
        self.removesParticles = removesParticles
        self.audioFault = audioFault
    }

    /// The audio error that stopped the writer. One per export: an exporter can run more than one.
    private final class AudioStop { var error: (any Error)? }

    /// `cooling` gets true when the export starts to wait for the device to cool, and false when it goes on.
    func export(url: URL, metadata: VideoMetadata, settings: FilterSettings, options: ExportOptions,
                restorationAnalysis: VideoRestorationAnalysis? = nil, pause: ExportPause? = nil,
                rotation: VideoRotation = .none,
                cooling: (@Sendable (Bool) async -> Void)? = nil,
                progress: @escaping @Sendable (Double) async -> Void) async throws -> VideoExportResult {
        let audioStop = AudioStop()
        do {
            return try await write(url: url, metadata: metadata, settings: settings, options: options,
                                   restorationAnalysis: restorationAnalysis, pause: pause, rotation: rotation,
                                   audioStop: audioStop, cooling: cooling, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A failed audio track stops the writer, and the video loop then sees only a stopped writer. Report the cause.
            throw audioStop.error ?? error
        }
    }

    private func write(url: URL, metadata: VideoMetadata, settings: FilterSettings, options: ExportOptions,
                       restorationAnalysis: VideoRestorationAnalysis?, pause: ExportPause?, rotation: VideoRotation,
                       audioStop: AudioStop, cooling: (@Sendable (Bool) async -> Void)?,
                       progress: @escaping @Sendable (Double) async -> Void) async throws -> VideoExportResult {
        let interval = signposter.beginInterval("Video export")
        let startedAt = Date()
        defer { signposter.endInterval("Video export", interval) }
        guard thermalState() != .critical else { throw Failure(kind: .thermal, domain: "UnderBlue", code: 0) }
        try Task.checkCancellation()
        let hdr = options.range == .hdr
        // The look is SDR only for now (docs/LUTPresets.md, L6).
        var settings = settings
        if hdr { settings.look = .zero }
        guard !hdr || metadata.hdrExportable else { throw UnderBlueError.unsupported }
        let restoration = settings.preset == .original ? nil : restorationAnalysis
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw UnderBlueError.unreadable }
        let duration = min(metadata.duration, options.durationLimit ?? metadata.duration)
        // `size` is the written file. Frames are corrected at `frameSize` (before the user's turn), then turned.
        // Restoration and the particle filter work on the frame as the analysis saw it.
        let size = options.size(for: rotation.applied(to: metadata.displaySize))
        let frameSize = rotation.applied(to: size)
        // One Core Image context per export, sized for this output (see memoryLimitMB).
        let engine = FilterEngine(memoryLimitMB: Self.memoryLimitMB(for: size))
        // Quick drops source frames by time; every other choice keeps them all.
        let frameStep = options.frameStep(sourceRate: metadata.frameRate)
        let outputRate = options.outputFrameRate(sourceRate: metadata.frameRate)
        var limiter = FrameRateLimiter(sourceRate: metadata.frameRate, step: frameStep)
        let bitrate = Self.bitrate(for: size, frameRate: outputRate, quality: options.quality,
                                   sourceBitRate: metadata.videoBitRate)
        try StorageCheck.require(bytes: Int64(Double(bitrate) / 8 * duration * 1.3))
        let target = try TemporaryFiles.makeExportURL(extension: "mov")
        var succeeded = false
        defer { if !succeeded { TemporaryFiles.remove(target) } }
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: target, fileType: .mov)
        // The capture date goes into the new file, or Photos files the clip under the export day.
        writer.metadata = await capturedMetadata(of: asset)
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        let colors = VideoColorPipeline.properties(hdr: hdr, pq: metadata.dynamicRange == .pq)
        // Every export is written as 10-bit HEVC Main10, SDR too (12 Dec 2026). The correction stretches the water's
        // narrow range, and at 8 bits a smooth blue gradient showed steps; 10 bits give it four times the levels.
        let pixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        // Apple Log is read as decoded 10-bit signal with no colour conversion; AppleLog.decode does the rest.
        // An HDR source exported as SDR is read at 10 bits too, so its tone-mapped gradients keep their levels.
        // An SDR source is read as 8-bit BGRA, as before: it has no more levels to keep.
        let log = metadata.appleLog
        let readFormat = hdr || log != nil || metadata.isHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        let toneMappedByComposition = metadata.isHDR && !hdr && log == nil
        let output: AVAssetReaderOutput
        if toneMappedByComposition {
            // Apple's compositor can tone-map PQ sources that direct decoder pixel transfer rejects.
            // It also matches the editor's SDR preview and retains variable source timing.
            var composition = try await AVVideoComposition.Configuration(for: asset)
            composition.sourceTrackIDForFrameTiming = track.trackID
            composition.colorPrimaries = colors[AVVideoColorPrimariesKey] as? String
            composition.colorTransferFunction = colors[AVVideoTransferFunctionKey] as? String
            composition.colorYCbCrMatrix = colors[AVVideoYCbCrMatrixKey] as? String
            let composed = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: readFormat,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]])
            composed.videoComposition = AVVideoComposition(configuration: composition)
            output = composed
        } else {
            var decoderSettings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: readFormat,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
            if !hdr && log == nil { decoderSettings[AVVideoColorPropertiesKey] = colors }
            output = AVAssetReaderTrackOutput(track: track, outputSettings: decoderSettings)
        }
        guard reader.canAdd(output) else { throw UnderBlueError.unsupported }
        let source = reader.outputProvider(for: output)
        let videoSettings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height), AVVideoColorPropertiesKey: colors,
            AVVideoCompressionPropertiesKey: VideoColorPipeline.compression(bitrate: bitrate, frameRate: outputRate)]
        guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else { throw UnderBlueError.unsupported }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        // Keep the source timescale. The default 1/600 s can round a last frame that starts
        // just before the end onto the end of the edit, so the file holds it but never shows it.
        let timescale = max(1, try await track.load(.naturalTimeScale))
        input.mediaTimeScale = timescale
        writer.movieTimeScale = timescale
        guard writer.canAdd(input) else { throw UnderBlueError.unsupported }
        guard let attributes = CVPixelBufferCreationAttributes(CVPixelBufferAttributes(rawAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](), kCVPixelBufferMetalCompatibilityKey as String: true]))
        else { throw UnderBlueError.exportFailed }
        let sink = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
        let end = CMTime(seconds: duration, preferredTimescale: timescale)
        reader.timeRange = CMTimeRange(start: .zero, end: end)
        let loopStartedAt = Date()
        var frames = 0
        // Keep every audio track, retaining original compressed samples and their timestamps.
        // Each audio track feeds the writer from its own task, as the receivers need: the writer interleaves the tracks,
        // so a video append can wait until audio arrives. The tasks run on this actor, so nothing leaves its isolation;
        // they take turns with the video loop at each await. A task group body could not use the writer (Swift 6 region
        // isolation). An audio task waits for `open`: a provider read before the reader starts ends the app (27 Oct 2026).
        var gates: [AsyncStream<Void>.Continuation] = []
        var audioTasks: [Task<Void, any Error>] = []
        defer { for task in audioTasks { task.cancel() } }
        for audioTrack in try await asset.loadTracks(withMediaType: .audio) {
            let format = try await audioTrack.load(.formatDescriptions).first
            let audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            guard reader.canAdd(audioOutput), writer.canAdd(audioInput) else { throw UnderBlueError.unsupported }
            let audioSource = reader.outputProvider(for: audioOutput)
            let audioSink = writer.inputReceiver(for: audioInput)
            let (ready, open) = AsyncStream<Void>.makeStream()
            gates.append(open)
            audioTasks.append(Task {
                // Using self keeps this task on the actor. Without it the task runs outside, and Swift 6 rejects `writer` here.
                _ = self
                do {
                    for await _ in ready {}
                    // Cancelled before the reader started (the video side failed): reading now would end the app.
                    try Task.checkCancellation()
                    while let sample = try await audioSource.next() {
                        try Task.checkCancellation()
                        if sample.sampleCount > 0 { try await audioSink.append(sample) }
                        if let audioFault { throw audioFault }
                    }
                    audioSink.finish()
                } catch {
                    // A track that stops without finish() leaves the writer waiting for it to interleave, and the video
                    // append and the buffer pool wait with it: the export never ends. Stopping the writer makes the
                    // video loop fail at its next status check; export() then reports the error kept here.
                    if writer.status == .writing {
                        if !(error is CancellationError) { audioStop.error = error }
                        writer.cancelWriting()
                    }
                    throw error
                }
            })
        }
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        try reader.start()
        for gate in gates { gate.finish() }
        // The particle filter returns each frame 3 frames later; `pending` holds what is ready to write.
        // Nil (HDR, Original, or kernels that failed to build) passes every frame straight through.
        let particles = removesParticles && !hdr && settings.preset != .original ? ParticleFilter(context: engine.context) : nil
        var pending: [ParticleFilter.Frame] = []
        var sourceDone = false
        var recordedRenderFallback = false
        var lastProgress = -1.0
        guard let pool = sink.pixelBufferPool else { throw UnderBlueError.exportFailed }
        // Made once: the same mark goes over every frame.
        let mark = options.watermark ? Watermark.mark(for: CGRect(origin: .zero, size: size)) : nil
        while true {
            try Task.checkCancellation()
            // Out of the foreground: no new GPU or encoder work. On an iPhone 17 the same writer went on after 16 s
            // in the background; after iOS suspended the app it had failed with -11847. While a 4K export waits, the
            // free memory comes back from 2132 to about 3200 MB within 5 s; clearCaches made no difference (31 Oct 2026).
            // Critical heat mid-export: wait for the phone to cool, up to a minute, instead of throwing away the frames
            // already written. A new export is still refused at critical (above). Not measured on a device.
            // Both waits share one loop: the app can leave the screen during the heat wait, so the pause is read again.
            var cooled = 0
            while true {
                while pause?.isPaused == true { try await Task.sleep(for: .milliseconds(50)) }
                guard frames % 30 == 0, thermalState() == .critical else { break }
                guard cooled < Self.thermalWaitSeconds else { throw Failure(kind: .thermal, domain: "UnderBlue", code: 0) }
                if cooled == 0 { await cooling?(true) }
                try await Task.sleep(for: .seconds(1))
                cooled += 1
            }
            if cooled > 0 { await cooling?(false) }
            guard writer.status == .writing, reader.status != .failed else { throw writer.error ?? reader.error ?? UnderBlueError.exportFailed }
            // Read until a frame is ready: up to 4 at the start, while the filter fills its look-ahead.
            // The end of the source flushes the filter.
            while pending.isEmpty && !sourceDone {
                guard let sample = try await source.next() else { sourceDone = true; pending += particles?.finish() ?? []; break }
                let time = sample.presentationTimeStamp
                guard time < end else { sourceDone = true; pending += particles?.finish() ?? []; break }
                // The reader still decodes a dropped frame; only the filter, render and encode are saved.
                guard limiter.keeps(time.seconds) else { continue }
                try autoreleasepool {
                    guard var decoded = sample.withUnsafeSampleBuffer({ CMSampleBufferGetImageBuffer($0).map { CIImage(cvPixelBuffer: $0) } })
                    else { throw UnderBlueError.unreadable }
                    if let log {
                        decoded = log.decode(decoded)
                        if !hdr { decoded = engine.sdr(decoded) }
                    }
                    let source = decoded.transformed(by: toneMappedByComposition ? .identity : metadata.ciTransform)
                    let oriented = source.transformed(by: CGAffineTransform(translationX: -source.extent.minX, y: -source.extent.minY))
                    let scaled = oriented.transformed(by: CGAffineTransform(scaleX: frameSize.width / oriented.extent.width, y: frameSize.height / oriented.extent.height))
                    if let particles {
                        if let ready = particles.push(scaled, at: time) { pending.append(ready) }
                    } else { pending.append(ParticleFilter.Frame(image: scaled, time: time)) }
                }
            }
            guard !pending.isEmpty else { break }
            let frame = pending.removeFirst()
            let destination = try await buffer(from: pool, writer: writer)
            destination.withUnsafeBuffer { VideoColorPipeline.tag($0, hdr: hdr, pq: metadata.dynamicRange == .pq) }
            // One autorelease pool per frame. Without it the memory grew about 3.7 MB per frame with the
            // restoration on (flat with preset Original): the 31 s whale shark clip (931 frames) passed 3 GB on
            // an iPhone 17 and the system ended the app. With the pool the footprint stays near 230 MB.
            var renderFellBack = false
            autoreleasepool {
                let image = restoration?.stabilised(frame.image, at: frame.time.seconds) ?? frame.image
                let fallback = engine.apply(image, settings: settings, lightDetail: false, coresWater: false)
                let corrected: CIImage
                if let moment = restoration?.moment(at: frame.time.seconds) {
                    do {
                        corrected = try restorationEngine.combined(image, moment: moment, settings: settings,
                                                                    filter: engine, preservesHDR: hdr)
                    } catch {
                        corrected = fallback
                        renderFellBack = true
                    }
                } else { corrected = fallback }
                // The mark goes on after the turn, so it sits in the same corner of every output.
                let turned = rotation.apply(corrected)
                let output = mark?.composited(over: turned) ?? turned
                destination.withUnsafeBuffer {
                    engine.context.render(output, to: $0, bounds: CGRect(origin: .zero, size: size),
                                          colorSpace: VideoColorPipeline.colorSpace(hdr: hdr, pq: metadata.dynamicRange == .pq))
                }
            }
            try await sink.append(CVReadOnlyPixelBuffer(destination), with: frame.time)
            if renderFellBack, !recordedRenderFallback, let diagnostics {
                recordedRenderFallback = true
                await diagnostics.record(.restorationFallback(.videoRender), operation: .videoRestoration)
            }
            frames += 1
            if frames.isMultiple(of: 300) { engine.context.clearCaches() }
            let fraction = min(0.99, max(0, frame.time.seconds / duration))
            if fraction - lastProgress >= 0.01 { lastProgress = fraction; await progress(fraction) }
        }
        sink.finish()
        for task in audioTasks { try await task.value }
        let frameLoopSeconds = Date().timeIntervalSince(loopStartedAt)
        try Task.checkCancellation()
        guard frames > 0, reader.status != .failed else { throw reader.error ?? UnderBlueError.unreadable }
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? UnderBlueError.exportFailed }
        let result = try await OutputValidator().validate(target, source: metadata, options: options, rotation: rotation, expectedFrames: frames)
        await progress(1)
        #if DEBUG
        let elapsed = max(0.001, Date().timeIntervalSince(startedAt))
        logger.debug("frames=\(frames) seconds=\(elapsed) exportFPS=\(Double(frames) / elapsed) millisecondsPerFrame=\(elapsed * 1000 / Double(max(1, frames)))")
        #endif
        succeeded = true
        return VideoExportResult(url: target, metadata: result, frames: frames,
                                 elapsedSeconds: Date().timeIntervalSince(startedAt), frameLoopSeconds: frameLoopSeconds)
    }

    /// The source's capture date and camera, written as QuickTime metadata, so Photos files the corrected clip by the
    /// dive and not by the day it was exported. Location is left out on purpose, as for photos (README); nothing else
    /// of the source's metadata is copied.
    private func capturedMetadata(of asset: AVURLAsset) async -> [AVMetadataItem] {
        let found = ((try? await asset.load(.metadata)) ?? []) + ((try? await asset.load(.commonMetadata)) ?? [])
        let wanted: [(AVMetadataIdentifier, [AVMetadataIdentifier])] = [
            (.quickTimeMetadataCreationDate, [.quickTimeMetadataCreationDate, .commonIdentifierCreationDate]),
            (.quickTimeMetadataMake, [.quickTimeMetadataMake, .commonIdentifierMake]),
            (.quickTimeMetadataModel, [.quickTimeMetadataModel, .commonIdentifierModel]),
        ]
        var items: [AVMetadataItem] = []
        for (target, sources) in wanted {
            var value: String?
            for identifier in sources where value == nil {
                for item in AVMetadataItem.metadataItems(from: found, filteredByIdentifier: identifier) where value == nil {
                    if let text = try? await item.load(.stringValue), !text.isEmpty { value = text }
                    else if let date = try? await item.load(.dateValue) { value = date.ISO8601Format() }
                }
            }
            guard let value else { continue }
            let item = AVMutableMetadataItem()
            item.identifier = target
            item.value = value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            items.append(item)
        }
        return items
    }

    /// A buffer for the next frame. At most 6 frames wait in the encoder: past that the pool gives none, and the frame
    /// waits for one, as before the receiver API. Any other pool error fails the export, and so does a writer that
    /// stopped while the frame waits (an audio track failed): its encoder would never free a buffer.
    private func buffer(from pool: CVMutablePixelBuffer.Pool, writer: AVAssetWriter) async throws -> CVMutablePixelBuffer {
        while true {
            do { return try pool.makeMutablePixelBuffer(.init(allocationThreshold: 6)) }
            catch let error as NSError where error.code == Int(kCVReturnWouldExceedAllocationThreshold) {
                guard writer.status == .writing else { throw writer.error ?? UnderBlueError.exportFailed }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    /// Free memory that Core Image must leave alone. The rest of an export (decoder, encoder, frame buffers)
    /// took about 190 MB on an iPhone 17 at 4K. With 80% of the free memory given to Core Image instead, the
    /// free memory fell to 11 MB (22 Oct 2026, docs/PerformanceMeasurement.md). An export renders only in the
    /// foreground (it waits in the background), so the free memory does not drop suddenly.
    static let memoryReserveMB = 512

    /// The memory that is free now: what the system still lets this app use on an iPhone, the free and
    /// reclaimable memory of the Mac. The simulator has no app memory limit and `os_proc_available_memory`
    /// gave 0 there (iOS 26.5, 9 Nov 2026), so `memoryShortage` always reported a shortage. It reads the Mac instead.
    static func availableMemoryBytes() -> UInt64 {
        #if os(iOS) && !targetEnvironment(simulator)
        UInt64(os_proc_available_memory())
        #else
        SystemMemoryProbe().availableBytes()
        #endif
    }

    /// The smallest Core Image memory limit that gives the same pixels as a large limit: 768 MB at 4K,
    /// scaled by the pixel count. Measured at 4K on a Mac and on an iPhone 17: 768 MB and above gave
    /// identical frames; 640 MB and below changed about 0.016% of the bytes by up to 2 levels
    /// (22 Oct 2026, docs/PerformanceMeasurement.md). The speed also drops below it.
    /// The export never uses a smaller limit, so the picture does not depend on how much memory is free.
    static func minimumLimitMB(for size: CGSize) -> Int {
        Int((size.width * size.height * 768 / (3840 * 2160)).rounded(.up))
    }

    /// The Core Image memory limit for an output size: 130 bytes per pixel (4K gets about 1 GiB, where the
    /// speed stops rising). On an iPhone it is also at most the free memory minus `memoryReserveMB`, but never
    /// below `minimumLimitMB`: when the free memory is too small for that, `memoryShortage` stops the start
    /// before this runs. On a Mac nothing ends the app for lack of memory, and a limit that followed the free
    /// memory would change the pixels from one video of a batch to the next, so the limit stays fixed.
    /// Nil keeps the system default (256 MB), which is enough up to 1080p.
    /// Measured on a Mac at 720p, 1080p and 4K, and on an iPhone 17 at 4K (docs/PerformanceMeasurement.md).
    static func memoryLimitMB(for size: CGSize, availableBytes: UInt64 = VideoExporter.availableMemoryBytes()) -> Int? {
        let wanted = wantedLimitMB(for: size)
        guard wanted > 300 else { return nil }
        #if os(iOS)
        let allowed = Int(availableBytes / 1_048_576) - memoryReserveMB
        return max(min(wanted, allowed), minimumLimitMB(for: size))
        #else
        return wanted
        #endif
    }

    /// Free memory that a video export of this output size needs before it starts. 4K was measured on an
    /// iPhone 17: it finished with 1236 MB free and the app was ended with about 980 MB free (22 Oct 2026,
    /// docs/PerformanceMeasurement.md). Other sizes scale with the pixel count; they are estimates, not measured.
    /// When the export sets a limit, it is never less than the smallest limit plus the reserve, so a started
    /// export always gets a full limit. Small outputs use the system default and have no such floor.
    static func requiredAvailableMB(for size: CGSize) -> Int {
        let estimate = 300 + Int((size.width * size.height * 1000 / (3840 * 2160)).rounded(.up))
        guard coreImageLimitApplies(to: size) else { return estimate }
        return max(estimate, minimumLimitMB(for: size) + memoryReserveMB)
    }

    /// Outputs above this size need a limit set; below it the system default is enough.
    private static func coreImageLimitApplies(to size: CGSize) -> Bool {
        wantedLimitMB(for: size) > 300
    }

    private static func wantedLimitMB(for size: CGSize) -> Int {
        Int((size.width * size.height * 130 / 1_048_576).rounded(.up))
    }

    struct MemoryShortage: Equatable, Sendable {
        let availableMB: Int
        let neededMB: Int
    }

    /// Nil when enough memory is free to start. Otherwise the free and the needed amount, for the
    /// "close other apps" message.
    static func memoryShortage(outputSize: CGSize, availableMB: Int = Int(VideoExporter.availableMemoryBytes() / 1_048_576)) -> MemoryShortage? {
        let needed = requiredAvailableMB(for: outputSize)
        return availableMB < needed ? MemoryShortage(availableMB: availableMB, neededMB: needed) : nil
    }

    /// The video bitrate. Standard is the rule from before 10 Nov 2026: 0.12 bits per pixel per frame, 6 to 100 Mbps.
    /// The quality level scales it, and the 100 Mbps cap stays. It also stays at or below the source's average bitrate
    /// times the level (Jake, 10 Nov 2026): a re-encode cannot add detail the source does not have, so a 0.1 Mbps
    /// source no longer becomes a 6 Mbps file. HEVC needs fewer bits than H.264 for the same picture.
    static func bitrate(for size: CGSize, frameRate: Float, quality: ExportOptions.Quality, sourceBitRate: Double? = nil) -> Int {
        let standard = min(100_000_000, max(6_000_000, size.width * size.height * Double(max(24, frameRate)) * 0.12))
        var level = standard * quality.bitrateFactor
        if let sourceBitRate, sourceBitRate > 0 { level = min(level, sourceBitRate * quality.bitrateFactor) }
        return Int(min(100_000_000, level))
    }

    /// Exports the first second with the real pipeline, for the time estimate when this device has no saved speed.
    func probe(url: URL, metadata: VideoMetadata, settings: FilterSettings, options: ExportOptions,
               restorationAnalysis: VideoRestorationAnalysis?) async throws -> ExportSpeed.Sample {
        var probe = options
        probe.durationLimit = min(1, min(metadata.duration, options.durationLimit ?? metadata.duration))
        let result = try await export(url: url, metadata: metadata, settings: settings, options: probe,
                                      restorationAnalysis: restorationAnalysis) { _ in }
        TemporaryFiles.remove(result.url)
        guard let sample = ExportSpeed.Sample(result, outputSize: probe.size(for: metadata.displaySize)) else {
            throw UnderBlueError.exportFailed
        }
        return sample
    }
}
