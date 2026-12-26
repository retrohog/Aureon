import SwiftUI

// The player of the Paper theme: a rounded bar in the colours of the other half (dark on the cream window by day, cream on the dark one by night), with the
// cover as the label of a record.

/// The colours of controls that sit on a bar of its own colour. Without one they take the theme's.
struct BarInk: Equatable {
    let fillRGB: RGB, inkRGB: RGB, softRGB: RGB, accentRGB: RGB, accentTextRGB: RGB
    var isLight: Bool { WCAG.luminance(fillRGB) > 0.4 }
    var fill: Color { fillRGB.color }
    var ink: Color { inkRGB.color }
    var soft: Color { softRGB.color }
    var accent: Color { accentRGB.color }
    var accentText: Color { accentTextRGB.color }
    var onAccent: Color { WCAG.onColor(accentRGB).color }

    init(fill: UInt32, ink: UInt32, soft: UInt32, accent: RGB) {
        fillRGB = Theme.rgbValue(fill); inkRGB = Theme.rgbValue(ink); softRGB = Theme.rgbValue(soft)
        let up = WCAG.luminance(fillRGB) < 0.4
        accentRGB = WCAG.fit(accent, against: fillRGB, minimum: 3, towardWhite: up)
        accentTextRGB = WCAG.fit(accent, against: fillRGB, minimum: 4.5, towardWhite: up)
    }
}

private struct BarInkKey: EnvironmentKey { static let defaultValue: BarInk? = nil }
extension EnvironmentValues {
    var barInk: BarInk? {
        get { self[BarInkKey.self] }
        set { self[BarInkKey.self] = newValue }
    }
}

extension Theme {
    var hasCapsuleBar: Bool { family == "cream" }
    /// The accent of the drawing the theme comes from; the page needs a deeper one to read on cream, the bar does not. A colour the person picked is kept.
    private var barAccent: RGB { accentRGB == Theme.named(id).accentRGB ? Theme.rgbValue(0xEE6A48) : accentRGB }
    var barInk: BarInk {
        isLight ? BarInk(fill: 0x1B1C22, ink: 0xFBF4E6, soft: 0xB9B1A2, accent: barAccent) : BarInk(fill: 0xFAF0DC, ink: 0x1B1C22, soft: 0x665D4C, accent: barAccent)
    }
    /// Panels and tiles that lie on the page.
    var cardRGB: RGB { isLight ? canvasRGB.mixed(with: RGB(1, 1, 1), 0.75) : canvasRGB.mixed(with: panel2RGB, 0.5) }
}

struct CapsuleBar: View {
    @EnvironmentObject var m: PlayerModel

    static let height: CGFloat = 88, side: CGFloat = 24, above: CGFloat = 12, below: CGFloat = 20
    static let disc: CGFloat = 68, leading: CGFloat = 10, trailing: CGFloat = 26, gap: CGFloat = 14, keyGap: CGFloat = 4
    static let timeWidth: CGFloat = 52, timeGap: CGFloat = 10, lineRange: ClosedRange<CGFloat> = 150...380

    static func centreWidth(line: CGFloat) -> CGFloat { line + 2 * (timeWidth + timeGap) }
    /// What a bar of this width has room for, and how long its seek line is. Things leave in the same order as in the usual bar.
    static func plan(bar w: CGFloat, _ o: BarOptions = BarOptions()) -> (parts: PlayerBar.Plan, line: CGFloat) {
        var p = PlayerBar.Plan()
        func room() -> CGFloat {
            let left = leading + PlayerBar.leftWidth(p, o) - PlayerBar.coverSide + disc, right = trailing + PlayerBar.rightWidth(p, o)
            return w - 2 * (max(left, right) + gap)
        }
        let order: [WritableKeyPath<PlayerBar.Plan, Bool>] = [\.tag, \.volume, \.sleep, \.add]
        for next in order {
            if room() >= centreWidth(line: lineRange.lowerBound) { break }
            p[keyPath: next] = false
        }
        return (p, min(lineRange.upperBound, max(lineRange.lowerBound, room() - centreWidth(line: 0))))
    }

    var body: some View {
        let ink = m.theme.barInk
        GeometryReader { g in row(width: g.size.width, ink).frame(width: g.size.width, height: g.size.height) }
            .frame(height: Self.height)
            .background(Capsule().fill(ink.fill).shadow(color: .black.opacity(m.theme.isLight ? 0.16 : 0.35), radius: 18, y: 8))
            .layoutProbe("capsule")
            .padding(.horizontal, Self.side).padding(.top, Self.above).padding(.bottom, Self.below)
            .environment(\.barInk, ink)
    }

    private func row(width: CGFloat, _ ink: BarInk) -> some View {
        let o = m.layout.bar, plan = Self.plan(bar: width, o)
        let side = max(0, (width - Self.centreWidth(line: plan.line)) / 2 - Self.gap)
        return ZStack {
            HStack(spacing: 0) {
                NowPlayingSummary(showsHeart: o.like, showsAdd: plan.parts.add && o.add, coverSide: Self.disc, record: true).frame(width: max(0, side - Self.leading), alignment: .leading)
                Spacer(minLength: 0)
                BarRightColumn(plan: plan.parts, options: o).frame(width: max(0, side - Self.trailing), alignment: .trailing)
            }
            .padding(.leading, Self.leading).padding(.trailing, Self.trailing)
            VStack(spacing: 2) {
                TransportButtons(sizes: TransportMetrics.capsule, spacing: Self.keyGap)
                HStack(spacing: Self.timeGap) {
                    BarTime(remaining: false).frame(width: Self.timeWidth, alignment: .trailing)
                    WaveformScrubber(style: .pill, tint: ink.accent).frame(width: plan.line)
                    BarTime(remaining: true).frame(width: Self.timeWidth, alignment: .leading)
                }
            }
        }
    }
}

/// The cover as the label of a black record.
struct RecordCover<Label: View>: View {
    @Environment(\.barInk) private var bar
    @ViewBuilder var label: Label

    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            ZStack {
                Circle().fill(Theme.rgb(0x101014))
                ForEach(0..<5, id: \.self) { i in
                    Circle().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75).padding(d * (0.05 + 0.045 * CGFloat(i)))
                }
                Circle().fill(AngularGradient(colors: [.clear, .white.opacity(0.12), .clear, .clear, .white.opacity(0.12), .clear], center: .center)).padding(d * 0.02)
                label.frame(width: d * 0.48, height: d * 0.48).clipShape(Circle())
                Circle().fill(bar?.fill ?? Brand.window).frame(width: max(2.5, d * 0.04), height: max(2.5, d * 0.04))
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

/// The line of the capsule: always with its thumb, in the bar's own colours. Live radio shows the track only.
struct PillTrack: View {
    let width: CGFloat
    let fraction: CGFloat
    let enabled: Bool
    let live: Bool
    let tint: Color
    @Environment(\.barInk) private var bar

    var body: some View {
        let ink = bar?.ink ?? Brand.ink
        ZStack(alignment: .leading) {
            Capsule().fill(ink.opacity(0.2)).frame(width: width, height: 6)
            if enabled, !live {
                Capsule().fill(tint).frame(width: max(6, width * fraction), height: 6)
                Circle().fill(ink).frame(width: 14, height: 14).offset(x: min(max(0, width * fraction - 7), width - 14))
            }
        }
        .allowsHitTesting(false)
    }
}

/// The look a new version brings. It is put on once, over whatever was chosen before; every choice made after that is kept.
enum NewLook {
    static let key = "aureon.look.version", version = 1

    static func apply(to d: UserDefaults) {
        guard d.integer(forKey: key) < version else { return }
        d.set(version, forKey: key)
        d.set(Theme.standardFamily, forKey: PlayerModel.familyKey)
        d.set(AppearanceMode.system.rawValue, forKey: "aureon.appearance")
        // a colour or a black window picked for the old theme would hide the new one
        var look = LookSettings.load(d, environment: [:])
        look.accentHex = nil; look.pureBlack = false; look.brightness = 0
        look.save(d)
        var layout = WindowLayout.load(d)
        layout.shownSidebar = .wide
        layout.save(d)
        if let old = d.data(forKey: "aureon.viewOptions"), var v = try? JSONDecoder().decode([String: ViewOptions].self, from: old), var albums = v[Tab.albums.rawValue] {
            albums.shelf = true
            v[Tab.albums.rawValue] = albums
            if let data = try? JSONEncoder().encode(v) { d.set(data, forKey: "aureon.viewOptions") }
        }
    }
}
