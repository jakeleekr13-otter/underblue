import CoreImage
import CoreImage.CIFilterBuiltins
import XCTest
@testable import UnderBlue

/// The Mac half of PhotoHDRTests: the simulator cannot open HDR photos, so this runs here and on an iPhone.
final class LargeHDRPhotoTests: XCTestCase {
    let context = CIContext()

    /// Blue-green water with a sun patch at 4x SDR white.
    let hdrScene: CIImage = {
        let space = FilterEngine.workingSpace
        let water = CIImage(color: CIColor(red: 0.05, green: 0.35, blue: 0.5, colorSpace: space)!).cropped(to: CGRect(x: 0, y: 0, width: 600, height: 400))
        let sun = CIImage(color: CIColor(red: 4, green: 4, blue: 3.6, colorSpace: space)!).cropped(to: CGRect(x: 400, y: 250, width: 120, height: 100))
        return sun.composited(over: water).settingContentHeadroom(4)
    }()
    func toneMapped(_ image: CIImage) -> CIImage {
        let tone = CIFilter.toneMapHeadroom()
        tone.inputImage = image
        tone.sourceHeadroom = image.contentHeadroom
        tone.targetHeadroom = 1
        return tone.outputImage!
    }
    func pixel(_ image: CIImage, _ x: CGFloat, _ y: CGFloat) -> [Float] {
        var pixel = [Float](repeating: 0, count: 4)
        context.render(image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBAf, colorSpace: FilterEngine.workingSpace)
        return Array(pixel.prefix(3))
    }

    /// A 48 MP HDR photo was saved with an empty gain map, black on an HDR screen (found 13 Dec 2026). This one has 28 MP.
    func testLargeHDRPhotoKeepsItsGainMap() async throws {
        let large = hdrScene.transformed(by: CGAffineTransform(scaleX: 10.2, y: 11.5)).cropped(to: CGRect(x: 0, y: 0, width: 6112, height: 4584)).settingContentHeadroom(4)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".heic")
        defer { try? FileManager.default.removeItem(at: source) }
        // The default limit would leave this file's own gain map empty too.
        try CIContext(options: [.memoryTarget: 1024]).writeHEIFRepresentation(of: toneMapped(large), to: source, format: .RGBA8,
                                                                             colorSpace: FilterEngine.photoSpace, options: [.hdrImage: large])
        let processor = PhotoProcessor()
        let headroom = try await processor.headroom(source)
        try XCTSkipIf(headroom <= 1, "This environment reads gain-map photos as SDR")
        for format in [ExportOptions.PhotoFormat.jpeg, .heic] {
            let output = try await processor.export(source, settings: FilterSettings(preset: .natural), keepHDR: true, format: format)
            defer { TemporaryFiles.remove(output) }
            let expanded = try XCTUnwrap(CIImage(contentsOf: output, options: [.expandToHDR: true]))
            XCTAssertGreaterThan(pixel(expanded, 4700, 3450).max()!, 2, "the sun keeps its headroom (\(format))")
            XCTAssertGreaterThan(pixel(expanded, 1000, 1000).max()!, 0.1, "the water is not black (\(format))")
        }
    }
}
