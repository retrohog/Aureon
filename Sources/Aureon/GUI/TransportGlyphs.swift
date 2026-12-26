import SwiftUI

// The transport symbols, drawn as fine strokes instead of filled system symbols: one line weight, round joins, nothing else.

struct TransportGlyphShape: Shape {
    enum Kind { case play, pause, previous, next }
    let kind: Kind

    func path(in r: CGRect) -> Path {
        var p = Path()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        switch kind {
        case .play:
            p.move(to: pt(0.24, 0.10)); p.addLine(to: pt(0.90, 0.50)); p.addLine(to: pt(0.24, 0.90)); p.closeSubpath()
        case .pause:
            p.move(to: pt(0.30, 0.12)); p.addLine(to: pt(0.30, 0.88))
            p.move(to: pt(0.70, 0.12)); p.addLine(to: pt(0.70, 0.88))
        case .previous:
            p.move(to: pt(0.12, 0.14)); p.addLine(to: pt(0.12, 0.86))
            p.move(to: pt(0.90, 0.14)); p.addLine(to: pt(0.30, 0.50)); p.addLine(to: pt(0.90, 0.86)); p.closeSubpath()
        case .next:
            p.move(to: pt(0.88, 0.14)); p.addLine(to: pt(0.88, 0.86))
            p.move(to: pt(0.10, 0.14)); p.addLine(to: pt(0.70, 0.50)); p.addLine(to: pt(0.10, 0.86)); p.closeSubpath()
        }
        return p
    }
}

/// A transport symbol in the current foreground style.
struct TransportGlyph: View {
    let kind: TransportGlyphShape.Kind
    var size: CGFloat = 14
    var body: some View {
        // heavy solid glyphs with rounded corners: the shape is filled and outlined in the same colour, so every corner and bar end is round
        TransportGlyphShape(kind: kind)
            .fill()
            .overlay(TransportGlyphShape(kind: kind).stroke(style: StrokeStyle(lineWidth: TransportMetrics.stroke(size), lineCap: .round, lineJoin: .round)))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// One set of button sizes for the whole player: each regular icon in its button, previous/next, and play (in a filled circle).
struct PlayerSizes: Equatable {
    var icon: CGFloat, hit: CGFloat
    var skip: CGFloat, skipHit: CGFloat
    var play: CGFloat, playHit: CGFloat
}

enum TransportMetrics {
    /// The smallest hit area of a transport key.
    static let minHit: CGFloat = 44
    /// Line weight of the drawn glyphs: about 1.4 in a 24-point box, a little more for a large glyph so it does not look thin next to the others.
    static func stroke(_ glyph: CGFloat) -> CGFloat { max(2.4, glyph * 0.15) }
    /// The bottom bar.
    static let bar = PlayerSizes(icon: 18, hit: 36, skip: 22, skipHit: 44, play: 22, playHit: 44)
    static let capsule = PlayerSizes(icon: 17, hit: 36, skip: 20, skipHit: 44, play: 20, playHit: 46)
    /// Now Playing: scaled with the window, never smaller than the bar's.
    static func nowPlaying(_ k: CGFloat = 1) -> PlayerSizes {
        PlayerSizes(icon: max(bar.icon, 22 * k), hit: max(bar.hit, 44 * k), skip: max(bar.skip, 26 * k), skipHit: max(bar.skipHit, 52 * k),
                    play: max(bar.play, 32 * k), playHit: max(bar.playHit, 64 * k))
    }
}

extension View {
    /// The soft round fill under the pointer, shared by every regular player button.
    func softRound(pressed: Bool = false) -> some View { modifier(SoftRound(pressed: pressed)) }
}

private struct SoftRound: ViewModifier {
    let pressed: Bool
    @StateObject private var hover = Box(false)
    @Environment(\.isEnabled) private var enabled
    @Environment(\.barInk) private var bar
    func body(content: Content) -> some View {
        content
            .background(Circle().fill((bar?.ink ?? Brand.ink).opacity(pressed ? 0.14 : (hover.v && enabled ? 0.08 : 0))))
            .contentShape(Circle())
            .animation(Motion.touch, value: hover.v)
            .onHover { hover.v = $0 }
    }
}

/// A regular player button: one icon size, one button size, no ring; the accent when it is on.
struct PlayerIconStyle: ButtonStyle {
    var sizes = TransportMetrics.bar
    var on = false
    /// The colour when it is off; the theme's ink by default.
    var ink: Color? = nil
    func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration, style: self) }
    private struct Inner: View {
        let configuration: Configuration
        let style: PlayerIconStyle
        @Environment(\.isEnabled) private var enabled
        @Environment(\.barInk) private var bar
        var body: some View {
            configuration.label
                .font(Typo.sans(style.sizes.icon, .regular))
                .foregroundStyle(style.on ? (bar?.accentText ?? Brand.accentText) : (style.ink ?? bar?.ink ?? Brand.ink))
                .opacity(enabled ? 1 : 0.35)
                .frame(width: style.sizes.hit, height: style.sizes.hit)
                .softRound(pressed: configuration.isPressed)
        }
    }
}

/// The transport key: a heavy solid glyph in the theme's ink, the accent under the pointer, a slight press and a focus ring for the keyboard.
/// Play is `filled`: a circle of that colour with the glyph in the window's colour.
struct HairlineKeyStyle: ButtonStyle {
    var hit: CGFloat
    var filled = false
    func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration, hit: max(hit, TransportMetrics.minHit), filled: filled) }
    private struct Inner: View {
        let configuration: Configuration
        let hit: CGFloat
        let filled: Bool
        @StateObject private var hover = Box(false)
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.barInk) private var bar
        var body: some View {
            let lit = bar?.accentText ?? Brand.accentText
            let tint: Color = hover.v && enabled ? lit : (bar?.ink ?? Brand.ink).opacity(enabled ? 1 : 0.3)
            let face: Color = bar.map { $0.accent.opacity(enabled ? 1 : 0.4) } ?? tint
            return configuration.label
                .foregroundStyle(filled ? (bar?.onAccent ?? Brand.window) : tint)
                .frame(width: hit, height: hit)
                .background(Circle().fill(face).brightness(bar != nil && hover.v && enabled ? 0.06 : 0).opacity(filled ? 1 : 0))
                .overlay(Circle().strokeBorder(lit, lineWidth: 1.5).padding(filled ? -3 : 2).opacity(focused ? 1 : 0))
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed ? 0.94 : 1)
                .animation(Motion.touch, value: hover.v)
                .animation(Motion.touch, value: configuration.isPressed)
                .onHover { hover.v = $0 }
        }
    }
}

/// Shuffle, previous, play, next and repeat, for the bar and Now Playing.
struct TransportButtons: View {
    @EnvironmentObject var m: PlayerModel
    var sizes = TransportMetrics.bar
    var spacing: CGFloat = 8
    @Environment(\.barInk) private var bar

    var body: some View {
        HStack(spacing: spacing) {
            ShuffleButton(sizes: sizes, tint: bar?.soft ?? Brand.inkSecondary)
            TransportKey(kind: .previous, sizes: sizes)
            TransportKey(kind: .play, sizes: sizes)
            TransportKey(kind: .next, sizes: sizes)
            RepeatButton(sizes: sizes, tint: bar?.soft ?? Brand.inkSecondary)
        }
        .disabled(m.items.isEmpty)
    }
}

/// Previous, play or next with its shortcut. On the front panel the key under it is the button's shape, so the glyph is a plain one.
struct TransportKey: View {
    enum Kind { case previous, play, next }
    @EnvironmentObject var m: PlayerModel
    let kind: Kind
    var sizes = TransportMetrics.bar
    var panel = false

    var body: some View {
        let playing = m.isActive && m.status.state == .playing
        let size = kind == .play ? sizes.play : sizes.skip
        let key = Button { press() } label: { TransportGlyph(kind: glyph(playing), size: panel ? size * 0.75 : size) }
        Group {
            if panel { key.buttonStyle(PlayerIconStyle(sizes: sizes, on: kind == .play && playing)).keyboardShortcut(shortcut) }
            else { key.buttonStyle(HairlineKeyStyle(hit: kind == .play ? sizes.playHit : sizes.skipHit, filled: kind == .play)).keyboardShortcut(shortcut) }
        }
        .help(kind == .play ? "Play / pause" : name(playing)).accessibilityLabel(name(playing)).layoutProbe(probe)
    }

    private func press() {
        switch kind { case .previous: m.player.send(.previous); case .play: m.togglePlay(); case .next: m.player.send(.next) }
    }
    private func glyph(_ playing: Bool) -> TransportGlyphShape.Kind {
        switch kind { case .previous: .previous; case .play: playing ? .pause : .play; case .next: .next }
    }
    private func name(_ playing: Bool) -> String {
        switch kind { case .previous: "Previous"; case .play: playing ? "Pause" : "Play"; case .next: "Next" }
    }
    private var probe: String { switch kind { case .previous: "previous"; case .play: "play"; case .next: "next" } }
    private var shortcut: KeyboardShortcut {
        switch kind {
        case .previous: KeyboardShortcut(.leftArrow, modifiers: .command)
        case .play: KeyboardShortcut(.space, modifiers: [])
        case .next: KeyboardShortcut(.rightArrow, modifiers: .command)
        }
    }
}

/// The play key: a filled accent circle with the glyph in the label colour; it brightens under the pointer.
struct PlayKeyStyle: ButtonStyle {
    var size: CGFloat = 48
    func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration, size: size) }
    private struct Inner: View {
        let configuration: Configuration
        let size: CGFloat
        @StateObject private var hover = Box(false)
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .foregroundStyle(Brand.onAccent)
                .frame(width: size, height: size)
                .background(Circle().fill(Brand.accent))
                .brightness(configuration.isPressed ? -0.08 : (hover.v && enabled ? 0.06 : 0))
                .opacity(enabled ? 1 : 0.4)
                .scaleEffect(hover.v && enabled && !configuration.isPressed ? 1.04 : 1)
                .contentShape(Circle())
                .animation(Motion.touch, value: hover.v)
                .animation(Motion.touch, value: configuration.isPressed)
                .onHover { hover.v = $0 }
        }
    }
}
