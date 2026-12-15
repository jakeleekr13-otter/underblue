import Darwin
import ImageIO
import XCTest
@testable import UnderBlue

/// A large photo export with little free memory (docs/Verification.md, "Saving a 48 MP photo with less memory").
/// The test fills memory with random bytes until about UB_LOW_FREE_MB is free, then exports. A kill by the system ends
/// the run: xcodebuild then reports an unexpected exit. Copy the photo to Documents/cost-48 with `devicectl device copy to`.
/// UB_LOW_FULLSIZE=1 turns on the Labs full-size save. UB_LOW_FORMAT is jpeg or heic; UB_LOW_HDR=1 keeps HDR.
/// Without UB_LOW_FREE_MB the test is skipped.
final class LowMemoryExportTests: XCTestCase {
    func testExportWithLowFreeMemory() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let target = Int(env["UB_LOW_FREE_MB"] ?? "") else { throw XCTSkip("UB_LOW_FREE_MB is not set") }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent(env["UB_COST_DIR"] ?? "cost-48")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { ["jpg", "jpeg", "heic"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
        let url = try XCTUnwrap(files.first { env["UB_LOW_FILE"].map($0.lastPathComponent.hasPrefix) ?? true })
        let defaults = UserDefaults.standard
        let fullSize = defaults.bool(forKey: PhotoProcessor.fullSizeKey)
        defaults.set(env["UB_LOW_FULLSIZE"] == "1", forKey: PhotoProcessor.fullSizeKey)
        defer { defaults.set(fullSize, forKey: PhotoProcessor.fullSizeKey) }

        let processor = PhotoProcessor()
        var settings = FilterSettings()
        settings.analysis = try await processor.analyze(url)
        await processor.clearCaches()

        let chunk = 32 << 20
        var held: [UnsafeMutableRawPointer] = []
        defer { held.forEach { free($0) } }
        while VideoExporter.availableMemoryBytes() > UInt64(target + 32) << 20, let block = malloc(chunk) {
            arc4random_buf(block, chunk)
            held.append(block)
        }
        let mb = { (bytes: UInt64) in Double(bytes) / 1_048_576 }
        let notice = PhotoProcessor.reducedSize(for: url)
        print(String(format: "LOWMEM %@ fullSize %@: start free %.0f MB, footprint %.0f MB, notice %@", url.lastPathComponent,
                     env["UB_LOW_FULLSIZE"] == "1" ? "on" : "off", mb(VideoExporter.availableMemoryBytes()),
                     mb(FootprintSampler.footprint()), notice.map { "\($0.pixels) -> \($0.reduced) px" } ?? "none"))
        let sampler = FootprintSampler()
        sampler.begin()
        PhotoProcessor.mark = { name in
            let m = sampler.mark()
            print(String(format: "LOWMEM stage %@: peak %.0f, now %.0f, free %.0f MB", name, m.peak, m.now, mb(VideoExporter.availableMemoryBytes())))
            fflush(stdout)
        }
        defer { PhotoProcessor.mark = nil }
        let start = Date()
        let format: ExportOptions.PhotoFormat = env["UB_LOW_FORMAT"] == "heic" ? .heic : .jpeg
        let output = try await processor.export(url, settings: settings, keepHDR: env["UB_LOW_HDR"] == "1", format: format)
        let peak = sampler.end()
        defer { TemporaryFiles.remove(output) }
        let properties = CGImageSourceCreateWithURL(output as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
        let w = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        print(String(format: "LOWMEM saved %dx%d (%.1f MP) in %.1f s, peak +%.0f MB", w, h, Double(w * h) / 1e6,
                     Date().timeIntervalSince(start), peak))
    }
}
