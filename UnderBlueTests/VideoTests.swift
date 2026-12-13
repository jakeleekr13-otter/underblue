import XCTest
import os
import AVFoundation
import CoreImage
@testable import UnderBlue

final class VideoTests: XCTestCase {
    func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "mov"))
    }
    func testSDRCodecResolutionTimingAudioAndOrientationMatrix() async throws {
        for name in ["h264_1080_30_audio", "hevc_1080_60", "portrait_audio", "hevc_4k_24_audio", "hevc_4k_60"] {
            let url = try fixture(name)
            let metadata = try await MediaInspector().inspect(url)
            let result = try await VideoExporter().export(url: url, metadata: metadata,
                settings: .init(preset: .natural, intensity: 0.8, analysis: .init(redLoss: 0.6)), options: .init()) { _ in }
            defer { TemporaryFiles.remove(result.url) }
            XCTAssertEqual(result.metadata.audioTrackCount, metadata.audioTrackCount, name)
            XCTAssertEqual(result.metadata.displaySize, metadata.displaySize, name)
            XCTAssertEqual(result.metadata.frameRate, metadata.frameRate, accuracy: 0.1, name)
            XCTAssertFalse(result.metadata.isHDR, name)
            XCTAssertEqual(result.metadata.duration, metadata.duration, accuracy: 0.06, name)
        }
    }
    /// The particle filter returns each frame 3 frames later and is flushed at the end (off by default, D2).
    /// With it on, every frame, the size, the frame rate, the duration and the audio must stay as with it off.
    func testParticleRemovalKeepsEveryFrameTimingAndAudio() async throws {
        // Without the filter the "on" export would pass frames straight through and prove nothing.
        XCTAssertNotNil(ParticleFilter(context: CIContext()), "the particle filter's kernels did not build")
        for name in ["h264_1080_30_audio", "portrait_audio"] {
            let url = try fixture(name)
            let metadata = try await MediaInspector().inspect(url)
            let settings = FilterSettings(preset: .natural, intensity: 0.8, analysis: .init(redLoss: 0.6))
            let off = try await VideoExporter(removesParticles: false).export(url: url, metadata: metadata, settings: settings, options: .init()) { _ in }
            defer { TemporaryFiles.remove(off.url) }
            let on = try await VideoExporter(removesParticles: true).export(url: url, metadata: metadata, settings: settings, options: .init()) { _ in }
            defer { TemporaryFiles.remove(on.url) }
            XCTAssertEqual(on.frames, off.frames, name)
            XCTAssertEqual(on.metadata.displaySize, off.metadata.displaySize, name)
            XCTAssertEqual(on.metadata.audioTrackCount, metadata.audioTrackCount, name)
            XCTAssertEqual(on.metadata.frameRate, metadata.frameRate, accuracy: 0.1, name)
            XCTAssertEqual(on.metadata.duration, off.metadata.duration, accuracy: 0.001, name)
        }
    }
    func testExportedPortraitPixelsMatchSourceOrientation() async throws {
        let url = try fixture("portrait_audio")
        let metadata = try await MediaInspector().inspect(url)
        let result = try await VideoExporter().export(url: url, metadata: metadata, settings: .init(preset: .original), options: .init()) { _ in }
        defer { TemporaryFiles.remove(result.url) }
        func pixels(_ url: URL) async throws -> [Float] {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            let cg = try await generator.image(at: .zero).image
            let image = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: 16 / Double(cg.width), y: 16 / Double(cg.height)))
            var values = [Float](repeating: 0, count: 16 * 16 * 4)
            FilterEngine().context.render(image, toBitmap: &values, rowBytes: 16 * 16, bounds: CGRect(x: 0, y: 0, width: 16, height: 16), format: .RGBAf, colorSpace: FilterEngine.workingSpace)
            return values
        }
        let source = try await pixels(url), exported = try await pixels(result.url)
        let meanError = zip(source, exported).reduce(Float(0)) { $0 + abs($1.0 - $1.1) } / Float(source.count)
        XCTAssertLessThan(meanError, 0.04, "Portrait pixels are rotated or mirrored incorrectly")
    }
    /// A clockwise turn on screen: the left pixel of a wide image ends up on top. Core Image is y-up, so top is y = 1.
    func testRotationTurnsClockwiseOnScreen() throws {
        let red = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        let blue = CIImage(color: .blue).cropped(to: CGRect(x: 1, y: 0, width: 1, height: 1))
        let wide = red.composited(over: blue)
        let context = CIContext()
        func colour(_ image: CIImage, at point: CGPoint) -> [Float] {
            var pixel = [Float](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(origin: point, size: CGSize(width: 1, height: 1)),
                           format: .RGBAf, colorSpace: nil)
            return pixel
        }
        let quarter = VideoRotation.quarter.apply(wide)
        XCTAssertEqual(quarter.extent, CGRect(x: 0, y: 0, width: 1, height: 2))
        XCTAssertEqual(colour(quarter, at: CGPoint(x: 0, y: 1)), [1, 0, 0, 1], "90°: left pixel goes to the top")
        let three = VideoRotation.threeQuarters.apply(wide)
        XCTAssertEqual(colour(three, at: CGPoint(x: 0, y: 0)), [1, 0, 0, 1], "270°: left pixel goes to the bottom")
        let half = VideoRotation.half.apply(wide)
        XCTAssertEqual(half.extent, wide.extent)
        XCTAssertEqual(colour(half, at: CGPoint(x: 1, y: 0)), [1, 0, 0, 1], "180°: left pixel goes to the right")
        XCTAssertEqual(VideoRotation.threeQuarters.next, VideoRotation.none)
    }

    /// The user's turn goes on top of the file's own orientation. The file is portrait (1080 x 1920);
    /// a 90° turn writes 1920 x 1080 with the source pixels turned clockwise.
    func testExportFollowsTheUsersTurn() async throws {
        let url = try fixture("portrait_audio")
        let metadata = try await MediaInspector().inspect(url)
        XCTAssertEqual(metadata.displaySize, CGSize(width: 1080, height: 1920))
        let result = try await VideoExporter().export(url: url, metadata: metadata, settings: .init(preset: .original), options: .init(),
                                                      rotation: .quarter) { _ in }
        defer { TemporaryFiles.remove(result.url) }
        XCTAssertEqual(result.metadata.displaySize, CGSize(width: 1920, height: 1080))
        func pixels(_ url: URL, turn: VideoRotation) async throws -> [Float] {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            let frame = turn.apply(CIImage(cgImage: try await generator.image(at: .zero).image))
            let image = frame.transformed(by: CGAffineTransform(scaleX: 16 / frame.extent.width, y: 16 / frame.extent.height))
            var values = [Float](repeating: 0, count: 16 * 16 * 4)
            FilterEngine().context.render(image, toBitmap: &values, rowBytes: 16 * 16, bounds: CGRect(x: 0, y: 0, width: 16, height: 16), format: .RGBAf, colorSpace: FilterEngine.workingSpace)
            return values
        }
        let expected = try await pixels(url, turn: .quarter), exported = try await pixels(result.url, turn: .none)
        let meanError = zip(expected, exported).reduce(Float(0)) { $0 + abs($1.0 - $1.1) } / Float(expected.count)
        XCTAssertLessThan(meanError, 0.04, "The export does not match the source turned 90° clockwise")
    }

    /// The preview draws the same turn as the export: a 90° turn of the portrait file gives a landscape frame.
    func testPreviewCompositionFollowsTheUsersTurn() async throws {
        let url = try fixture("portrait_audio")
        let asset = AVURLAsset(url: url)
        let settings = PreviewSettings()
        settings.update(.init(preset: .original), comparing: true)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.videoComposition = try await VideoPreview().composition(asset: asset, settings: settings, rotation: .quarter)
        let frame = try await generator.image(at: .zero).image
        XCTAssertEqual(CGSize(width: frame.width, height: frame.height), CGSize(width: 1920, height: 1080))
    }

    func testTrialVideoStopsAtTenSecondsAndKeepsAudio() async throws {
        let url = try fixture("trial_12seconds")
        let metadata = try await MediaInspector().inspect(url)
        let result = try await VideoExporter().export(url: url, metadata: metadata, settings: .init(),
            options: .init(resolution: .hd, durationLimit: 10)) { _ in }
        defer { TemporaryFiles.remove(result.url) }
        XCTAssertEqual(result.metadata.duration, 10, accuracy: 0.04)
        XCTAssertEqual(result.frames, 300)
        XCTAssertEqual(result.metadata.audioTrackCount, 1)
    }
    func testVariablePresentationTimesArePreserved() async throws {
        let url = try fixture("variable_timing")
        let metadata = try await MediaInspector().inspect(url)
        let result = try await VideoExporter().export(url: url, metadata: metadata, settings: .init(), options: .init()) { _ in }
        defer { TemporaryFiles.remove(result.url) }
        func times(_ url: URL) async throws -> [Double] {
            let asset = AVURLAsset(url: url)
            let track = try await asset.loadTracks(withMediaType: .video)[0]
            let reader = try AVAssetReader(asset: asset)
            let samples = reader.outputProvider(for: AVAssetReaderTrackOutput(track: track, outputSettings: nil))
            try reader.start()
            var times: [Double] = []
            while let sample = try await samples.next() {
                // Container marker buffers carry no media samples and can have invalid/rounded time.
                if sample.sampleCount > 0 { times.append(sample.presentationTimeStamp.seconds) }
            }
            return times.sorted()
        }
        let source = try await times(url), exported = try await times(result.url)
        XCTAssertEqual(source.count, exported.count)
        for (a, b) in zip(source, exported) { XCTAssertEqual(a, b, accuracy: 0.0001) }
    }
    /// A 59.94 fps clip whose last frame starts 38/60000 s before the end, like the
    /// 2019-05-05 dive clip that failed the device export. Rounded to 1/600 s, that
    /// frame lands on the end of the edit, so the export holds it but never shows it.
    func testLastFrameJustBeforeTheEndIsShown() async throws {
        let url = try TemporaryFiles.makeURL(extension: "mov")
        defer { TemporaryFiles.remove(url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320, AVVideoHeightKey: 180])
        input.mediaTimeScale = 60000
        writer.movieTimeScale = 60000
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: try XCTUnwrap(CVPixelBufferCreationAttributes(
            CVPixelBufferAttributes(rawAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                    kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180]))))
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        let frames = 60
        for index in 0..<frames {
            let frame = try XCTUnwrap(receiver.pixelBufferPool).makeMutablePixelBuffer()
            frame.withUnsafeBuffer { buffer in
                CVPixelBufferLockBaseAddress(buffer, [])
                memset(CVPixelBufferGetBaseAddress(buffer), Int32(40 + index), CVPixelBufferGetDataSize(buffer))
                CVPixelBufferUnlockBaseAddress(buffer, [])
            }
            try await receiver.append(CVReadOnlyPixelBuffer(frame), with: CMTime(value: CMTimeValue(index * 1001), timescale: 60000))
        }
        receiver.finish()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue((frames - 1) * 1001 + 38), timescale: 60000))
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)

        let metadata = try await MediaInspector().inspect(url)
        let result = try await VideoExporter().export(url: url, metadata: metadata, settings: .init(preset: .original), options: .init()) { _ in }
        defer { TemporaryFiles.remove(result.url) }
        XCTAssertEqual(result.frames, frames)
        // Decoding skips a frame outside the edit, so it counts the frames a player shows.
        let asset = AVURLAsset(url: result.url)
        let reader = try AVAssetReader(asset: asset)
        let decoded = reader.outputProvider(for: AVAssetReaderTrackOutput(track: try await asset.loadTracks(withMediaType: .video)[0],
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]))
        try reader.start()
        var shown = 0
        while let sample = try await decoded.next() { shown += sample.sampleCount }
        XCTAssertEqual(shown, frames)
    }
    /// The corrected clip keeps the source's capture date, so Photos files it by the dive. Location is left out (README).
    func testExportKeepsCaptureDateButNotLocation() async throws {
        let url = try TemporaryFiles.makeURL(extension: "mov")
        defer { TemporaryFiles.remove(url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        func text(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }
        let date = "2025-05-04T09:10:11+0800", place = "+11.9500+121.9200/"
        writer.metadata = [text(.quickTimeMetadataCreationDate, date), text(.quickTimeMetadataLocationISO6709, place)]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320, AVVideoHeightKey: 180])
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: try XCTUnwrap(CVPixelBufferCreationAttributes(
            CVPixelBufferAttributes(rawAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                    kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180]))))
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        for index in 0..<30 {
            let frame = try XCTUnwrap(receiver.pixelBufferPool).makeMutablePixelBuffer()
            frame.withUnsafeBuffer { buffer in
                CVPixelBufferLockBaseAddress(buffer, [])
                memset(CVPixelBufferGetBaseAddress(buffer), Int32(60 + index), CVPixelBufferGetDataSize(buffer))
                CVPixelBufferUnlockBaseAddress(buffer, [])
            }
            try await receiver.append(CVReadOnlyPixelBuffer(frame), with: CMTime(value: CMTimeValue(index), timescale: 30))
        }
        receiver.finish()
        writer.endSession(atSourceTime: CMTime(value: 30, timescale: 30))
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)

        let metadata = try await MediaInspector().inspect(url)
        let result = try await VideoExporter().export(url: url, metadata: metadata, settings: .init(preset: .natural), options: .init()) { _ in }
        defer { TemporaryFiles.remove(result.url) }
        let written = try await AVURLAsset(url: result.url).load(.metadata)
        let writtenDate = AVMetadataItem.metadataItems(from: written, filteredByIdentifier: .quickTimeMetadataCreationDate).first
        let writtenPlace = AVMetadataItem.metadataItems(from: written, filteredByIdentifier: .quickTimeMetadataLocationISO6709).first
        let dateValue = try await writtenDate?.load(.stringValue)
        XCTAssertEqual(dateValue, date)
        XCTAssertNil(writtenPlace)
    }
    /// A failed audio track ends the export with its own error. It used to hang, then to report a general error.
    func testAudioFailureEndsTheExportWithItsOwnError() async throws {
        let url = try fixture("trial_12seconds")
        let metadata = try await MediaInspector().inspect(url)
        XCTAssertEqual(metadata.audioTrackCount, 1)
        let fault = Failure(kind: .unreadable, domain: "AudioTest", code: 7)
        do {
            let result = try await VideoExporter(audioFault: fault).export(url: url, metadata: metadata, settings: .init(), options: .init()) { _ in }
            TemporaryFiles.remove(result.url)
            XCTFail("The export should fail")
        } catch {
            XCTAssertEqual((error as? Failure)?.domain, "AudioTest", "Got \(error)")
            XCTAssertEqual((error as? Failure)?.code, 7)
        }
    }
    func testMidExportCancellationCleansPartialFile() async throws {
        let url = try fixture("trial_12seconds")
        let metadata = try await MediaInspector().inspect(url)
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: TemporaryFiles.directory.path)) ?? [])
        let task = Task {
            try await VideoExporter().export(url: url, metadata: metadata, settings: .init(), options: .init()) { fraction in
                if fraction > 0.1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await task.value; XCTFail("Cancellation did not stop export") } catch is CancellationError { }
        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: TemporaryFiles.directory.path)) ?? [])
        XCTAssertEqual(before, after)
    }
    func testLowerResolutionIsNeverUpscaled() {
        let options = ExportOptions(resolution: .hd)
        XCTAssertEqual(options.size(for: CGSize(width: 640, height: 480)), CGSize(width: 640, height: 480))
        XCTAssertEqual(options.size(for: CGSize(width: 2160, height: 3840)), CGSize(width: 1080, height: 1920))
    }
    func testCancellationLeavesNoPartialOutput() async throws {
        let url = try fixture("hevc_4k_60")
        let metadata = try await MediaInspector().inspect(url)
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: TemporaryFiles.directory.path)) ?? [])
        let task = Task {
            try await VideoExporter().export(url: url, metadata: metadata, settings: .init(), options: .init()) { _ in }
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled export succeeded") } catch is CancellationError { }
        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: TemporaryFiles.directory.path)) ?? [])
        XCTAssertEqual(before, after)
    }
    /// EditorModel pauses an export while the app is not active. It must render nothing while paused, then write
    /// every frame with the same writer.
    func testPausedExportWaitsThenWritesEveryFrame() async throws {
        let url = try fixture("h264_1080_30_audio")
        let metadata = try await MediaInspector().inspect(url)
        let plain = try await VideoExporter().export(url: url, metadata: metadata, settings: .init(), options: .init()) { _ in }
        defer { TemporaryFiles.remove(plain.url) }
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: TemporaryFiles.directory.path)) ?? [])
        let pause = ExportPause()
        pause.isPaused = true
        let progress = ProgressLog()
        let task = Task {
            try await VideoExporter().export(url: url, metadata: metadata, settings: .init(), options: .init(), pause: pause) { await progress.add($0) }
        }
        try await Task.sleep(for: .seconds(2))
        let started = Set((try? FileManager.default.contentsOfDirectory(atPath: TemporaryFiles.directory.path)) ?? []).subtracting(before)
        XCTAssertEqual(started.count, 1, "The writer did not start, so the pause was never reached")
        let whilePaused = await progress.values
        XCTAssertTrue(whilePaused.isEmpty, "A paused export rendered frames: \(whilePaused)")
        pause.isPaused = false
        let resumed = try await task.value
        defer { TemporaryFiles.remove(resumed.url) }
        XCTAssertEqual(resumed.frames, plain.frames)
        XCTAssertEqual(resumed.metadata.duration, plain.metadata.duration, accuracy: 0.001)
        XCTAssertTrue(pause.wasPaused)
    }
    /// At critical heat the export says that it waits. If the app leaves the screen meanwhile, it stays paused after the
    /// phone has cooled, and writes every frame once the app is back.
    func testHeatWaitTellsTheUserAndKeepsThePause() async throws {
        // The heat is read every 30 frames, so the clip must be longer than that.
        let url = try fixture("trial_12seconds")
        let metadata = try await MediaInspector().inspect(url)
        let heat = OSAllocatedUnfairLock(initialState: ProcessInfo.ThermalState.nominal)
        let notices = OSAllocatedUnfairLock(initialState: [Bool]())
        let pause = ExportPause(), progress = ProgressLog()
        let task = Task {
            try await VideoExporter(thermalState: { heat.withLock { $0 } })
                .export(url: url, metadata: metadata, settings: .init(), options: .init(), pause: pause, cooling: { waiting in
                    notices.withLock { $0.append(waiting) }
                    guard waiting else { return }
                    // The app leaves the screen, then the phone cools.
                    pause.isPaused = true
                    heat.withLock { $0 = .nominal }
                }) { value in
                    if await progress.values.isEmpty { heat.withLock { $0 = .critical } }
                    await progress.add(value)
                }
        }
        for _ in 0..<200 where notices.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(notices.withLock { $0 }, [true])
        let atWait = await progress.values
        try await Task.sleep(for: .seconds(2.5))
        let later = await progress.values
        XCTAssertEqual(later, atWait, "The export rendered frames while the app was off the screen")
        XCTAssertEqual(notices.withLock { $0 }, [true])
        pause.isPaused = false
        let result = try await task.value
        defer { TemporaryFiles.remove(result.url) }
        XCTAssertEqual(notices.withLock { $0 }, [true, false])
        XCTAssertEqual(result.metadata.duration, metadata.duration, accuracy: 0.04)
    }
    /// The background task cancels an export that still waits when iOS is about to suspend the app.
    func testCancellationWhilePausedLeavesNoPartialOutput() async throws {
        let url = try fixture("h264_1080_30_audio")
        let metadata = try await MediaInspector().inspect(url)
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: TemporaryFiles.directory.path)) ?? [])
        let pause = ExportPause()
        pause.isPaused = true
        let task = Task {
            try await VideoExporter().export(url: url, metadata: metadata, settings: .init(), options: .init(), pause: pause) { _ in }
        }
        try await Task.sleep(for: .seconds(2))
        let started = Set((try? FileManager.default.contentsOfDirectory(atPath: TemporaryFiles.directory.path)) ?? []).subtracting(before)
        XCTAssertEqual(started.count, 1, "The writer did not start, so the pause was never reached")
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled export succeeded") } catch is CancellationError { }
        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: TemporaryFiles.directory.path)) ?? [])
        XCTAssertEqual(before, after)
    }
}

private actor ProgressLog {
    var values: [Double] = []
    func add(_ value: Double) { values.append(value) }
}
