import SwiftUI
import AppKit

// The contents of the notch player. It is white on black whatever the theme, because it has to join the black of the notch itself.

struct NotchOutline: Shape {
    func path(in r: CGRect) -> Path {
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: r.minX + p.x, y: r.minY + p.y) }
        var path = Path()
        for step in NotchGeometry.outline(in: r.size) {
            switch step {
            case .move(let p): path.move(to: at(p))
            case .line(let p): path.addLine(to: at(p))
            case .quad(let p, let c): path.addQuadCurve(to: at(p), control: at(c))
            case .close: path.closeSubpath()
            }
        }
        return path
    }
}

struct NotchView: View {
    @ObservedObject var notch: NotchController
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        let g = notch.geometry, state = notch.state
        Group {
            if state == .open { NotchOpen(notch: notch).padding(.top, g.height) }
            else { collapsed(g, announcing: state == .announcing) }
        }
        .frame(width: g.bodyWidth(state))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.black)
        .clipShape(NotchOutline())
        .ignoresSafeArea()          // otherwise the contents are pushed down, out from under the notch
        .foregroundStyle(.white)
        .accessibilityAction(.escape) { notch.close() }
    }

    private func collapsed(_ g: NotchGeometry, announcing: Bool) -> some View {
        let side = announcing ? NotchGeometry.announceSide : NotchGeometry.side
        let d = m.focusDisplay
        let playing = m.isActive && m.status.state == .playing
        return HStack(spacing: 0) {
            HStack(spacing: 8) {
                MiniCover(side: max(14, g.height - 12), radius: 5)
                if announcing { Text(d?.title ?? "").font(Typo.sans(12, .medium)).lineLimit(1) }
            }
            .padding(.leading, 10).frame(width: side, alignment: .leading)
            Color.clear.frame(width: g.middle)
            HStack(spacing: 8) {
                if announcing { Text(d?.artist ?? "").font(Typo.sans(12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1) }
                NotchBars(playing: playing, color: NSColor(m.hero.palette.accent.color)).frame(width: 18, height: 12)
            }
            .padding(.trailing, 12).frame(width: side, alignment: .trailing)
        }
        .frame(height: g.height)
        .contentShape(Rectangle())
        .onTapGesture { notch.click() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Notch player: \(d?.title ?? "") \(d?.artist ?? "")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { notch.click() }
    }
}

private struct NotchOpen: View {
    let notch: NotchController
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        let d = m.focusDisplay, item = m.focusItem
        let playing = m.isActive && m.status.state == .playing
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button { notch.openApp() } label: { MiniCover(side: 64, radius: 8) }.buttonStyle(.plain).help("Open Aureon").accessibilityLabel("Open Aureon")
                VStack(alignment: .leading, spacing: 2) {
                    Text(d?.title ?? "Nothing playing").font(Typo.sans(14, .medium)).lineLimit(1)
                    Text(d?.artist ?? "").font(Typo.sans(12.5)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 0) {
                    key(.previous, "Previous", size: 14) { m.player.send(.previous) }
                    key(playing ? .pause : .play, playing ? "Pause" : "Play", size: 18) { m.togglePlay() }
                    key(.next, "Next", size: 14) { m.player.send(.next) }
                }
                if let item, !item.isStream { HeartButton(path: item.path, size: 15, ink: .white).accessibilityLabel("Like") }
            }
            NotchSeek()
            NotchLyric()
        }
        .padding(.horizontal, 18).padding(.top, 6)
    }

    private func key(_ kind: TransportGlyphShape.Kind, _ label: String, size: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { TransportGlyph(kind: kind, size: size).frame(width: 34, height: 34).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
}

/// The app's own scrubber takes its colours from the theme, which disappear on black in a light theme.
private struct NotchSeek: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var progress: ProgressModel

    var body: some View {
        let enabled = m.isActive && m.status.sourceInfo?.isLive != true && progress.duration > 0
        let dur = progress.duration, pos = m.scrub ?? progress.position
        HStack(spacing: 8) {
            Text(clock(enabled ? pos : 0))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2))
                    Capsule().fill(m.hero.palette.accent.color).frame(width: g.size.width * CGFloat(ScrubMath.fraction(position: pos, duration: dur)))
                }
                .frame(height: 4).frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in if enabled { m.scrub = ScrubMath.time(x: Double(v.location.x), width: Double(g.size.width), duration: dur) } }
                    .onEnded { _ in if let t = m.scrub { m.player.send(.seekTo(t)); m.scrub = nil } })
            }
            Text(clock(enabled ? dur : 0))
        }
        .font(Typo.sans(11)).monospacedDigit().foregroundStyle(.white.opacity(0.65))
        .frame(height: 16)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(Text("\(clock(pos)) of \(clock(dur))"))
        .accessibilityAdjustableAction { dir in
            if enabled { m.player.send(.seekTo(ScrubMath.scrolled(from: progress.position, notches: dir == .increment ? 2 : -2, duration: dur))) }
        }
    }
}

private struct NotchLyric: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var progress: ProgressModel
    @ObservedObject private var service = LyricsService.shared
    @AppStorage("aureon.lyrics.offset") private var offset = 0.0

    var body: some View {
        var line = ""
        if m.isActive, let l = service.lyrics, service.request?.path == m.focusItem?.path,
           let i = LyricsTiming.activeLine(in: l, position: progress.position, offset: offset,
                                           latency: LyricsTiming.latency(frames: m.status.rtLatencyFrames, sampleRate: m.status.info?.sampleRate ?? 0)) {
            line = l.lines[i].text
        }
        return Text(line).font(Typo.sans(12.5)).foregroundStyle(.white.opacity(0.85)).lineLimit(1).frame(maxWidth: .infinity).frame(height: 18)
    }
}

/// Four small level bars. Core Animation moves them, so nothing in the app runs for it.
private struct NotchBars: NSViewRepresentable {
    let playing: Bool
    let color: NSColor

    final class Bars: NSView {
        private let bars = (0..<4).map { _ in CALayer() }
        var playing = false
        var color = NSColor.white

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for (i, b) in bars.enumerated() {
                b.anchorPoint = .zero
                b.frame = CGRect(x: CGFloat(i) * 5, y: 0, width: 3, height: 12)
                b.cornerRadius = 1.5
                layer?.addSublayer(b)
            }
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }

        func apply() {
            let move = playing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            for (i, b) in bars.enumerated() {
                b.backgroundColor = color.cgColor
                b.transform = CATransform3DMakeScale(1, move ? 0.3 : [0.45, 0.8, 0.6, 0.35][i], 1)
                if !move { b.removeAllAnimations() }
                else if b.animation(forKey: "level") == nil {
                    let a = CABasicAnimation(keyPath: "transform.scale.y")
                    a.fromValue = 0.25; a.toValue = 1
                    a.duration = [0.42, 0.55, 0.36, 0.49][i]
                    a.autoreverses = true; a.repeatCount = .infinity
                    b.add(a, forKey: "level")
                }
            }
        }
    }

    func makeNSView(context: Context) -> Bars { Bars(frame: .zero) }
    func updateNSView(_ v: Bars, context: Context) { v.playing = playing; v.color = color; v.apply() }
}
