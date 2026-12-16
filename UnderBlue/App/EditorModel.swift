import SwiftUI
import AVFoundation

@MainActor @Observable
final class EditorModel {
    let diagnostics: DiagnosticRecorder
    let media: ImportedMedia
    let photos: PhotoProcessor
    private let adjustmentStore: CustomAdjustmentsStore
    /// The saved Custom sliders are written back on every change.
    var settings = FilterSettings() {
        didSet { if settings.adjustments != oldValue.adjustments { adjustmentStore.save(settings.adjustments) } }
    }
    var preview: CGImage?
    /// True while a photo preview render runs. The newest render owns it, so a cancelled one does not clear it.
    private(set) var previewRendering = false
    private var renderToken = 0
    var originalPreview: CGImage?
    /// The newest original render owns originalPreview, as renderToken does for preview.
    private var originalToken = 0
    /// The zoom re-render, so a newer one or close() can stop it.
    private var detailTask: Task<Void, Never>?
    /// Long side of the photo preview. It doubles once the user zooms in, so fine detail stays sharp.
    private(set) var previewMaxPixel: CGFloat = 1600
    private var detailPreviewBlocked = false
    var comparing = false
    /// Which subjects the correction protects. Auto until the user opens the picker. One model per photo.
    private(set) var subjects = SubjectSelection()
    /// The "Pick subjects manually" switch. Saved on the device, off by default. Turning it off returns the photo to Auto.
    var subjectPickerEnabled: Bool {
        didSet {
            guard subjectPickerEnabled != oldValue else { return }
            subjectStore.save(subjectPickerEnabled)
            if subjectPickerEnabled { PreciseModelLoader.shared.start() }
            if !subjectPickerEnabled { subjects.useAuto() }
        }
    }
    private let subjectStore: SubjectPickerStore
    /// What preview and export receive. The lift is a Labs feature: with the switch off there is none.
    var subjectChoice: SubjectChoice { subjectPickerEnabled && !saveWithoutEmphasis ? subjects.choice : .off }
    /// Set when Save waits for the precise model. Jake (24 Oct 2026): with Labs on, a photo is not saved
    /// before the model is ready. The way out is to save once without subject emphasis.
    var modelNotReadyForSave = false
    /// The user chose to save this photo without subject emphasis while the model was not ready.
    private(set) var saveWithoutEmphasis = false
    /// Save is blocked: Labs is on, the item is a photo, and the precise model is not ready.
    var saveNeedsModel: Bool {
        media.kind == .photo && subjectPickerEnabled && !saveWithoutEmphasis && !PreciseModelLoader.shared.isReady
    }
    func saveAnywayWithoutEmphasis(purchases: PurchaseStore, trial: TrialStore) async {
        saveWithoutEmphasis = true
        modelNotReadyForSave = false
        await refreshPreview()
        await requestExport(purchases: purchases, trial: trial)
    }
    var player: AVPlayer?
    var clipPlaying = false
    private var clipStart: CMTime?
    private var clipObserver: Any?
    static let clipSeconds = 3.0
    /// From this length on, the editor warns that analysis and export take longer.
    static let longVideoSeconds = 45.0
    var metadata: VideoMetadata?
    /// The user's turn on top of the file's orientation, for a video or a photo. The preview and the export both use it.
    var rotation = VideoRotation.none
    func rotate() { rotation = rotation.next }
    /// A new turn: a photo renders its original preview (Compare) again too, then the corrected one.
    func rotationChanged() async {
        if media.kind == .photo {
            do {
                try await renderOriginal(maxPixel: previewMaxPixel)
            } catch is CancellationError { return } catch { report(error, operation: .preview) }
        }
        await refreshPreview()
    }
    var isLongVideo: Bool { (metadata?.duration ?? 0) >= Self.longVideoSeconds }
    var videoAnalysis: VideoRestorationAnalysis?
    var capability = ExportCapability.photo
    let video: VideoExporter
    let videoPreview: VideoPreview
    let previewSettings = PreviewSettings()
    private let formatStore: PhotoFormatStore
    /// The chosen photo format is saved on every change, for the next photo and the batch screen.
    var options = ExportOptions() {
        didSet { if options.photoFormat != oldValue.photoFormat { formatStore.save(options.photoFormat) } }
    }
    var showExportOptions = false
    var estimates: [ExportOptions.Resolution: Double] = [:]
    var estimating = false
    private var estimateTask: Task<Void, Never>?
    private let estimator = VideoExporter()
    private let speedStore = ExportSpeedStore()
    var optionsDismissing = false
    var showPro = false
    /// Shown on the Pro screen, for example when the next free export is hours away.
    var proReason: String?
    private let backgroundTask = BackgroundTask()
    private var exportPause = ExportPause()
    /// The video export waits for the iPhone to cool. The progress card says so.
    private(set) var exportCooling = false
    /// This export waited for heat at least once, so its speed says nothing about the next one.
    private var exportCooled = false
    private var cancellationNotice = String(localized: "Export cancelled")
    var completedURL: URL?
    /// Set by a save to Photos: the next notice to close may ask for a rating (ReviewPrompt).
    var offersReview = false
    /// Fixed when the export finishes, so the name matches the look that was exported.
    private var completedName: String?
    /// A free export keeps its trial reservation until the file is in Photos. Save commits it. Discard and
    /// closing the editor give it back, so a file the person never got does not use the trial (Jake, 4 Nov 2026).
    private var completedTrial: (store: TrialStore, kind: ImportedMedia.Kind)?
    var saving = false
    var loading = true
    /// True while scene analysis (depth + water model) runs. Export waits for it, so the file matches the preview.
    var analyzing = false
    var ready = false
    /// Why the media did not open. The editor shows it with Try again instead of a black preview (flow review 6.11).
    private(set) var loadFailure: String?
    var previewPaused = false
    private var previewFailures = 0
    private var previewGeneration = PreviewGeneration()
    var exporting = false
    var progress: Double = 0
    var error: String? { didSet { if error == nil { errorNeedsSettings = false } } }
    /// True when `error` is a Photos permission error. The save alert then offers Open Settings (flow review 6.14).
    private(set) var errorNeedsSettings = false
    var notice: String?
    var exportTask: Task<Void, Never>?
    init(media: ImportedMedia, diagnostics: DiagnosticRecorder, adjustmentStore: CustomAdjustmentsStore = .init(),
         formatStore: PhotoFormatStore = .init(), subjectStore: SubjectPickerStore = .init()) {
        self.subjectStore = subjectStore
        subjectPickerEnabled = subjectStore.load()
        self.media = media
        self.diagnostics = diagnostics
        self.adjustmentStore = adjustmentStore
        self.formatStore = formatStore
        photos = PhotoProcessor(diagnostics: diagnostics)
        video = VideoExporter(diagnostics: diagnostics)
        videoPreview = VideoPreview(diagnostics: diagnostics, pixelRateBudget: VideoPreview.phonePixelRateBudget)
        settings.adjustments = adjustmentStore.load()
        options.photoFormat = formatStore.load()
        if subjectPickerEnabled { PreciseModelLoader.shared.start() }
    }
    func load() async {
        defer { loading = false; analyzing = false }
        do {
            if media.kind == .photo {
                analyzing = true
                settings.analysis = try await photos.analyze(media.url)
                capability = .photo(headroom: try await photos.headroom(media.url))
                // HDR photos keep HDR by default. A gain-map JPEG still shows as SDR where HDR isn't supported.
                if capability.hdrAvailable { options.range = .hdr }
                analyzing = false
                try await renderOriginal(maxPixel: nil)
                await refreshPreview()
            } else {
                let metadata = try await SafeReadRetry().run(operation: .inspection) { try await MediaInspector().inspect(media.url) }
                self.metadata = metadata
                // The first frame shows the original until the analysis is done. Before it the filter has no
                // analysis, and its look differed from playback and export (Jake, 30 Oct 2026).
                previewSettings.update(settings, comparing: true)
                player = AVPlayer(playerItem: try await videoPreview.item(media.url, settings: previewSettings, rotation: rotation))
                ready = true
                // Show the first frame immediately. Device benchmarking and depth analysis continue
                // without keeping the editor behind "Opening…". Playback stays blocked until they finish.
                loading = false
                analyzing = true
                player?.pause()
                capability = await ExportCapability.evaluate(url: media.url, metadata: metadata)
                // The video is already open and playing here. A failed scene analysis only loses the
                // scene correction, so record it as a restoration fallback, not as "couldn't open".
                let analysis: VideoRestorationAnalysis
                do {
                    analysis = try await videoPreview.analyze(media.url, metadata: metadata)
                } catch is CancellationError { return } catch {
                    let fallback = Failure.restorationFallback(.videoSceneAnalysis)
                    Task { await diagnostics.record(fallback, operation: .videoRestoration) }
                    if notice == nil { notice = fallback.message }
                    // The preview leaves the original and shows the filter without the scene correction.
                    analyzing = false
                    await refreshPreview()
                    return
                }
                videoAnalysis = analysis
                settings.analysis = analysis.legacyAnalysis
                previewSettings.update(settings, comparing: comparing)
                if let item = player?.currentItem {
                    let generation = previewGeneration.begin()
                    do {
                        let composition = try await videoPreview.composition(asset: item.asset,
                                                                             settings: previewSettings,
                                                                             analysis: analysis, rotation: rotation)
                        if previewGeneration.accepts(generation) {
                            item.videoComposition = composition
                            // A paused player keeps the frame it drew before the analysis, so the still frame
                            // showed another look than playback and export. Draw it again (as MacModel does).
                            if let player, player.rate == 0 {
                                await player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
                            }
                        }
                    } catch is CancellationError { return } catch { report(error, operation: .preview) }
                }
            }
            ready = media.kind == .photo ? preview != nil : player != nil
            // A photo whose first preview failed has nothing to show either. Show its error in place, not as an alert.
            if !ready, !Task.isCancelled {
                loadFailure = error ?? Failure.classify(UnderBlueError.unreadable, operation: .inspection).message
                error = nil
            }
        } catch is CancellationError { } catch {
            let failure = Failure.classify(error, operation: .inspection)
            guard failure.kind != .cancelled else { return }
            Task { await diagnostics.record(failure, operation: .inspection) }
            loadFailure = failure.message
        }
    }
    /// The Try again button after a failed open: runs the whole open again.
    func retryLoad() async {
        loadFailure = nil; error = nil
        previewFailures = 0; previewPaused = false
        loading = true
        await load()
    }
    func refreshPreview() async {
        guard !previewPaused else { return }
        guard media.kind == .photo else {
            // Until the scene analysis arrives the preview shows the original (see load()).
            previewSettings.update(settings, comparing: comparing || (analyzing && videoAnalysis == nil))
            let generation = previewGeneration.begin()
            // Without a scene analysis (it failed) the preview still follows the preset and intensity.
            guard let player, let item = player.currentItem else { return }
            do {
                let composition = try await videoPreview.composition(asset: item.asset, settings: previewSettings,
                                                                     analysis: videoAnalysis, rotation: rotation)
                try Task.checkCancellation()
                guard previewGeneration.accepts(generation) else { return }
                item.videoComposition = composition
                if player.rate == 0 {
                    await player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
                }
                previewFailures = 0
            } catch is CancellationError { } catch {
                previewFailures += 1
                if previewFailures >= 3 { previewPaused = true }
                report(error, operation: .preview)
            }
            return
        }
        renderToken += 1
        let token = renderToken
        previewRendering = true
        defer { if token == renderToken { previewRendering = false } }
        do {
            let rendered = try await photos.preview(media.url, settings: settings, original: false, maxPixel: previewMaxPixel,
                                                    subjects: subjectChoice, rotation: rotation)
            try Task.checkCancellation()
            // A slower, older render (a 3200 px zoom render behind a slider move) must not replace a newer one.
            guard token == renderToken else { return }
            preview = rendered
            previewFailures = 0
        } catch is CancellationError { } catch {
            previewFailures += 1
            if previewFailures >= 3 { previewPaused = true }
            report(error, operation: .preview)
        }
    }
    /// Plays a short segment from the current position, then returns to its start
    /// so presets and Compare can be judged on the same frames.
    func playClip() async {
        guard let player, let metadata, !exporting else { return }
        stopClip(rewind: false)
        var start = player.currentTime().seconds
        if !start.isFinite || start + Self.clipSeconds > metadata.duration { start = max(0, metadata.duration - Self.clipSeconds) }
        let startTime = CMTime(seconds: start, preferredTimescale: 600)
        let endTime = CMTime(seconds: min(metadata.duration, start + Self.clipSeconds), preferredTimescale: 600)
        await player.seek(to: startTime, toleranceBefore: .zero, toleranceAfter: .zero)
        clipStart = startTime
        clipObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: endTime)], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.stopClip(rewind: true) }
        }
        clipPlaying = true
        player.play()
    }
    func stopClip(rewind: Bool) {
        guard let player else { return }
        if let clipObserver { player.removeTimeObserver(clipObserver) }
        clipObserver = nil
        guard clipPlaying else { return }
        clipPlaying = false
        player.pause()
        if rewind, let clipStart { player.seek(to: clipStart, toleranceBefore: .zero, toleranceAfter: .zero) }
        clipStart = nil
    }
    func requestExport(purchases: PurchaseStore, trial: TrialStore) async {
        if saveNeedsModel { modelNotReadyForSave = true; PreciseModelLoader.shared.start(); return }
        await purchases.refreshEntitlement()
        if !purchases.isPro {
            trial.retryIfUnavailable()
            guard trial.available else { report(UnderBlueError.trialUnavailable); return }
            guard trial.canExport(media.kind) else { proReason = trial.waitReason(media.kind); showPro = true; return }
        }
        options.applyTrial(!purchases.isPro)
        showExportOptions = true
    }
    /// Estimates each resolution the user can pick: the frame count times this device's saved time per frame
    /// (`ExportSpeed`, roadmap 7.4). Shown at once, with no export. With no saved speed yet, one 1080p probe runs first.
    /// The probe is a real export. A 2K 120 fps probe took 370-570 MB on an iPhone 17, and started with 344 MB free
    /// it ended the app process (9 Nov 2026). So it runs only when its export could start (`probeFits`).
    func estimateExportTimes(pro: Bool) {
        estimateTask?.cancel()
        estimates = [:]
        estimating = false
        guard let metadata, !exporting else { return }
        let base = options
        let kind = Self.speedKind(settings: settings, options: base)
        if let sample = speedStore.load(kind) {
            fillEstimates(sample, base: base, metadata: metadata, pro: pro)
            return
        }
        var probeOptions = base
        probeOptions.resolution = .hd
        guard Self.probeFits(probeOptions, source: metadata.displaySize) else { return }
        let url = media.url, settings = settings, analysis = videoAnalysis
        estimating = true
        estimateTask = Task {
            defer { if !Task.isCancelled { estimating = false } }
            do {
                let sample = try await estimator.probe(url: url, metadata: metadata, settings: settings,
                                                       options: probeOptions, restorationAnalysis: analysis)
                try Task.checkCancellation()
                speedStore.save(sample, for: kind)
                fillEstimates(sample, base: base, metadata: metadata, pro: pro)
            } catch { return }
        }
    }
    private func fillEstimates(_ sample: ExportSpeed.Sample, base: ExportOptions, metadata: VideoMetadata, pro: Bool) {
        for resolution in ExportOptions.Resolution.allCases where ExportOptions.allows(resolution, pro: pro) {
            var options = base
            options.resolution = resolution
            estimates[resolution] = ExportSpeed.estimate(sample, options: options, metadata: metadata)
        }
    }
    /// The probe runs only when an export of its size would pass the memory check of Export.
    nonisolated static func probeFits(_ options: ExportOptions, source: CGSize,
                                      availableMB: Int = Int(VideoExporter.availableMemoryBytes() / 1_048_576)) -> Bool {
        VideoExporter.memoryShortage(outputSize: options.size(for: source), availableMB: availableMB) == nil
    }
    nonisolated static func speedKind(settings: FilterSettings, options: ExportOptions) -> ExportSpeed.Kind {
        ExportSpeed.Kind(restoration: settings.preset != .original, hdr: options.range == .hdr)
    }
    /// A finished export updates the saved speed. Not after a pause (the wait counts as frame time), and not for Quick
    /// from a faster source (it decodes frames it drops, so its time per frame is not comparable).
    private func recordSpeed(_ result: VideoExportResult, options: ExportOptions, metadata: VideoMetadata,
                             settings: FilterSettings, paused: Bool) {
        guard !paused, options.frameStep(sourceRate: metadata.frameRate) == 1,
              let sample = ExportSpeed.Sample(result, outputSize: options.size(for: metadata.displaySize)) else { return }
        speedStore.save(sample, for: Self.speedKind(settings: settings, options: options))
    }
    func cancelEstimates() { estimateTask?.cancel(); estimateTask = nil; estimating = false }
    /// Set when a video export needs more free memory than there is now. The export view asks the user to close
    /// other apps and tap "Check again". Nothing is shown when enough memory is free.
    var memoryShortage: VideoExporter.MemoryShortage?
    /// Set when a large photo would be saved smaller because memory is low (PhotoProcessor.reducedSize). The export view
    /// says so before the save starts (Jake, 15 Dec 2026), and the user saves the smaller photo or cancels.
    var photoReduction: (pixels: Int, reduced: Int)?
    /// The smallest size the user agreed to in that notice, for the next export. Nil: no smaller photo.
    var agreedMinimumPixels: Int?
    /// Starts the export, or asks for free memory first.
    func requestStart(purchases: PurchaseStore, trial: TrialStore) {
        guard !exporting else { return }
        if let metadata, media.kind == .video {
            var chosen = options
            if !purchases.isPro { chosen.resolution = .hd }
            if let shortage = VideoExporter.memoryShortage(outputSize: chosen.size(for: metadata.displaySize)) {
                memoryShortage = shortage
                return
            }
        }
        memoryShortage = nil
        if media.kind == .photo, let reduced = PhotoProcessor.reducedSize(for: media.url) {
            photoReduction = reduced
            return
        }
        startExport(purchases: purchases, trial: trial)
    }
    /// The "Check again" button: reads the free memory again, then starts or asks again.
    func recheckMemory(purchases: PurchaseStore, trial: TrialStore) async {
        try? await Task.sleep(for: .milliseconds(400))
        requestStart(purchases: purchases, trial: trial)
    }
    func startExport(purchases: PurchaseStore, trial: TrialStore) {
        guard !exporting else { return }
        cancelEstimates()
        exporting = true
        progress = 0
        exportCooled = false
        stopClip(rewind: false)
        player?.pause()
        optionsDismissing = showExportOptions
        showExportOptions = false
        let chosenSettings = settings
        let chosenSubjects = subjectChoice
        let chosenRotation = rotation
        let chosenMinimum = agreedMinimumPixels
        agreedMinimumPixels = nil
        var chosenOptions = options
        cancellationNotice = String(localized: "Export cancelled")
        let pause = ExportPause()
        exportPause = pause
        backgroundTask.begin("Finish or cancel export") { [weak self] in self?.cancelForBackground() }
        exportTask = Task {
            var reserved = false
            defer {
                exporting = false; exportTask = nil; exportCooling = false
                backgroundTask.end()
            }
            do {
                await purchases.refreshEntitlement()
                try Task.checkCancellation()
                if !purchases.isPro {
                    guard trial.canExport(media.kind) else { proReason = trial.waitReason(media.kind); showPro = true; return }
                    try trial.reserve(media.kind); reserved = true
                }
                chosenOptions.applyTrial(!purchases.isPro)
                let output: URL
                if let metadata {
                    let result = try await video.export(url: media.url, metadata: metadata, settings: chosenSettings,
                                                        options: chosenOptions, restorationAnalysis: videoAnalysis, pause: pause,
                                                        rotation: rotation,
                                                        cooling: { await self.updateCooling($0) }) { value in
                        await self.updateProgress(value)
                    }
                    output = result.url
                    recordSpeed(result, options: chosenOptions, metadata: metadata, settings: chosenSettings, paused: pause.wasPaused || exportCooled)
                } else {
                    try StorageCheck.require(bytes: 100_000_000)
                    output = try await photos.export(media.url, settings: chosenSettings, keepHDR: chosenOptions.range == .hdr,
                                                     format: chosenOptions.photoFormat, subjects: chosenSubjects,
                                                     watermark: chosenOptions.watermark, rotation: chosenRotation,
                                                     minimumPixels: chosenMinimum)
                }
                do {
                    try Task.checkCancellation()
                    if reserved { completedTrial = (trial, media.kind); reserved = false }
                    completedName = ExportNaming.fileName(source: media.originalName, preset: chosenSettings.preset,
                                                          extension: output.pathExtension)
                    completedURL = output
                } catch { TemporaryFiles.remove(output); throw error }
            } catch is CancellationError { notice = cancellationNotice }
            catch let error where pause.wasPaused && Self.stoppedByIOS(error) { notice = Self.backgroundNotice }
            catch { report(error) }
            if reserved {
                do { try trial.rollback() } catch { report(error) }
            }
        }
    }
    func saveCompleted() async {
        guard let completedURL, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await PhotoLibrarySaver().save(completedURL, kind: media.kind, fileName: completedName)
            commitCompletedTrial()
            TemporaryFiles.remove(completedURL)
            self.completedURL = nil
            ReviewPrompt().recordSaves(1)
            offersReview = true
            notice = String(localized: "Saved to Photos")
        } catch { report(error, operation: .save) }
    }
    func discardCompleted() {
        if let completedTrial {
            self.completedTrial = nil
            do { try completedTrial.store.rollback() } catch { recordTrialFailure(error) }
        }
        TemporaryFiles.remove(completedURL); completedURL = nil; completedName = nil
    }
    private func commitCompletedTrial() {
        guard let completedTrial else { return }
        self.completedTrial = nil
        // The file is already in Photos, so a failed write is only recorded. The next launch clears the reservation.
        do { try completedTrial.store.commit(completedTrial.kind) } catch { recordTrialFailure(error) }
    }
    private func recordTrialFailure(_ error: Error) {
        let failure = Failure.classify(error, operation: .trial)
        Task { await diagnostics.record(failure, operation: .trial) }
    }
    /// Video: the export waits while the app is not active and goes on when the app is back. iOS gives about
    /// 30 s in the background; when that ends, the background task cancels the export (`startExport`).
    /// Photo: one render that cannot wait, so the background cancels it.
    func scenePhaseChanged(_ phase: ScenePhase) {
        guard exporting else { return }
        if media.kind == .video { exportPause.isPaused = phase != .active }
        else if phase == .background { cancelForBackground() }
    }
    func cancelForBackground() {
        guard exporting else { return }
        cancellationNotice = Self.backgroundNotice
        exportTask?.cancel()
    }
    private static var backgroundNotice: String {
        String(localized: "Export cancelled because UnderBlue went into the background. Keep the app open and try again. Your trial hasn’t been used.")
    }
    /// The writer error after iOS suspended a paused export (iPhone 17, 31 Oct 2026). macOS does not suspend apps.
    private static func stoppedByIOS(_ error: any Error) -> Bool {
        #if os(iOS)
        return (error as? AVError)?.code == .operationInterrupted
        #else
        return false
        #endif
    }
    private func updateProgress(_ value: Double) { progress = value }
    private func updateCooling(_ waiting: Bool) {
        exportCooling = waiting
        if waiting { exportCooled = true }
    }
    // MARK: Subjects

    /// Semi-auto: finds the subject groups once, then shows the picker. A photo with none stays in Auto.
    func chooseSemiAutoSubjects() async {
        guard media.kind == .photo, !subjects.isDetecting else { return }
        if subjects.candidates != nil { subjects.resumeSemiAuto(); return }
        subjects.startDetecting()
        do {
            let found = try await photos.subjectCandidates(media.url)
            subjects.finishDetecting(found)
            // The outline of tiers two and three is a hint. Without it the picker still works.
            subjects.setTiers(try? await photos.subjectTiers(media.url))
        } catch is CancellationError {
            subjects.useAuto()
        } catch SubjectModelError.notReady {
            subjects.waitForModel()
            PreciseModelLoader.shared.recheck()
        } catch {
            subjects.finishDetecting(nil)
            report(error, operation: .preview)
        }
    }

    /// The precise model arrived: redraw with the lift, and open the picker if the user was waiting for it.
    func preciseModelReady() async {
        saveWithoutEmphasis = false
        guard media.kind == .photo, subjectPickerEnabled, !loading else { return }
        if subjects.status == .waitingForModel { await chooseSemiAutoSubjects() }
        // The cached preview was made without the lift and its key does not show the model, so render again.
        await photos.invalidatePreview()
        await refreshPreview()
    }
    func chooseAutoSubjects() { subjects.useAuto() }
    /// Manual: no detection. The user presses and holds on a subject (docs/ManualSubject.md).
    func chooseManualSubjects() {
        guard media.kind == .photo else { return }
        subjects.useManual()
    }
    /// A press and hold in Manual: on a picked subject it removes that subject, elsewhere it adds the subject
    /// under the point. One press at a time. `point` is on the preview as shown, so the turn is taken off first.
    func pressSubject(at shown: CGPoint) async {
        guard media.kind == .photo, subjects.isManual, subjects.pressing == nil else { return }
        let point = rotation.unturned(shown)
        if let index = subjects.press(at: point) { subjects.removePress(index); return }
        subjects.startPress(at: point)
        do {
            subjects.finishPress(try await photos.pressMask(media.url, at: point))
        } catch SubjectModelError.notReady {
            subjects.cancelPress()
            PreciseModelLoader.shared.recheck()
        } catch {
            subjects.cancelPress()
            if !(error is CancellationError) { report(error, operation: .preview) }
        }
    }
    func setSubjectStrength(_ value: Float) { subjects.setStrength(value) }
    func removeSubjectPress(_ index: Int) { subjects.removePress(index) }
    func toggleSubject(_ id: Int) { subjects.toggle(id) }
    func toggleTier(_ id: Int) { subjects.toggleTier(id) }
    func finishSubjectPicking() { subjects.done() }
    func editSubjects() { subjects.edit() }
    func resetSubjects() { subjects.reset() }

    func retryPreview() async {
        previewPaused = false; previewFailures = 0
        await refreshPreview()
    }
    /// Called when the photo preview is zoomed in: re-render both previews at twice the size, once.
    func requestDetailPreview() {
        guard media.kind == .photo, previewMaxPixel < 3200, !loading, !detailPreviewBlocked else { return }
        previewMaxPixel = 3200
        detailTask?.cancel()
        detailTask = Task {
            do {
                try await renderOriginal(maxPixel: previewMaxPixel)
            } catch is CancellationError { return } catch { report(error, operation: .preview) }
            await refreshPreview()
        }
    }
    /// Renders the original (Compare) preview. Only the newest call sets it, so a slow 3200 px render that ends
    /// after a rotation cannot put the unturned photo back.
    private func renderOriginal(maxPixel: CGFloat?) async throws {
        originalToken += 1
        let token = originalToken
        let image = if let maxPixel {
            try await photos.preview(media.url, settings: settings, original: true, maxPixel: maxPixel, rotation: rotation)
        } else {
            try await photos.preview(media.url, settings: settings, original: true, rotation: rotation)
        }
        if token == originalToken { originalPreview = image }
    }
    func memoryWarning() {
        let failure = Failure(kind: .memoryPressure, domain: "UnderBlue", code: 0)
        Task { await diagnostics.record(failure, operation: .export) }
        // Drops the cached preview buffers too (up to about 110 MB at 3200 px). The next change renders them again.
        Task { await photos.clearCaches() }
        // Later previews go back to the standard size, for the rest of this edit; the current ones stay on screen.
        previewMaxPixel = 1600
        detailPreviewBlocked = true
        // A photo export goes on, as in BatchModel.memoryWarning: one 20 MP ARW export raised 9 to 16 warnings on an
        // iPhone 17 and still finished (9 Dec 2026). Cancelling threw away a photo that was already rendered.
        if exporting, media.kind == .video { cancellationNotice = failure.message; exportTask?.cancel() }
    }
    func playbackFailed(_ notification: Notification) {
        guard let item = notification.object as? AVPlayerItem, item === player?.currentItem else { return }
        previewPaused = true
        let playbackError = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            ?? item.error ?? UnderBlueError.unreadable
        report(playbackError, operation: .preview)
    }
    func report(_ error: Error, operation: Operation = .export) {
        let failure = Failure.classify(error, operation: operation)
        guard failure.kind != .cancelled else { return }
        Task { await diagnostics.record(failure, operation: operation) }
        // Keep one actionable alert visible instead of presenting a stream of duplicates.
        if self.error == nil { self.error = failure.message; errorNeedsSettings = failure.kind == .permission }
    }
    func close() { detailTask?.cancel(); cancelEstimates(); stopClip(rewind: false); player?.pause(); exportTask?.cancel(); discardCompleted(); TemporaryFiles.remove(media.url) }
}
