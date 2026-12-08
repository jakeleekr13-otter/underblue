import Foundation

struct FilterSettings: Sendable, Equatable {
    /// Picking another preset puts the LUT dot back (Jake, 7 Dec 2026).
    var preset: DivePreset = .natural { didSet { if preset != oldValue { look = .zero } } }
    /// Used only by the LUT preset. Not saved.
    var look = LookPosition.zero
    static let defaultIntensity: Float = 0.8
    var intensity: Float = defaultIntensity
    var analysis: WaterAnalysis = .neutral
    /// Used only by the Custom preset. Every other preset ignores them.
    var adjustments = CustomAdjustments()
    /// Custom and LUT have no intensity slider. They render at the default intensity, so both at 0 equal Natural at its default.
    static let customStrength: Float = defaultIntensity
    /// The strength the pipelines blend with: the slider value, or customStrength for Custom.
    var appliedIntensity: Float { preset.hasFixedStrength ? Self.customStrength : intensity }
}

/// The Custom preset's five sliders. Each is a position in -1...1 (shown as -100...+100).
/// Zero is the automatic result. ColorCorrection.make turns them into correction values.
struct CustomAdjustments: Sendable, Equatable {
    var brightness: Float = 0
    var contrast: Float = 0
    var saturation: Float = 0
    var clarity: Float = 0
    var temperature: Float = 0
    static let zero = Self()
    /// Change at a full slider (position -1 or +1). Provisional: these caps will be re-measured.
    enum Caps {
        static let brightnessDown: Float = 0.25     // taken from midLift
        static let brightnessUp: Float = 0.075      // added to shadowLift
        static let brightnessUpMid: Float = 0.15     // added to midLift
        static let contrastDown: Float = 0.70       // toneCurve, below zero it bends the tones above the pivot
        static let contrastUp: Float = 0.15
        static let contrastGain: Float = 0.05       // taken from the global contrast gain (Contrast down only)
        static let saturationDown: Float = 0.45     // saturation
        static let saturationUp: Float = 0.35       // times (1 - 0.6 x neon)
        static let clarityDown: Float = 1           // relative change of clarity and definition
        static let clarityUp: Float = 0.75
        static let temperature: Float = 1500        // kelvin added to warmth
    }
    /// Every position in -1...1. A value that is not finite becomes 0.
    var clamped: Self {
        func fix(_ x: Float) -> Float { x.isFinite ? min(1, max(-1, x)) : 0 }
        return Self(brightness: fix(brightness), contrast: fix(contrast), saturation: fix(saturation),
                    clarity: fix(clarity), temperature: fix(temperature))
    }
    /// Brightness, contrast and saturation up all brighten or add colour, so their positive parts share
    /// one budget: when their sum is above `upBudget`, each positive part is scaled by `upBudget` / sum.
    static let upBudget: Float = 1.5
    var budgeted: Self {
        var v = clamped
        let sum = max(0, v.brightness) + max(0, v.contrast) + max(0, v.saturation)
        guard sum > Self.upBudget else { return v }
        for key in [\Self.brightness, \.contrast, \.saturation] where v[keyPath: key] > 0 { v[keyPath: key] *= Self.upBudget / sum }
        return v
    }
}
