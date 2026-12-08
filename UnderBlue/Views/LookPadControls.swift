import SwiftUI

/// The 2D pad shown when the LUT preset is active (docs/LUTPresets.md, L7).
/// Warmth runs left (cool) to right (warm). Water runs bottom (calm) to top (vivid).
struct LookPadControls: View {
    @Binding var look: LookPosition
    /// The app-chosen position. A hollow ring marks it. Auto position (L5) stays .zero until that stage.
    var autoPosition: LookPosition = .zero

    @State private var padDragging = false
    @State private var startLook = LookPosition.zero
    @State private var hapticTrigger = 0

    /// The pad's side. It leaves room beside it: a drag on the pad never scrolls, so a pad as wide as the screen
    /// filled the editor's control area and the presets above could not be reached (iPhone 17, 8 Dec 2026).
    var side: CGFloat = 210

    var body: some View {
        HStack(spacing: 20) {
            pad.frame(width: side, height: side)
            VStack(alignment: .leading, spacing: 10) {
                readout(look.warmth, low: "Cool", high: "Warm")
                readout(look.water, low: "Calm", high: "Vivid")
                // Back to the auto position. No confirmation: the position is not saved, and only one pair is lost.
                Button("Reset") {
                    withAnimation(.easeOut(duration: 0.2)) { look = autoPosition }
                }
                .buttonStyle(.bordered).frame(minHeight: 44)
                .disabled(look == autoPosition)
            }
            .fixedSize()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
        .sensoryFeedback(.selection, trigger: hapticTrigger)
    }

    /// The word for the side the dot is on, and how far: "Warm 30", "Cool 20", or the high word at 0.
    /// Each part keeps the width of its widest form (both words, "100"). The group is centred, so a width that
    /// followed the digits or the word moved the pad on every drag (iPhone 17, 8 Dec 2026).
    private func readout(_ x: Float, low: LocalizedStringKey, high: LocalizedStringKey) -> some View {
        let value = Int((min(1, max(-1, x)) * 100).rounded())
        return HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                Text(low).opacity(value < 0 ? 1 : 0)
                Text(high).opacity(value < 0 ? 0 : 1)
            }.foregroundStyle(.secondary)
            ZStack(alignment: .trailing) {
                Text(verbatim: "100").hidden()
                Text(verbatim: "\(abs(value))")
            }.monospacedDigit()
        }
        .font(.subheadline)
        .accessibilityHidden(true)
    }

    static let dot: CGFloat = 18
    static let cells = 4

    /// The square is measured on its own, so the drawing, the dot and the drag all use the same side.
    /// (A GeometryReader around the whole pad measured the space offered, not the square drawn.)
    private var pad: some View {
        Color.clear.aspectRatio(1, contentMode: .fit).overlay {
            GeometryReader { geo in padContent(size: min(geo.size.width, geo.size.height)) }
        }
    }

    private func padContent(size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        return ZStack {
            // A faint hint of each direction: cool blue to warm amber across, more colour upward.
            shape.fill(LinearGradient(colors: [Color.blue.opacity(0.22), Color.orange.opacity(0.22)], startPoint: .leading, endPoint: .trailing))
            shape.fill(LinearGradient(colors: [Color.black.opacity(0.35), Color.clear], startPoint: .bottom, endPoint: .top))
            grid(size: size)
            shape.strokeBorder(Color.white.opacity(0.15), lineWidth: 1)

            edgeLabel("Cool", .leading, size: size)
            edgeLabel("Warm", .trailing, size: size)
            edgeLabel("Vivid", .top, size: size)
            edgeLabel("Calm", .bottom, size: size)

            // Hollow ring: the auto position
            Circle().stroke(Color.white.opacity(0.7), lineWidth: 2)
                .frame(width: Self.dot + 6, height: Self.dot + 6)
                .position(point(autoPosition, in: size))

            // Filled dot: current position
            Circle().fill(Color.mint)
                .overlay(Circle().stroke(Color.white, lineWidth: 2))
                .shadow(color: .black.opacity(0.4), radius: 3)
                .frame(width: Self.dot, height: Self.dot)
                .position(point(look, in: size))
                .animation(padDragging ? nil : .easeOut(duration: 0.2), value: look)
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !padDragging {
                        padDragging = true
                        startLook = look
                    }
                    // The dot follows the finger 1:1: one unit is the dot's reach from the centre.
                    let reach = Float(size / 2 - Self.dot / 2 - 4)
                    guard reach > 0 else { return }
                    let moved = LookPosition(
                        warmth: startLook.warmth + Float(value.translation.width) / reach,
                        water: startLook.water - Float(value.translation.height) / reach
                    ).clamped
                    checkHaptic(from: look, to: moved)
                    look = moved
                }
                .onEnded { _ in padDragging = false }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                withAnimation(.easeOut(duration: 0.2)) { look = autoPosition }
            })
            // VoiceOver gets one adjustable value per axis.
            .accessibilityRepresentation {
                VStack {
                    Slider(value: axis(\.warmth), in: -1...1, step: 0.1)
                        .accessibilityLabel(Text(verbatim: "\(String(localized: "Cool")) – \(String(localized: "Warm"))"))
                        .accessibilityValue(Text(Self.valueText(look.warmth)))
                    Slider(value: axis(\.water), in: -1...1, step: 0.1)
                        .accessibilityLabel(Text(verbatim: "\(String(localized: "Calm")) – \(String(localized: "Vivid"))"))
                        .accessibilityValue(Text(Self.valueText(look.water)))
                }
            }
            .focusable()
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                var v = look
                let step: Float = 0.1
                switch press.key {
                case .leftArrow:  v.warmth = max(-1, v.warmth - step)
                case .rightArrow: v.warmth = min(1, v.warmth + step)
                case .upArrow:    v.water = min(1, v.water + step)
                case .downArrow:  v.water = max(-1, v.water - step)
                default: ()
                }
                look = v
                return .handled
            }
    }

    /// Where a position sits in the square. At ±1 the whole dot stays inside the frame.
    nonisolated static func point(_ position: LookPosition, in size: CGFloat) -> CGPoint {
        let p = position.clamped
        let reach = max(0, size / 2 - dot / 2 - 4)
        return CGPoint(x: size / 2 + CGFloat(p.warmth) * reach, y: size / 2 - CGFloat(p.water) * reach)
    }
    private func point(_ position: LookPosition, in size: CGFloat) -> CGPoint { Self.point(position, in: size) }

    /// Thin cell lines, and the two centre axes a little stronger.
    private func grid(size: CGFloat) -> some View {
        let step = size / CGFloat(Self.cells)
        return ZStack {
            Path { p in
                for i in 1..<Self.cells where i * 2 != Self.cells {
                    let x = CGFloat(i) * step
                    p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size))
                    p.move(to: CGPoint(x: 0, y: x)); p.addLine(to: CGPoint(x: size, y: x))
                }
            }.stroke(Color.white.opacity(0.08), lineWidth: 1)
            Path { p in
                p.move(to: CGPoint(x: size / 2, y: 0)); p.addLine(to: CGPoint(x: size / 2, y: size))
                p.move(to: CGPoint(x: 0, y: size / 2)); p.addLine(to: CGPoint(x: size, y: size / 2))
            }.stroke(Color.white.opacity(0.2), lineWidth: 1)
        }
    }

    private func edgeLabel(_ key: LocalizedStringKey, _ edge: Alignment, size: CGFloat) -> some View {
        Text(key).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
            .padding(6).frame(width: size, height: size, alignment: edge)
    }

    private func axis(_ key: WritableKeyPath<LookPosition, Float>) -> Binding<Double> {
        Binding(get: { Double(look[keyPath: key]) }, set: { look[keyPath: key] = Float($0); look = look.clamped })
    }

    /// "+30", "0" or "-30", as the Custom sliders show.
    nonisolated static func valueText(_ x: Float) -> String { CustomAdjustmentControls.valueText(x) }

    private func checkHaptic(from old: LookPosition, to new: LookPosition) {
        let aw = autoPosition.warmth, av = autoPosition.water
        if (old.warmth - aw) * (new.warmth - aw) < 0 || (old.water - av) * (new.water - av) < 0 {
            hapticTrigger += 1
        }
    }
}
