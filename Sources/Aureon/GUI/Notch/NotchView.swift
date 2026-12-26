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
            if state == .open { VStack(spacing: 0) { NotchHeader().frame(height: g.height); NotchOpen(notch: notch) } }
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
            // without a notch the pill has room for the title between the two
            Text(g.hasNotch || announcing ? "" : d?.title ?? "").font(Typo.sans(12, .medium)).lineLimit(1).frame(width: g.middle)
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

/// Beside the notch when open: what the file is, and where it is going.
private struct NotchHeader: View {
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        HStack {
            Text(format)
            Spacer(minLength: 8)
            Text(m.selectedDevice?.name ?? "").lineLimit(1).frame(maxWidth: 130, alignment: .trailing)
        }
        .font(Typo.sans(11.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
        .padding(.horizontal, 24)
    }

    private var format: String {
        guard m.isActive, let s = m.status.sourceInfo else { return "" }
        let q = QualityMark.make(source: s, bitrate: m.status.live?.bitrate, bitPerfect: false)
        return q.title.isEmpty || q.dsd ? q.spec : "\(s.codec.uppercased()) \(q.spec)"
    }
}

private struct NotchOpen: View {
    let notch: NotchController
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        HStack(spacing: 20) {
            Button { notch.openApp() } label: { MiniCover(side: 128, radius: 12) }
                .buttonStyle(.plain).help("Open Aureon").accessibilityLabel("Open Aureon")
                .shadow(color: m.hero.palette.accent.color.opacity(0.3), radius: 16)
            VStack(spacing: 0) {
                names
                Spacer(minLength: 0)
                NotchLyric()
                NotchSeek()
                Spacer(minLength: 0)
                NotchKeys()
            }
            .frame(height: 128)
        }
        .padding(.horizontal, 22).padding(.top, 19).padding(.bottom, 17)
    }

    private var names: some View {
        let d = m.focusDisplay, item = m.focusItem
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(d?.title ?? "Nothing playing").font(Typo.sans(18, .semibold)).lineLimit(1)
                Text(d?.artist ?? "").font(Typo.sans(13.5)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let item, !item.isStream { HeartButton(path: item.path, size: 16, ink: .white).accessibilityLabel("Like") }
        }
    }
}

/// The times at the two ends and the transport in the middle.
private struct NotchKeys: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var progress: ProgressModel

    var body: some View {
        let playing = m.isActive && m.status.state == .playing
        let enabled = m.isActive && m.status.sourceInfo?.isLive != true && progress.duration > 0
        let pos = enabled ? m.scrub ?? progress.position : 0
        ZStack {
            HStack {
                Text(clock(pos))
                Spacer(minLength: 0)
                Text("-" + clock(enabled ? max(0, progress.duration - pos) : 0))
            }
            .font(Typo.sans(11.5)).monospacedDigit().foregroundStyle(.white.opacity(0.6))
            .accessibilityHidden(true)          // the seek bar speaks the position
            HStack(spacing: 20) {
                key(.previous, "Previous") { m.player.send(.previous) }
                Button { m.togglePlay() } label: {
                    TransportGlyph(kind: playing ? .pause : .play, size: 14).foregroundStyle(.black)
                        .frame(width: 36, height: 36).background(Circle().fill(.white)).contentShape(Circle())
                }
                .buttonStyle(.plain).help(playing ? "Pause" : "Play").accessibilityLabel(playing ? "Pause" : "Play")
                key(.next, "Next") { m.player.send(.next) }
            }
        }
        .frame(height: 36)
    }

    private func key(_ kind: TransportGlyphShape.Kind, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { TransportGlyph(kind: kind, size: 14).frame(width: 34, height: 34).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

/// The app's own scrubber takes its colours from the theme, which disappear on black in a light theme.
private struct NotchSeek: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var progress: ProgressModel

    var body: some View {
        let enabled = m.isActive && m.status.sourceInfo?.isLive != true && progress.duration > 0
        let dur = progress.duration, pos = m.scrub ?? progress.position
        GeometryReader { g in
            let x = g.size.width * CGFloat(ScrubMath.fraction(position: pos, duration: dur))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2)).frame(height: 5)
                Capsule().fill(m.hero.palette.accent.color).frame(width: x, height: 5)
                Circle().fill(.white).frame(width: 13, height: 13).offset(x: max(0, min(g.size.width - 13, x - 6.5))).opacity(enabled ? 1 : 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in if enabled { m.scrub = ScrubMath.time(x: Double(v.location.x), width: Double(g.size.width), duration: dur) } }
                .onEnded { _ in if let t = m.scrub { m.player.send(.seekTo(t)); m.scrub = nil } })
        }
        .frame(height: 15)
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
        return Text(line).font(Typo.sans(13.5, .medium)).foregroundStyle(m.hero.palette.accent.color).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).frame(height: 18)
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
