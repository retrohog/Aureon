import SwiftUI
import AppKit

// What the full-screen window shows: the look, the song's name in a corner and the slim bar. Every look draws from the same sample.

/// The colours the playing cover lends to a look: a dark ground, a mid tone and three colours.
struct FullScreenColors: Equatable {
    var night: RGB, deep: RGB, a: RGB, b: RGB, c: RGB

    init(_ p: ArtPalette) {
        let all = ([p.accent] + p.grid).map { OKLab.lch($0) }
        let first = OKLab.lch(p.accent)
        func apart(_ x: OKLab.LCh) -> Double { abs(atan2(sin(x.h - first.h), cos(x.h - first.h))) }
        let second = all.max { apart($0) * $0.C < apart($1) * $1.C } ?? first
        func at(_ x: OKLab.LCh, _ light: Double, _ chroma: Double) -> RGB { OKLab.rgb(OKLab.LCh(L: light, C: min(x.C, chroma), h: x.h)) }
        night = at(first, 0.16, 0.045); deep = at(first, 0.28, 0.1)
        a = at(first, 0.55, 0.19); b = at(second, 0.67, 0.19); c = at(second, 0.84, 0.09)
    }
}

/// One moment of the music, as the looks draw it.
struct FullScreenSample {
    var time = 20.0
    var bands = [Double](repeating: 0, count: 48)
    /// A slow average, for anything large that changes brightness.
    var calm = 0.0
    var vuL = -40.0, vuR = -40.0
    var still = false
}

/// Turns analysis frames into samples. Paused, its clock and levels run down to rest.
final class FullScreenSignal {
    private var sample = FullScreenSample()
    private var last: Double?
    private var speed = 0.0

    func step(_ frame: AnalysisFrame, playing: Bool, still: Bool, madeUp: Bool) -> FullScreenSample {
        let now = CACurrentMediaTime(), first = last == nil
        let dt = min(0.1, max(0, now - (last ?? now)))
        last = now
        speed = first ? (playing ? 1 : 0) : FullScreenRules.ease(speed, toward: playing ? 1 : 0, dt: dt, rise: 0.6, fall: 0.6)
        let live = playing || madeUp
        var target = [Double](repeating: 0, count: 48), l = -40.0, r = -40.0
        if playing {
            target = FullScreenRules.bands(frame.bars)
            l = Double(frame.meters.vuL); r = Double(frame.meters.vuR)
        } else if madeUp {
            let t = now.truncatingRemainder(dividingBy: 600)
            target = (0..<48).map { i -> Double in
                let x = Double(i)
                let wave: Double = 0.16 * sin(t * 1.7 + x * 0.45)
                let slow: Double = 0.1 * sin(t * 0.9 - x * 0.2)
                return 0.3 + wave + slow
            }
            l = -7 + 3 * sin(t * 2.1); r = -7 + 3 * sin(t * 1.8 + 1)
        }
        let bass = target.prefix(12).reduce(0, +) / 12
        sample.calm = first ? bass : FullScreenRules.ease(sample.calm, toward: bass, dt: dt, rise: still ? 1.2 : 0.6, fall: still ? 1.2 : 0.6)
        sample.still = still
        if still {
            // a fixed shape that only grows and shrinks gently
            sample.bands = (0..<48).map { sample.calm * (0.75 + 0.25 * sin(Double($0) * 0.7)) }
            sample.time = 20
        } else {
            for i in 0..<48 { sample.bands[i] = first ? target[i] : FullScreenRules.ease(sample.bands[i], toward: target[i], dt: dt, rise: 0.06, fall: 0.3) }
            sample.time += dt * (madeUp && !playing ? 1 : speed)
        }
        // the meters already move like needles
        let tau = still ? 1.0 : (live ? 0 : 0.3)
        sample.vuL = first ? l : FullScreenRules.ease(sample.vuL, toward: l, dt: dt, rise: tau, fall: tau)
        sample.vuR = first ? r : FullScreenRules.ease(sample.vuR, toward: r, dt: dt, rise: tau, fall: tau)
        return sample
    }
}

extension GraphicsContext {
    /// A soft round light, stretched to `rx` by `ry`.
    func glow(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ color: RGB, _ a: Double) {
        var c = self
        c.translateBy(x: x, y: y)
        c.scaleBy(x: rx, y: ry)
        c.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
               with: .radialGradient(Gradient(stops: [.init(color: color.color.opacity(a), location: 0), .init(color: color.color.opacity(a * 0.42), location: 0.45), .init(color: color.color.opacity(0), location: 1)]),
                                     center: .zero, startRadius: 0, endRadius: 1))
    }

    /// Fits the 1440 × 900 design into `size`, centred.
    mutating func fitDesign(_ size: CGSize) {
        let k = min(size.width / 1440, size.height / 900)
        translateBy(x: (size.width - 1440 * k) / 2, y: (size.height - 900 * k) / 2)
        scaleBy(x: k, y: k)
    }
}

/// One look, running: in the full-screen window, or small as a preview in Settings.
struct FullScreenStage: View {
    let look: FullScreenLook
    var preview = false
    @EnvironmentObject var m: PlayerModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var signal = Box(FullScreenSignal())
    @StateObject private var resting = Box(false)
    @StateObject private var visible = Box(true)

    var body: some View {
        let playing = m.isActive && m.status.state == .playing
        let madeUp = preview && !playing
        TimelineView(.animation(minimumInterval: preview ? 1.0 / 20 : UIRate.analyserInterval, paused: !visible.v || (resting.v && !preview))) { _ in
            art(signal.v.step(m.player.analysis.frame(), playing: playing, still: reduceMotion, madeUp: madeUp), FullScreenColors(m.hero.palette))
        }
        .task(id: playing) {
            resting.v = false
            guard !playing else { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)          // long enough to settle
            if !Task.isCancelled { resting.v = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { n in
            if preview { visible.v = (n.object as? NSWindow)?.occlusionState.contains(.visible) ?? true }
        }
    }

    @ViewBuilder private func art(_ s: FullScreenSample, _ colors: FullScreenColors) -> some View {
        switch look {
        case .lights: LookLights(s: s, colors: colors)
        case .wall: LookWall(s: s, colors: colors)
        case .ridges: LookRidges(s: s, colors: colors)
        case .city: LookCity(s: s, colors: colors)
        case .words: LookWords(s: s, colors: colors, preview: preview)
        case .needles: LookNeedles(s: s)
        }
    }
}

struct FullScreenView: View {
    @ObservedObject var controller: FullScreenController
    @EnvironmentObject var m: PlayerModel
    @AppStorage(FullScreenPrefs.nameKey) private var showName = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: String?

    var body: some View {
        GeometryReader { g in
            let k = min(g.size.width / 1440, g.size.height / 900)
            let barWidth = min(620, g.size.width - 16)
            ZStack(alignment: .bottomLeading) {
                Color.black
                FullScreenStage(look: controller.look)
                    .id(controller.look)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel([controller.look.title, m.focusDisplay?.title ?? "", m.focusDisplay?.artist ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
                if showName, !(controller.barVisible && (g.size.width - barWidth) / 2 < 340 * k) { name(k) }
                bar.frame(width: barWidth)
                    .onHover { controller.barHover($0) }
                    .opacity(controller.barVisible ? 1 : 0)
                    .allowsHitTesting(controller.barVisible)
                    .animation(reduceMotion ? nil : Motion.touch, value: controller.barVisible)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 14)
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .onChangeCompat(of: focus) { _, f in controller.barFocus(f != nil) }
    }

    /// Bottom left; it moves a few points each minute so that nothing burns in.
    private func name(_ k: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { t in
            let n = Int(t.date.timeIntervalSinceReferenceDate / 60) % 4
            if let song = m.focusDisplay {
                HStack(spacing: 16 * k) {
                    if let image = m.hero.image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).frame(width: 60 * k, height: 60 * k)
                            .clipShape(RoundedRectangle(cornerRadius: 8 * k, style: .continuous)).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 4 * k) {
                        Text(song.title).font(Typo.face(24 * k, .heavy)).foregroundStyle(Color.white)
                        Text(song.artist).font(Typo.face(19 * k, .medium)).foregroundStyle(Color(red: 0.84, green: 0.82, blue: 0.87))
                    }
                    .lineLimit(1)
                }
                .padding(10 * k).padding(.trailing, 14 * k)
                .background(RoundedRectangle(cornerRadius: 16 * k, style: .continuous).fill(Color(red: 0.04, green: 0.035, blue: 0.055).opacity(0.82)))
                .frame(maxWidth: 520 * k, alignment: .leading)
                .offset(x: CGFloat([0, 6, 10, 4][n]) * k, y: -CGFloat([0, 4, 8, 6][n]) * k)
                .accessibilityElement(children: .combine)
            }
        }
        .fixedSize()
        .padding(.leading, 36 * k).padding(.bottom, 32 * k)
    }

    private var bar: some View {
        let playing = m.isActive && m.status.state == .playing
        return VStack(spacing: 6) {
            HStack(spacing: 4) {
                key("previous", "Previous song") { m.player.send(.previous) } label: { TransportGlyph(kind: .previous, size: 16) }
                key("play", playing ? "Pause" : "Play") { m.togglePlay() } label: { TransportGlyph(kind: playing ? .pause : .play, size: 16) }
                key("next", "Next song") { m.player.send(.next) } label: { TransportGlyph(kind: .next, size: 16) }
                FullScreenSeek().padding(.horizontal, 10)
                Button { controller.close() } label: {
                    Text("Close").font(Typo.sans(13, .medium)).padding(.horizontal, 14).frame(height: 36)
                        .background(Capsule().fill(Color.white.opacity(0.14))).contentShape(Capsule())
                }
                .buttonStyle(.plain).focused($focus, equals: "close").accessibilityLabel("Close full screen")
            }
            HStack(spacing: 2) {
                ForEach(FullScreenLook.allCases) { l in
                    let on = controller.look == l
                    Button { controller.pick(l) } label: {
                        Text(l.title).font(Typo.sans(13, .medium)).padding(.horizontal, 10).frame(height: 28)
                            .foregroundStyle(on ? Color(red: 0.106, green: 0.106, blue: 0.133) : Color.white)
                            .background(Capsule().fill(on ? Color(red: 0.988, green: 0.953, blue: 0.894) : Color.clear))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain).focused($focus, equals: l.rawValue)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(red: 0.07, green: 0.067, blue: 0.09).opacity(0.94)))
        .accessibilityElement(children: .contain).accessibilityLabel("Player")
    }

    private func key<L: View>(_ id: String, _ title: String, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) { label().frame(width: 36, height: 36).contentShape(Circle()) }
            .buttonStyle(.plain).focused($focus, equals: id).help(title).accessibilityLabel(title)
    }
}

/// The progress line; dragging it seeks.
private struct FullScreenSeek: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var progress: ProgressModel

    var body: some View {
        let dur = progress.duration, pos = m.scrub ?? progress.position
        let enabled = dur > 0 && m.isActive
        GeometryReader { g in
            let at = enabled ? CGFloat(min(1, max(0, pos / dur))) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25)).frame(height: 5)
                Capsule().fill(Color(red: 0.91, green: 0.325, blue: 0.169)).frame(width: g.size.width * at, height: 5)
                Circle().fill(Color.white).frame(width: 12, height: 12).offset(x: max(0, g.size.width * at - 6)).opacity(enabled ? 1 : 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in if enabled { m.scrub = ScrubMath.time(x: Double(v.location.x), width: Double(g.size.width), duration: dur) } }
                .onEnded { _ in if let t = m.scrub { m.player.send(.seekTo(t)); m.scrub = nil } })
        }
        .frame(height: 36)
        .accessibilityElement(children: .ignore).accessibilityLabel("Position in song")
        .accessibilityValue(enabled ? "\(Int(pos / dur * 100)) percent" : "")
        .accessibilityAdjustableAction { dir in
            if enabled { m.player.send(.seekTo(ScrubMath.scrolled(from: progress.position, notches: dir == .increment ? 2 : -2, duration: dur))) }
        }
    }
}
