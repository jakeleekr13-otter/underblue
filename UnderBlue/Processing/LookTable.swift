import CoreImage
import Foundation
import os
import simd

/// The LUT preset's pad position, -1...1 on both axes. Zero is the Natural result. Not saved.
struct LookPosition: Sendable, Equatable {
    var warmth: Float = 0
    var water: Float = 0
    static let zero = Self()
    var clamped: Self {
        func fix(_ x: Float) -> Float { x.isFinite ? min(1, max(-1, x)) : 0 }
        return Self(warmth: fix(warmth), water: fix(water))
    }
}

/// The look on top of Natural (docs/LUTPresets.md). `colour` is the look function; `data` tabulates it for Core Image.
/// All strengths are provisional until the axis and guard stages (L3, L4).
enum LookTable {
    static let dimension = 17
    /// Red added at full warmth, as a share of green. Blue lost at full warmth.
    static let redFromGreen: Float = 0.12, blueCut: Float = 0.06
    /// Water chroma gain and lightness loss at full "vivid water".
    static let waterChromaGain: Float = 0.22, waterDarken: Float = 0.07

    /// A linear Rec. 2020 colour with the look at `position`.
    static func colour(_ c: SIMD3<Float>, at position: LookPosition) -> SIMD3<Float> {
        let p = position.clamped
        guard p != .zero else { return c }
        func smoothstep(_ low: Float, _ high: Float, _ x: Float) -> Float {
            let t = min(1, max(0, (x - low) / (high - low)))
            return t * t * (3 - 2 * t)
        }
        let luma = SIMD3<Float>(0.2627, 0.6780, 0.0593)
        let y = simd_dot(c, luma)
        // Highlights stay as Natural left them: its shoulder ran before this step.
        let fade = 1 - smoothstep(0.75, 0.95, y)
        let lch = ColorCorrection.oklch(c)
        let water = smoothstep(180, 215, lch.z) * (1 - smoothstep(270, 295, lch.z)) * smoothstep(0.04, 0.10, lch.y)

        var out = c
        let warm = p.warmth * fade * (1 - 0.8 * water)
        if warm != 0 {
            out.x = max(c.x * 0.5, c.x + warm * redFromGreen * c.y)
            out.z = c.z * (1 - warm * blueCut)
            let after = simd_dot(out, luma)
            if after > 1e-6 { out *= y / after }
        }
        let vivid = p.water * fade * water
        if vivid != 0 {
            var lab = ColorCorrection.oklab(out)
            let scale = 1 + vivid * waterChromaGain
            lab = SIMD3(lab.x * (1 - vivid * waterDarken), lab.y * scale, lab.z * scale)
            out = ColorCorrection.linear(fromOKLab: lab)
        }
        return out
    }

    /// The table is indexed in gamma-encoded working space (linear Rec. 2020), so shadows get enough cells and no
    /// camera colour falls outside it.
    static let gamma: Float = 2.2

    /// The layout CIColorCube reads: red changes fastest.
    static func data(at position: LookPosition) -> Data {
        var values = [Float]()
        values.reserveCapacity(dimension * dimension * dimension * 4)
        let grid = (0..<dimension).map { pow(Float($0) / Float(dimension - 1), gamma) }
        func encode(_ x: Float) -> Float { pow(min(1, max(0, x)), 1 / gamma) }
        for b in grid {
            for g in grid {
                for r in grid {
                    let out = colour(SIMD3(r, g, b), at: position)
                    values += [encode(out.x), encode(out.y), encode(out.z), 1]
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private static let cache = OSAllocatedUnfairLock<(position: LookPosition, data: Data)?>(initialState: nil)

    private static func cachedData(at position: LookPosition) -> Data {
        if let hit = cache.withLock({ $0 }), hit.position == position { return hit.data }
        let made = data(at: position)
        cache.withLock { $0 = (position, made) }
        return made
    }

    /// `image` with the look of `settings`. Any other preset, or the pad centre, returns the image itself.
    /// SDR only: the cube clips values above 1, so HDR video passes a zero position.
    static func applied(to image: CIImage, settings: FilterSettings) -> CIImage {
        let position = settings.look.clamped
        guard settings.preset == .lut, position != .zero else { return image }
        let encoded = image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 / gamma])
        let looked = encoded.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": dimension, "inputCubeData": cachedData(at: position)
        ])
        return looked.applyingFilter("CIGammaAdjust", parameters: ["inputPower": gamma]).cropped(to: image.extent)
    }
}
