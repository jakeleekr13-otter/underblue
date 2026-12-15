import CoreImage
import XCTest
@testable import UnderBlue

/// The Labs full-size save renders large photos in strips through temporary files (FilterEngine.stripPixels). This
/// compares its export with the normal one. Set UB_STRIP_PHOTOS to a colon-separated list of photo paths; without it the
/// test is skipped. UB_STRIP_SIZES lists the strip sizes in pixels (default 4000000).
/// Mac, 48 MP, 15 Dec 2026: the normal export is the same byte for byte run to run. Strips change about 8% of the values,
/// by at most 8 levels, spread over the photo. Apple's wide blurs differ by 1-2 levels with another tiling, and the
/// detail steps amplify it. Core Image tiles the normal render too, so its output has the same kind of difference.
final class StripRenderTests: XCTestCase {
    private func pixels(_ url: URL) throws -> (data: [UInt8], width: Int, height: Int) {
        let image = try XCTUnwrap(CIImage(contentsOf: url))
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        CIContext().render(image, toBitmap: &data, rowBytes: w * 4, bounds: image.extent, format: .RGBA8, colorSpace: FilterEngine.photoSpace)
        return (data, w, h)
    }

    func testStripExportMatchesNormalExport() async throws {
        let env = ProcessInfo.processInfo.environment
        let list = env["UB_STRIP_PHOTOS"] ?? ""
        try XCTSkipIf(list.isEmpty, "UB_STRIP_PHOTOS is not set")
        let sizes = (env["UB_STRIP_SIZES"] ?? "4000000").split(separator: ",").compactMap { Int($0) }
        for path in list.split(separator: ":").map(String.init) {
            let url = URL(fileURLWithPath: path)
            var reference: [UInt8] = []
            for size in [0] + sizes {
                let processor = PhotoProcessor()
                var settings = FilterSettings()
                settings.analysis = try await processor.analyze(url)
                let start = Date()
                let output = try await FilterEngine.$stripPixels.withValue(size) {
                    try await processor.export(url, settings: settings, format: .jpeg)
                }
                let seconds = Date().timeIntervalSince(start)
                defer { TemporaryFiles.remove(output) }
                let p = try pixels(output)
                if size == 0 { reference = p.data }
                XCTAssertEqual(p.data.count, reference.count)
                var differing = 0, largest = 0
                for i in 0..<min(reference.count, p.data.count) where reference[i] != p.data[i] {
                    differing += 1
                    largest = max(largest, abs(Int(reference[i]) - Int(p.data[i])))
                }
                print(String(format: "STRIP %@ %dx%d strip %d: %.1f s, %d of %d values differ, largest %d",
                             url.lastPathComponent, p.width, p.height, size, seconds, differing, p.data.count, largest))
                XCTAssertLessThanOrEqual(largest, 16, "strips stay close to the normal export")
            }
        }
    }
}
