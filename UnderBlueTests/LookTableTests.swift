import XCTest
import CoreImage
import simd
@testable import UnderBlue

/// The LUT preset (docs/LUTPresets.md): Natural plus a look at the pad position.
final class LookTableTests: XCTestCase {
    private let engine = FilterEngine()

    private func solid(_ c: SIMD3<Float>) -> CIImage {
        CIImage(color: CIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), colorSpace: FilterEngine.workingSpace)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
    }

    private func pixel(_ image: CIImage) -> SIMD3<Float> {
        var m = [Float](repeating: 0, count: 4)
        engine.context.render(image, toBitmap: &m, rowBytes: 16, bounds: CGRect(x: 8, y: 8, width: 1, height: 1),
                              format: .RGBAf, colorSpace: FilterEngine.workingSpace)
        return SIMD3(m[0], m[1], m[2])
    }

    private func settings(_ preset: DivePreset, _ look: LookPosition = .zero) -> FilterSettings {
        var s = FilterSettings()
        s.analysis = WaterAnalysis.neutral
        s.preset = preset
        s.look = look
        return s
    }

    func testCentreEqualsNatural() {
        let natural = settings(.natural), lut = settings(.lut)
        XCTAssertEqual(lut.appliedIntensity, natural.appliedIntensity)
        XCTAssertEqual(ColorCorrection.make(analysis: lut.analysis, preset: .lut),
                       ColorCorrection.make(analysis: natural.analysis, preset: .natural))
        let image = solid(SIMD3(0.05, 0.2, 0.4))
        XCTAssertEqual(pixel(engine.apply(image, settings: lut)), pixel(engine.apply(image, settings: natural)))
        XCTAssertTrue(LookTable.applied(to: image, settings: lut) === image)
    }

    func testOtherPresetsIgnoreThePosition() {
        let image = solid(SIMD3(0.05, 0.2, 0.4))
        for preset in DivePreset.allCases where preset != .lut {
            XCTAssertTrue(LookTable.applied(to: image, settings: settings(preset, LookPosition(warmth: 1, water: 1))) === image)
        }
    }

    func testPickingAnotherPresetResetsThePosition() {
        var s = settings(.lut, LookPosition(warmth: 0.5, water: -0.5))
        s.preset = .lut
        XCTAssertNotEqual(s.look, .zero)
        s.preset = .natural
        XCTAssertEqual(s.look, .zero)
        s.preset = .lut
        XCTAssertEqual(s.look, .zero)
    }

    func testBatchLookKeepsThePositionForLUTOnly() {
        var a = BatchModel.Look(), b = BatchModel.Look()
        a.preset = .lut; b.preset = .lut
        a.position = LookPosition(warmth: 0.5, water: 0)
        XCTAssertNotEqual(a, b)
        a.preset = .natural; b.preset = .natural
        XCTAssertEqual(a.position, .zero)
        b.position = LookPosition(warmth: 0.5, water: 0)
        XCTAssertEqual(a, b)
    }

    /// At every corner the whole dot stays inside the pad, on any pad size.
    func testDotStaysInsideThePad() {
        for size: CGFloat in [120, 240, 330] {
            for warmth: Float in [-1, 1, 5] {
                for water: Float in [-1, 1, -5] {
                    let p = LookPadControls.point(LookPosition(warmth: warmth, water: water), in: size)
                    let r = LookPadControls.dot / 2
                    XCTAssertTrue(p.x - r >= 0 && p.x + r <= size && p.y - r >= 0 && p.y + r <= size, "\(size) \(warmth) \(water) \(p)")
                }
            }
        }
    }

    /// A pad move or a turn reuses the cached correction. The result equals a fresh render.
    func testCachedPreviewEqualsAFreshRender() async throws {
        let url = try TemporaryFiles.makeURL(extension: "jpg")
        defer { TemporaryFiles.remove(url) }
        let image = CIImage(color: CIColor(red: 0.08, green: 0.45, blue: 0.7)).cropped(to: CGRect(x: 0, y: 0, width: 96, height: 64))
        try engine.context.writeJPEGRepresentation(of: image, to: url, colorSpace: FilterEngine.photoSpace)
        let warm = settings(.lut, LookPosition(warmth: 1, water: 0.6))
        let warmed = try await PhotoProcessor().preview(url, settings: warm, original: false, rotation: .quarter)
        let processor = PhotoProcessor()
        _ = try await processor.preview(url, settings: settings(.lut), original: false)
        let cached = try await processor.preview(url, settings: warm, original: false, rotation: .quarter)
        XCTAssertEqual(cached.width, 64); XCTAssertEqual(cached.height, 96)
        XCTAssertEqual(cached.dataProvider?.data as Data?, warmed.dataProvider?.data as Data?)
        let plain = try await processor.preview(url, settings: settings(.lut), original: false, rotation: .quarter)
        XCTAssertNotEqual(plain.dataProvider?.data as Data?, cached.dataProvider?.data as Data?)
    }

    func testTableMatchesTheLookFunction() {
        let position = LookPosition(warmth: 0.8, water: 0.8)
        for colour: SIMD3<Float> in [SIMD3(0.2, 0.2, 0.2), SIMD3(0.05, 0.2, 0.4), SIMD3(0.3, 0.25, 0.08)] {
            let rendered = pixel(LookTable.applied(to: solid(colour), settings: settings(.lut, position)))
            let expected = LookTable.colour(colour, at: position)
            for i in 0..<3 { XCTAssertEqual(rendered[i], expected[i], accuracy: 0.015, "\(colour) channel \(i)") }
        }
    }

    func testDirections() {
        let grey = SIMD3<Float>(repeating: 0.2)
        XCTAssertGreaterThan(LookTable.colour(grey, at: LookPosition(warmth: 1, water: 0)).x, grey.x)
        XCTAssertLessThan(LookTable.colour(grey, at: LookPosition(warmth: -1, water: 0)).x, grey.x)
        XCTAssertEqual(simd_distance(LookTable.colour(grey, at: LookPosition(warmth: 0, water: 1)), grey), 0, accuracy: 0.001)
        let water = SIMD3<Float>(0.05, 0.2, 0.4)
        let chroma = ColorCorrection.oklch(water).y
        XCTAssertGreaterThan(ColorCorrection.oklch(LookTable.colour(water, at: LookPosition(warmth: 0, water: 1))).y, chroma)
        XCTAssertLessThan(ColorCorrection.oklch(LookTable.colour(water, at: LookPosition(warmth: 0, water: -1))).y, chroma)
    }

    func testHighlightsStayAndExtremesAreFinite() {
        let white = SIMD3<Float>(repeating: 0.98)
        for warmth: Float in [-1, 1] {
            for water: Float in [-1, 1] {
                let p = LookPosition(warmth: warmth, water: water)
                XCTAssertEqual(simd_distance(LookTable.colour(white, at: p), white), 0, accuracy: 0.001)
                for colour: SIMD3<Float> in [.zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(-0.05, 0.5, 1.2)] {
                    let out = LookTable.colour(colour, at: p)
                    XCTAssertTrue(out.x.isFinite && out.y.isFinite && out.z.isFinite, "\(colour) \(p)")
                }
            }
        }
        XCTAssertEqual(LookPosition(warmth: .nan, water: 5).clamped, LookPosition(warmth: 0, water: 1))
    }
}
