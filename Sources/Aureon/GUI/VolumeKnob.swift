import SwiftUI

/// How turning becomes a level. Pure, so the rules are testable. Angles are degrees from upright, clockwise.
enum KnobMath {
    static let sweep = 270.0
    static let marks = 11

    static func angle(for value: Double) -> Double { (min(1, max(0, value)) - 0.5) * sweep }

    /// Nil close to the centre, where a point of movement would be a quarter turn.
    static func angle(at p: CGPoint, size: CGFloat) -> Double? {
        let x = p.x - size / 2, y = p.y - size / 2
        guard hypot(x, y) >= max(6, size * 0.12) else { return nil }
        return Double(atan2(x, -y)) * 180 / .pi
    }

    /// The level after the pointer moved around the knob. Only the movement counts, so pressing the knob anywhere never makes the volume jump.
    static func turned(_ value: Double, from a: Double, to b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        return min(1, max(0, value + d / sweep))
    }

    static func isLit(mark i: Int, value: Double) -> Bool { value > 0.001 && Double(i) / Double(marks - 1) <= value + 0.001 }
}

/// The volume as a knob: drag around it to turn it. The keys, the wheel and the double-click are the slider's.
struct VolumeKnob: View {
    @Binding var value: Double
    var enabled = true
    var limit: Double = 1
    var size: CGFloat = 48

    @Environment(\.barInk) private var bar
    @StateObject private var hover = Box(false)
    /// The level being turned, kept here because a device may round what it is given and small turns would get lost.
    @StateObject private var turning = Box<Double?>(nil)
    @StateObject private var last = Box<Double?>(nil)
    @FocusState private var focused: Bool
    @AppStorage(ScrollVolumeMode.storageKey) private var scrollMode = ScrollVolumeMode.optionOnly.rawValue
    private var mode: ScrollVolumeMode { ScrollVolumeMode(rawValue: scrollMode) ?? .optionOnly }

    var body: some View {
        let light = bar?.isLight ?? Theme.current.isLight, accent = bar?.accent ?? Brand.accent, shown = min(1, max(0, turning.v ?? value)), cap = size * 0.7
        ZStack {
            KnobMarks(lit: (0..<KnobMath.marks).filter { KnobMath.isLit(mark: $0, value: shown) }.count, limit: limit, on: accent, off: (bar?.ink ?? Brand.ink).opacity(0.28)).equatable()
            KnobCap(light: light).equatable().frame(width: cap, height: cap)
                .overlay(Circle().strokeBorder(bar?.accentText ?? Brand.accentText, lineWidth: 1.5).padding(-2).opacity(focused ? 1 : 0))
            Capsule().fill(accent).frame(width: max(2.5, cap * 0.07), height: cap * 0.26).offset(y: -cap * 0.25).rotationEffect(.degrees(KnobMath.angle(for: shown)))
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .onHover { hover.v = $0 }
        .gesture(DragGesture(minimumDistance: 0).onChanged { d in
            guard enabled else { return }
            if turning.v == nil {
                turning.v = value; focused = true
                last.v = KnobMath.angle(at: d.startLocation, size: size)
            }
            let now = KnobMath.angle(at: d.location, size: size)
            if let was = last.v, let now, let level = turning.v {
                let next = min(max(limit, level), KnobMath.turned(level, from: was, to: now))
                if next != level { turning.v = next; value = next }
            }
            last.v = now
        }.onEnded { _ in turning.v = nil; last.v = nil })
        .scrollAdjustable(hovering: hover.v && enabled && mode != .off, plainWheel: mode.takesPlainWheel) { notches in
            value = ScrollVolumeMode.apply(value: value, notches: notches)
            return true
        }
        .focusable(enabled).focused($focused).focusEffectDisabledCompat()
        .onKeyPressCompat(.leftArrow, whileFocused: focused, repeats: true) { k in value = VolumeMath.key(-1, current: value, fine: k.modifiers.contains(.option)); return .handled }
        .onKeyPressCompat(.rightArrow, whileFocused: focused, repeats: true) { k in value = VolumeMath.key(1, current: value, fine: k.modifiers.contains(.option)); return .handled }
        .onKeyPressCompat(.downArrow, whileFocused: focused, repeats: true) { k in value = VolumeMath.key(-1, current: value, fine: k.modifiers.contains(.option)); return .handled }
        .onKeyPressCompat(.upArrow, whileFocused: focused, repeats: true) { k in value = VolumeMath.key(1, current: value, fine: k.modifiers.contains(.option)); return .handled }
        .opacity(enabled ? 1 : 0.6)
        .accessibilityElement().accessibilityLabel("Volume").accessibilityValue(Text("\(Int((value * 100).rounded())) percent"))
        .accessibilityAdjustableAction { dir in value = VolumeMath.key(dir == .increment ? 1 : -1, current: value, step: 0.05) }
        .help("Turn it by dragging around it, hold ⌥ and scroll, or use the arrow keys.")
    }
}

/// The ring of marks, lit up to the level, with the safety limit as a dot.
private struct KnobMarks: View, Equatable {
    let lit: Int
    let limit: Double
    let on: Color
    let off: Color

    var body: some View {
        Canvas { ctx, size in
            let r = size.width / 2
            func at(_ degrees: Double, _ d: CGFloat) -> CGPoint {
                let a = degrees * .pi / 180
                return CGPoint(x: r + d * CGFloat(sin(a)), y: r - d * CGFloat(cos(a)))
            }
            for i in 0..<KnobMath.marks {
                let a = KnobMath.angle(for: Double(i) / Double(KnobMath.marks - 1))
                var p = Path()
                p.move(to: at(a, r * 0.84)); p.addLine(to: at(a, r * 0.95))
                ctx.stroke(p, with: .color(i < lit ? on : off), style: StrokeStyle(lineWidth: max(1.5, r * 0.045), lineCap: .round))
            }
            if limit < 1 {
                let c = at(KnobMath.angle(for: limit), r * 0.77)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 1.5, y: c.y - 1.5, width: 3, height: 3)), with: .color(Brand.caution))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The metal: a ribbed skirt and a turned cap. It never changes while the knob turns; only the pointer moves.
private struct KnobCap: View, Equatable {
    let light: Bool

    private static func metal(_ light: Bool) -> [Color] {
        (light ? [0x9A9082, 0xEDE5D7, 0x9A9082, 0xDCD3C4, 0x8A8072, 0xEDE5D7, 0x9A9082] : [0x4A443B, 0xA89C88, 0x4A443B, 0x8F8472, 0x38332C, 0xA89C88, 0x4A443B]).map { Theme.rgb(UInt32($0)) }
    }

    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            ZStack {
                Circle().fill(Theme.rgb(light ? 0x7D7364 : 0x2A2621)).shadow(color: .black.opacity(light ? 0.3 : 0.55), radius: d * 0.06, y: d * 0.05)
                Canvas { ctx, size in
                    let r = size.width / 2, n = d < 50 ? 30 : 60
                    var ribs = Path()
                    for i in 0..<n {
                        let a = Double(i) / Double(n) * 2 * .pi
                        ribs.move(to: CGPoint(x: r + r * 0.86 * CGFloat(sin(a)), y: r - r * 0.86 * CGFloat(cos(a))))
                        ribs.addLine(to: CGPoint(x: r + r * 0.98 * CGFloat(sin(a)), y: r - r * 0.98 * CGFloat(cos(a))))
                    }
                    ctx.stroke(ribs, with: .color(Theme.rgb(light ? 0xB9AE9D : 0x5B5347)), lineWidth: 1)
                }
                Circle().fill(AngularGradient(colors: Self.metal(light), center: .center)).padding(d * 0.09)
                    .overlay(Circle().strokeBorder(Color.white.opacity(light ? 0.6 : 0.16), lineWidth: 0.75).padding(d * 0.09))
            }
        }
        .accessibilityHidden(true)
    }
}
