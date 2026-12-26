import SwiftUI

// The hi-fi player bar (the Receiver theme's own, or chosen in any theme): the front panel of a hi-fi receiver. Needle meters, keys, a tuning dial that is the seek bar, and the volume knob.

extension Theme {
    var hasFrontPanel: Bool { family == "receiver" }
}

/// What the panel has room for. Pure, so the rule is testable.
struct ReceiverPlan: Equatable {
    var meters: Bool
    var quality: Bool
    var dial: CGFloat

    static let height: CGFloat = 128
    static let wood: CGFloat = 14, margin: CGFloat = 16, gap: CGFloat = 16
    static let key = CGSize(width: 42, height: 36), keyGap: CGFloat = 6
    static let meterWidth: CGFloat = 88, knob: CGFloat = 86, knobWidth: CGFloat = 92
    static let dialMinimum: CGFloat = 336, dialMaximum: CGFloat = 860

    static func keysWidth(_ columns: Int) -> CGFloat { CGFloat(columns) * key.width + CGFloat(max(0, columns - 1)) * keyGap }

    static func make(width: CGFloat, _ o: BarOptions = BarOptions()) -> ReceiverPlan {
        let fixed = 2 * (wood + margin) + keysWidth(3) + keysWidth(PanelKey.columns(PanelKey.right(o))) + knobWidth + 3 * gap
        let room = width - fixed, meters = room - meterWidth - gap >= dialMinimum
        let dial = min(dialMaximum, max(0, meters ? room - meterWidth - gap : room))
        return ReceiverPlan(meters: meters, quality: o.quality && dial >= 480, dial: dial)
    }
}

/// The keys at the right of the dial, in two rows. Mute is always one of them.
enum PanelKey: String, Identifiable {
    case lyrics, queue, add, output, sleep, fullScreen, mute
    var id: String { rawValue }
    static func right(_ o: BarOptions) -> [PanelKey] {
        let keys: [(PanelKey, Bool)] = [(.lyrics, o.lyrics), (.queue, o.queue), (.add, o.add), (.output, o.output), (.sleep, o.sleep), (.fullScreen, o.fullScreen), (.mute, true)]
        return keys.compactMap { $0.1 ? $0.0 : nil }
    }
    static func columns(_ keys: [PanelKey]) -> Int { (keys.count + 1) / 2 }
}

struct ReceiverBar: View {
    @EnvironmentObject var m: PlayerModel

    /// The panel keeps its own light or dark face in every colour, so what sits on it takes inks made for that face, not the page's.
    static func ink(_ t: Theme) -> BarInk {
        t.isLight ? BarInk(fill: 0xDFD8CB, ink: 0x25211C, soft: 0x564C40, accent: t.accentRGB) : BarInk(fill: 0x2B2722, ink: 0xF3E6CF, soft: 0xBBAB93, accent: t.accentRGB)
    }

    var body: some View {
        GeometryReader { g in row(ReceiverPlan.make(width: g.size.width, m.layout.bar)).frame(width: g.size.width, height: g.size.height) }
            .frame(height: ReceiverPlan.height)
            .background(PanelFace(light: m.theme.isLight).equatable())
            .onAppear { m.updateAnalysisActivity() }
            .onDisappear { m.updateAnalysisActivity() }
            .environment(\.barInk, Self.ink(m.theme))
    }

    private func row(_ plan: ReceiverPlan) -> some View {
        let o = m.layout.bar, item = m.focusItem
        return HStack(spacing: 0) {
            if plan.meters { PanelMeters().frame(width: ReceiverPlan.meterWidth); Spacer(minLength: ReceiverPlan.gap) }
            VStack(alignment: .leading, spacing: ReceiverPlan.keyGap) {
                HStack(spacing: ReceiverPlan.keyGap) {
                    TransportKey(kind: .previous, panel: true).keyCap()
                    TransportKey(kind: .play, panel: true).keyCap()
                    TransportKey(kind: .next, panel: true).keyCap()
                }
                .disabled(m.items.isEmpty)
                HStack(spacing: ReceiverPlan.keyGap) {
                    Group {
                        ShuffleButton().keyCap()
                        RepeatButton().keyCap()
                    }.disabled(m.items.isEmpty)
                    if o.like { NPHeart(path: item?.isStream == true ? nil : item?.path, sizes: TransportMetrics.bar).keyCap() }
                }
            }
            .frame(width: ReceiverPlan.keysWidth(3), alignment: .leading)
            Spacer(minLength: ReceiverPlan.gap)
            TuningDial(quality: plan.quality).frame(width: plan.dial)
            Spacer(minLength: ReceiverPlan.gap)
            rightKeys(o)
            Spacer(minLength: ReceiverPlan.gap)
            knob.frame(width: ReceiverPlan.knobWidth)
        }
        .padding(.horizontal, ReceiverPlan.wood + ReceiverPlan.margin)
        // the button owns ⌘L, which keeps working when the button is put away
        .background { if !o.lyrics { LyricsButton().opacity(0).allowsHitTesting(false).accessibilityHidden(true) } }
    }

    private func rightKeys(_ o: BarOptions) -> some View {
        let keys = PanelKey.right(o), n = PanelKey.columns(keys)
        return VStack(alignment: .leading, spacing: ReceiverPlan.keyGap) {
            HStack(spacing: ReceiverPlan.keyGap) { ForEach(keys.prefix(n)) { key($0) } }
            HStack(spacing: ReceiverPlan.keyGap) { ForEach(keys.dropFirst(n)) { key($0) } }
        }
        .frame(width: ReceiverPlan.keysWidth(n), alignment: .leading)
    }

    @ViewBuilder private func key(_ k: PanelKey) -> some View {
        switch k {
        case .lyrics: LyricsButton().keyCap()
        case .queue: QueueButton().keyCap()
        case .add: AddToPlaylistButton(path: m.focusItem.flatMap { $0.isStream ? nil : $0.path }).keyCap()
        case .output: QuickPanelButton(anchor: .bar).keyCap()
        case .sleep: SleepTimerButton().keyCap()
        case .fullScreen: FullScreenButton().layoutProbe("fullScreen").keyCap()
        case .mute: VolumeControl(readout: false, slider: false).keyCap()
        }
    }

    private var knob: some View {
        let ink = Self.ink(m.theme).ink
        return VStack(spacing: 0) {
            VolumeKnob(value: Binding(get: { Double(m.volume) }, set: { m.setVolume(Float($0)) }), enabled: m.hasVolume, limit: Double(m.volumeLimit), size: ReceiverPlan.knob)
                .layoutProbe("volume")
            Text(m.hasVolume ? "Volume \(Int((m.volume * 100).rounded()))" : "Set on the device").font(Typo.sans(12, .medium)).monospacedDigit().foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.8)
                .accessibilityHidden(true)
        }
    }
}

// MARK: materials

private extension View {
    /// The moulded key a button of the panel sits on.
    func keyCap() -> some View {
        let light = Theme.current.isLight, shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return frame(width: ReceiverPlan.key.width, height: ReceiverPlan.key.height)
            .background {
                shape.fill(LinearGradient(colors: light ? [Theme.rgb(0xFDFBF6), Theme.rgb(0xDFD8CB)] : [Theme.rgb(0x443E37), Theme.rgb(0x2B2722)], startPoint: .top, endPoint: .bottom))
                    .overlay(shape.strokeBorder(Color.white.opacity(light ? 0.8 : 0.12), lineWidth: 0.75))
                    .shadow(color: .black.opacity(light ? 0.22 : 0.5), radius: 1.5, y: 1.5)
            }
    }
}

/// The brushed front with its wooden ends. Drawn once per size.
private struct PanelFace: View, Equatable {
    let light: Bool

    var body: some View {
        let wood = ReceiverPlan.wood
        ZStack {
            LinearGradient(stops: light
                ? [.init(color: Theme.rgb(0xF7F3EB), location: 0), .init(color: Theme.rgb(0xE6E0D4), location: 0.12), .init(color: Theme.rgb(0xD9D2C4), location: 1)]
                : [.init(color: Theme.rgb(0x3A3630), location: 0), .init(color: Theme.rgb(0x24211D), location: 0.12), .init(color: Theme.rgb(0x181613), location: 1)], startPoint: .top, endPoint: .bottom)
            Canvas { ctx, size in
                var lines = Path()
                for x in stride(from: CGFloat(0), to: size.width, by: 3) { lines.move(to: CGPoint(x: x, y: 0)); lines.addLine(to: CGPoint(x: x, y: size.height)) }
                ctx.stroke(lines, with: .color(light ? .black.opacity(0.03) : .white.opacity(0.03)), lineWidth: 1)
                for left in [true, false] {
                    let end = CGRect(x: left ? 0 : size.width - wood, y: 0, width: wood, height: size.height)
                    ctx.fill(Path(end), with: .color(Theme.rgb(0x6A3F22)))
                    let grain: [(CGFloat, UInt32, CGFloat)] = [(1.5, 0x57331A, 1.5), (4, 0x7D4E2D, 1), (6.5, 0x5B341B, 2), (9.5, 0x7B4C2B, 1.2), (12, 0x55311A, 1.6)]
                    for (x, colour, width) in grain {
                        var p = Path()
                        p.move(to: CGPoint(x: end.minX + x, y: 0))
                        p.addCurve(to: CGPoint(x: end.minX + x, y: size.height), control1: CGPoint(x: end.minX + x + 1.5, y: size.height * 0.3), control2: CGPoint(x: end.minX + x - 1.5, y: size.height * 0.7))
                        ctx.stroke(p, with: .color(Theme.rgb(colour)), lineWidth: width)
                    }
                    ctx.fill(Path(end), with: .linearGradient(Gradient(colors: [.black.opacity(0.35), .clear, .black.opacity(0.3)]), startPoint: CGPoint(x: end.minX, y: 0), endPoint: CGPoint(x: end.maxX, y: 0)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The lit glass behind the dial and the meters. The lamp is at the top, so the text at the bottom keeps its contrast.
enum PanelGlass {
    static func ink(_ light: Bool) -> Color { Theme.rgb(light ? 0x3A2508 : 0xFFE3B0) }
    static func hot(_ light: Bool) -> Color { Theme.rgb(light ? 0xB32810 : 0xFF7F55) }
    static func colours(_ light: Bool) -> [UInt32] { light ? [0xFFF6D6, 0xFFE9B4, 0xF3D189] : [0x7A4212, 0x4E270B, 0x241105] }
}

private struct GlassFace: View {
    let light: Bool
    var radius: CGFloat = 9
    var body: some View {
        let c = PanelGlass.colours(light).map { Theme.rgb($0) }, shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(EllipticalGradient(stops: [.init(color: c[0], location: 0), .init(color: c[1], location: 0.5), .init(color: c[2], location: 1)], center: .top, startRadiusFraction: 0, endRadiusFraction: 1)
                .shadow(.inner(color: .black.opacity(light ? 0.28 : 0.6), radius: 4, y: 2)))
            .overlay(shape.strokeBorder(light ? Color.black.opacity(0.12) : Color.white.opacity(0.08), lineWidth: 0.75))
    }
}

/// The board the covers of Home stand on.
struct WoodBoard: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(LinearGradient(colors: [Theme.rgb(0x8A5833), Theme.rgb(0x6A3F22), Theme.rgb(0x4C2B15)], startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(Theme.current.isLight ? 0.25 : 0.5), radius: 4, y: 3)
            .accessibilityHidden(true)
    }
}

// MARK: meters

private struct PanelMeters: View {
    @EnvironmentObject var m: PlayerModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var visible = Box(true)

    var body: some View {
        let light = m.theme.isLight, running = m.isActive && m.status.state == .playing && m.visualizerEnabled
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : 1.0 / 30, paused: !visible.v || !running)) { _ in
            let now = running ? m.player.analysis.frame().meters : nil
            VStack(spacing: 6) {
                PanelNeedle(level: Double(now?.vuL ?? -60), label: "L", light: light)
                PanelNeedle(level: Double(now?.vuR ?? -60), label: "R", light: light)
            }
        }
        .frame(height: 104)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { n in
            visible.v = (n.object as? NSWindow)?.occlusionState.contains(.visible) ?? true
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Level meters").layoutProbe("panel.meters")
    }
}

private struct PanelNeedle: View {
    let level: Double
    let label: String
    let light: Bool

    var body: some View {
        Canvas { ctx, size in
            let pivot = CGPoint(x: size.width / 2, y: size.height * 1.25), r = size.height * 1.02, ink = PanelGlass.ink(light)
            func at(_ degrees: Double, _ d: CGFloat) -> CGPoint {
                let a = degrees * .pi / 180
                return CGPoint(x: pivot.x + d * CGFloat(sin(a)), y: pivot.y - d * CGFloat(cos(a)))
            }
            ctx.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 7))
            for vu in VUDial.marks {
                var p = Path(); let a = VUDial.angle(vu)
                p.move(to: at(a, r - 6)); p.addLine(to: at(a, r))
                ctx.stroke(p, with: .color(vu > 0 ? PanelGlass.hot(light) : ink), lineWidth: 1.5)
            }
            var needle = Path(); let a = VUDial.angle(level)
            needle.move(to: at(a, r * 0.2)); needle.addLine(to: at(a, r - 2))
            ctx.stroke(needle, with: .color(light ? Theme.rgb(0x1A1208) : Theme.rgb(0xFFF1D4)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            ctx.draw(Text(label).font(Typo.sans(11, .medium)).foregroundColor(ink), at: CGPoint(x: 10, y: size.height - 10))
        }
        .background(GlassFace(light: light, radius: 7))
    }
}

// MARK: dial

/// The dial: time marks with the needle over them (dragging it seeks), and under them the cover, the names and the times.
private struct TuningDial: View {
    @EnvironmentObject var m: PlayerModel
    let quality: Bool

    var body: some View {
        VStack(spacing: 0) {
            WaveformScrubber(style: .dial, tint: PanelGlass.hot(m.theme.isLight)).stageMatched(.waveform).padding(.horizontal, DialScale.inset)
            HStack(spacing: 12) {
                NowPlayingSummary(showsHeart: false, showsAdd: false, coverSide: 40).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 3) {
                    BarTime(remaining: false)
                    Text("/").font(Typo.sans(12.5)).foregroundStyle(ReceiverBar.ink(m.theme).soft).accessibilityHidden(true)
                    BarTime(remaining: true)
                }
                .fixedSize()
                if quality { QualityPill() }
            }
            .padding(.horizontal, 12)
        }
        .padding(.top, 4).padding(.bottom, 8)
        .frame(height: 104)
        .background(GlassFace(light: m.theme.isLight))
        .layoutProbe("panel.dial")
    }
}

/// Which times are written on the dial. Pure, so the rule is testable.
enum DialScale {
    /// The first and the last time are centred on the ends of the track, so the glass is this much wider on each side.
    static let inset: CGFloat = 28
    static let steps: [Double] = [5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14_400]

    static func step(duration: Double, width: CGFloat, label: CGFloat = 54) -> Double {
        let room = max(1, Double(width / label))
        return steps.first { duration / $0 <= room } ?? max(1, duration)
    }
    static func marks(duration: Double, width: CGFloat) -> [Double] {
        guard duration > 1, width > 0 else { return [] }
        return Array(stride(from: 0, through: duration, by: step(duration: duration, width: width)))
    }
}

/// The printed scale. It only changes with the song and the size.
struct DialTicks: View, Equatable {
    let duration: Double
    let light: Bool

    var body: some View {
        Canvas { ctx, size in
            let ink = PanelGlass.ink(light), inset = DialScale.inset, w = size.width - 2 * inset, y: CGFloat = 22
            guard w > 0 else { return }
            var line = Path(); line.move(to: CGPoint(x: inset, y: y + 14)); line.addLine(to: CGPoint(x: inset + w, y: y + 14))
            ctx.stroke(line, with: .color(ink.opacity(0.45)), lineWidth: 1)
            let step = duration > 1 ? DialScale.step(duration: duration, width: w) : 0
            let parts = 5, spacing = step > 0 ? CGFloat(step / duration) * w / CGFloat(parts) : w / 40
            var minor = Path(), major = Path()
            for i in 0...max(1, Int((w / spacing).rounded(.down))) {
                let x = inset + CGFloat(i) * spacing, big = step > 0 && i % parts == 0
                if big { major.move(to: CGPoint(x: x, y: y)); major.addLine(to: CGPoint(x: x, y: y + 13)) }
                else { minor.move(to: CGPoint(x: x, y: y + 6)); minor.addLine(to: CGPoint(x: x, y: y + 13)) }
            }
            ctx.stroke(minor, with: .color(ink.opacity(step > 0 ? 0.6 : 0.35)), lineWidth: 1)
            ctx.stroke(major, with: .color(ink), lineWidth: 1.5)
            for t in DialScale.marks(duration: duration, width: w) {
                ctx.draw(Text(clock(t)).font(Typo.sans(11, .medium)).foregroundColor(ink), at: CGPoint(x: inset + CGFloat(t / duration) * w, y: 12))
            }
        }
        .accessibilityHidden(true)
    }
}
