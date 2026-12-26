import SwiftUI
import AppKit

/// Waveform overviews for the interface. Work happens one file at a time on a background task, newest request first, so skipping through
/// an album never piles up decodes; results are published on the main thread.
@MainActor
final class WaveformStore: ObservableObject {
    static let shared = WaveformStore()

    @Published private(set) var overviews: [String: WaveformOverview] = [:]
    private var order: [String] = []
    private var queued = Set<String>()
    private var unavailable = Set<String>()
    private let gate = ArtLoadGate(limit: 1)
    private let cache: WaveformCache
    let keep: Int

    init(cache: WaveformCache = .shared, keep: Int = 48) { self.cache = cache; self.keep = keep }

    func overview(_ path: String?) -> WaveformOverview? { path.flatMap { overviews[$0] } }
    func isUnavailable(_ path: String?) -> Bool { path.map { unavailable.contains($0) || !WaveformBuilder.supports(path: $0) } ?? true }

    /// Asks for the overview of `path`. Requests made later run first: ask for the next track before the current one.
    func request(_ path: String?) {
        guard let path, overviews[path] == nil, !queued.contains(path), !unavailable.contains(path) else { return }
        guard WaveformBuilder.supports(path: path) else { unavailable.insert(path); return }
        queued.insert(path)
        let cache = cache
        gate.submit { [weak self] done in
            Task { @MainActor in
                let result = await Task.detached(priority: .utility) { cache.overview(path: path) }.value
                guard let self else { done(); return }
                self.queued.remove(path)
                if let result { self.insert(result, for: path) } else { self.unavailable.insert(path) }
                done()
            }
        }
    }

    private func insert(_ o: WaveformOverview, for path: String) {
        withAnimation(.smooth(duration: 0.45)) { overviews[path] = o }
        order.removeAll { $0 == path }; order.append(path)
        while order.count > keep { overviews[order.removeFirst()] = nil }
    }
}

/// How the scrubber maps between the pointer, the playhead and time. Pure, so it can be tested.
enum ScrubMath {
    static func fraction(position: Double, duration: Double) -> Double {
        guard duration > 0, position.isFinite else { return 0 }
        return min(1, max(0, position / duration))
    }
    static func time(x: Double, width: Double, duration: Double) -> Double {
        guard width > 0, duration > 0 else { return 0 }
        return min(duration, max(0, x / width * duration))
    }
    /// Scrolling over the waveform: each wheel click moves `secondsPerNotch`, at most 30 s per event, never past either end.
    static func scrolled(from t: Double, notches: Double, duration: Double, secondsPerNotch: Double = 5) -> Double {
        guard duration > 0, notches.isFinite else { return t }
        return min(duration, max(0, t + max(-30, min(30, notches * secondsPerNotch))))
    }
    /// Number of bars that fit, for a bar `pitch` points apart.
    static func columns(width: Double, pitch: Double) -> Int { pitch > 0 && width > 0 ? max(1, Int(width / pitch)) : 0 }
    /// The fraction cut to half points (one pixel on a Retina screen), so that playing redraws only when the line moves.
    static func stepped(_ fraction: Double, width: Double) -> Double {
        width > 0 ? (fraction * width * 2).rounded(.down) / (width * 2) : fraction
    }
    /// Whether a move of the playhead, in points, is far enough to be animated: a seek, a new song, or a song so short that it races along.
    static func glides(from: Double, to: Double) -> Bool { abs(to - from) > 1 }
}

/// Where the playhead was last drawn. Not observed: it only decides how the next move is drawn.
final class ScrubTrail {
    var width: CGFloat = 0
    private var x: CGFloat?
    private var glide = false

    /// Asking again about the same place gives the same answer, however often the view is evaluated.
    func glides(to new: CGFloat) -> Bool {
        if new != x { glide = x.map { ScrubMath.glides(from: Double($0), to: Double(new)) } ?? false; x = new }
        return glide
    }
}

// MARK: - Drawing

/// The static part of the waveform: fine upright bars, a dim outer peak and a solid inner RMS body. It depends only on the data, the size and
/// the colours, never on the playhead, so it is drawn once and then only masked as the song plays. The played part is filled with the accent
/// gradient (`gradient`), a single linear sweep across the width.
struct WaveformArt: View, Equatable {
    let overview: WaveformOverview?
    let pitch: CGFloat            // distance between bar centres
    let bar: CGFloat              // bar width
    let peakColor: Color
    let bodyColor: Color
    var gradient: [Color]? = nil

    var body: some View {
        Canvas { ctx, size in
            let mid = size.height / 2
            let n = ScrubMath.columns(width: Double(size.width), pitch: Double(pitch))
            func shading(_ base: Color, _ alpha: Double) -> GraphicsContext.Shading {
                if let gradient { return .linearGradient(Gradient(colors: gradient.map { $0.opacity(alpha) }), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)) }
                return .color(base)
            }
            if let o = overview, !o.isEmpty {
                let cols = o.columns(n)
                var outer = Path(), inner = Path()
                for (i, c) in cols.enumerated() {
                    let x = CGFloat(i) * pitch + (pitch - bar) / 2
                    let ph = max(1, CGFloat(c.peak) * (size.height - 1)), rh = max(1, CGFloat(c.rms) * (size.height - 1))
                    outer.addRect(CGRect(x: x, y: mid - ph / 2, width: bar, height: ph))
                    inner.addRect(CGRect(x: x, y: mid - rh / 2, width: bar, height: rh))
                }
                ctx.fill(outer, with: shading(peakColor, 0.45))
                ctx.fill(inner, with: shading(bodyColor, 1))
            } else {
                // no overview (radio, DSD, cloud, still measuring): a row of fine dots, like an idle level meter
                var dots = Path()
                for i in 0..<n { dots.addRect(CGRect(x: CGFloat(i) * pitch + (pitch - 1) / 2, y: mid - 0.5, width: 1, height: 1)) }
                ctx.fill(dots, with: shading(bodyColor, 1))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The waveform as one fine line: the outline of the loudness above and below a quiet centre, two one-point strokes, nothing filled.
struct WaveformLineArt: View, Equatable {
    let overview: WaveformOverview?
    let color: Color
    var gradient: [Color]? = nil

    var body: some View {
        Canvas { ctx, size in
            let mid = size.height / 2
            let n = max(2, Int(size.width / 2))
            var top = Path(), bottom = Path()
            if let o = overview, !o.isEmpty {
                for (i, c) in o.columns(n).enumerated() {
                    let x = CGFloat(i) / CGFloat(n - 1) * size.width
                    let a = max(0.5, CGFloat(c.rms * 0.5 + c.peak * 0.5) * (size.height / 2 - 1))
                    if i == 0 { top.move(to: CGPoint(x: x, y: mid - a)); bottom.move(to: CGPoint(x: x, y: mid + a)) }
                    else { top.addLine(to: CGPoint(x: x, y: mid - a)); bottom.addLine(to: CGPoint(x: x, y: mid + a)) }
                }
            } else {
                top.move(to: CGPoint(x: 0, y: mid)); top.addLine(to: CGPoint(x: size.width, y: mid))
            }
            let shading: GraphicsContext.Shading = gradient.map { .linearGradient(Gradient(colors: $0), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)) } ?? .color(color)
            let stroke = StrokeStyle(lineWidth: 1, lineJoin: .round)
            ctx.stroke(top, with: shading, style: stroke)
            ctx.stroke(bottom, with: shading, style: stroke)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Scrubber

/// The waveform seek control: the played part lights up in the cover's accent, the playhead moves along in half-point steps, hovering shows the time under
/// the pointer, dragging scrubs, and scrolling over it seeks (a trackpad gesture that starts on
/// it, or the mouse wheel with ⌥). Any other scrolling is passed on to the page, through `ScrollRouter`.
struct WaveformScrubber: View {
    /// `edge` is the bar's, a flat line along its top, `dial` the front panel's and `pill` the capsule's, whatever Seek bar says.
    enum Style { case bar, stage, line, slim, edge, dial, pill }

    @EnvironmentObject var m: PlayerModel
    @ObservedObject private var store = WaveformStore.shared
    var style: Style = .bar
    var tint: Color

    @StateObject private var hoverX = Box<CGFloat?>(nil)
    @StateObject private var dragging = Box(false)
    @StateObject private var commit = Box<DispatchWorkItem?>(nil)
    @StateObject private var pulse = Box(SeekPulse())
    // `ProgressModel` is not observed: it changes ten times a second, far more often than the line moves by a pixel.
    @StateObject private var head = Box<Playhead?>(nil)
    @StateObject private var trail = Box(ScrubTrail())
    @State private var traceID = UUID()
    @Environment(\.probeToken) private var probeToken
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What is drawn: the style the place asks for, unless Settings → Now Playing → Seek bar chose one for every place. A line is the thin track everywhere; a
    /// waveform replaces the thin track with the compact waveform where there is one to replace (the places that already draw a waveform keep theirs).
    private var shown: Style {
        switch (m.look.seekChoice, style) {
        case (_, .edge), (_, .dial), (_, .pill): return style
        case (.line, _): return .slim
        case (.waveform, .slim): return .bar
        default: return style
        }
    }
    private var trackHeight: CGFloat {
        switch shown { case .edge: 14; case .bar, .slim: 16; case .line: 40; case .stage: 46; case .dial: 44; case .pill: 20 }
    }
    /// These draw their own position and nothing over it.
    private var plain: Bool { shown == .slim || shown == .edge || shown == .dial || shown == .pill }
    /// How far above the middle of the track the time under the pointer sits.
    private var tipLift: CGFloat { shown == .line || shown == .stage ? 20 : 16 }
    private var pitch: CGFloat { shown == .bar || shown == .slim ? 3 : 4 }
    private var barWidth: CGFloat { shown == .bar ? 1 : 1.5 }

    private struct Playhead: Equatable { var fraction, duration: Double }

    private func follow(position: Double, duration: Double) {
        let f = ScrubMath.stepped(ScrubMath.fraction(position: position, duration: duration), width: Double(trail.v.width))
        let next = Playhead(fraction: f, duration: duration)
        if next != head.v { head.v = next }
    }

    var body: some View {
        let progress = m.progress
        let item = m.focusItem
        let _: Void = LayoutProbe.note(scrubber: traceID, style: "\(shown)", token: probeToken)
        let path = item.flatMap { $0.isStream ? nil : $0.path }
        let live = m.status.sourceInfo?.isLive == true && m.isActive
        let enabled = m.isActive && !live && progress.duration > 0
        let dur = max(progress.duration, 0.001)
        let f = CGFloat(m.scrub.map { ScrubMath.fraction(position: $0, duration: dur) } ?? head.v?.fraction ?? ScrubMath.fraction(position: progress.position, duration: dur))
        let ov = store.overview(path)
        let wc = WaveformColors.current

        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let _: Void = trail.v.width = w
            let glide = trail.v.glides(to: w * f)
            ZStack(alignment: .leading) {
                if shown == .edge {
                    EdgeTrack(width: w, fraction: f, active: enabled && (hoverX.v != nil || dragging.v), enabled: enabled, live: live)
                } else if shown == .pill {
                    PillTrack(width: w, fraction: f, enabled: enabled, live: live, tint: tint)
                } else if shown == .dial {
                    DialTicks(duration: enabled ? dur : 0, light: Theme.current.isLight).equatable().padding(.horizontal, -DialScale.inset)
                    if enabled {
                        let on = hoverX.v != nil || dragging.v
                        Capsule().fill(tint).frame(width: on ? 4 : 3, height: h - 4).shadow(color: tint.opacity(Theme.current.isLight ? 0 : 0.7), radius: 5)
                            .offset(x: w * f - (on ? 2 : 1.5)).allowsHitTesting(false).layoutProbe("dial.needle")
                    }
                } else if shown == .slim {
                    // the player bar's slider: a 5-point rounded track filled with the progress, and a 13-point thumb while the pointer is near
                    Capsule().fill(Brand.ink.opacity(0.18)).frame(height: 5)
                    Capsule().fill(hoverX.v != nil || dragging.v ? Brand.accent : Brand.ink.opacity(0.9)).frame(width: max(5, w * f), height: 5).opacity(enabled || live ? 1 : 0.35)
                    if enabled { Circle().fill(Brand.ink).frame(width: 13, height: 13).offset(x: min(max(0, w * f - 6.5), w - 13)).opacity(hoverX.v != nil || dragging.v ? 1 : 0).allowsHitTesting(false) }
                } else if shown == .line {
                    WaveformLineArt(overview: ov, color: wc.unplayed.color).equatable()
                    WaveformLineArt(overview: ov, color: wc.played.color, gradient: [wc.played.color, wc.played2.color]).equatable()
                        .mask(alignment: .leading) { Rectangle().frame(width: max(0, w * f)) }
                        .opacity(enabled || live ? 1 : 0.35)
                } else {
                    WaveformArt(overview: ov, pitch: pitch, bar: barWidth, peakColor: wc.unplayed.color.opacity(0.4), bodyColor: wc.unplayed.color)
                        .equatable()
                    WaveformArt(overview: ov, pitch: pitch, bar: barWidth, peakColor: wc.played.color, bodyColor: wc.played.color, gradient: [wc.played.color, wc.played2.color])
                        .equatable()
                        .mask(alignment: .leading) { Rectangle().frame(width: max(0, w * f)) }
                        .opacity(enabled || live ? 1 : 0.35)
                }
                if pulse.v.count > 0, !plain { SeekPulseMark(x: pulse.v.x, height: h + (shown == .line ? 8 : 4)).id(pulse.v.count) }
                if let x = hoverX.v, enabled, !dragging.v, !plain {
                    Rectangle().fill(Brand.ink.opacity(0.4)).frame(width: Metrics.hairline, height: h).offset(x: min(max(0, x), w) - 0.25).allowsHitTesting(false)
                }
                if enabled, !plain {
                    if shown == .line {
                        Circle().fill(Brand.accent).frame(width: 6, height: 6).offset(x: w * f - 3).allowsHitTesting(false)
                    } else {
                        Rectangle().fill(Brand.accent).frame(width: 1, height: h + (shown == .bar ? 4 : 8))
                            .offset(x: w * f - 0.5, y: 0)
                            .allowsHitTesting(false)
                    }
                }
                if let x = hoverX.v, enabled {
                    let t = dragging.v ? (m.scrub ?? progress.position) : ScrubMath.time(x: Double(x), width: Double(w), duration: dur)
                    Text(clock(t)).font(Typo.mono(10, .regular))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: Metrics.tagRadius, style: .continuous).fill(Brand.panel2))
                        .foregroundStyle(Brand.ink).fixedSize()
                        .offset(x: min(max(0, (dragging.v ? w * f : x) - 22), max(0, w - 46)), y: -(h / 2 + tipLift))
                        .allowsHitTesting(false).transition(.opacity)
                }
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .animation(glide && !dragging.v && !reduceMotion ? .linear(duration: 0.12) : nil, value: f)
            .animation(.easeOut(duration: 0.12), value: hoverX.v == nil)
            .onContinuousHover { phase in
                switch phase { case .active(let p): hoverX.v = p.x; case .ended: hoverX.v = nil }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                guard enabled else { return }
                dragging.v = true
                hoverX.v = d.location.x
                m.scrub = ScrubMath.time(x: Double(d.location.x), width: Double(w), duration: dur)
            }.onEnded { d in
                dragging.v = false
                if let t = m.scrub { if enabled { m.player.send(.seekTo(t)); pulse.v.fire(at: min(max(0, d.location.x), w)) }; m.scrub = nil }
            })
            .scrollAdjustable(hovering: hoverX.v != nil && enabled) { notches in
                // seek after the gesture settles, not on every event of a trackpad swipe
                let target = ScrubMath.scrolled(from: m.scrub ?? progress.position, notches: notches, duration: dur)
                let model = m
                model.scrub = target
                commit.v?.cancel()
                let work = DispatchWorkItem { [weak model] in
                    MainActor.assumeIsolated {
                        guard let model, let t = model.scrub else { return }
                        model.player.send(.seekTo(t)); model.scrub = nil
                        pulse.v.fire(at: w * CGFloat(ScrubMath.fraction(position: t, duration: dur)))
                    }
                }
                commit.v = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
                return true
            }
        }
        .frame(height: trackHeight)
        .layoutProbe("scrubber")
        .onDisappear { LayoutProbe.drop(scrubber: traceID) }
        // position is set before duration, so each callback has one new value in hand and reads the other
        .onReceive(progress.positions) { follow(position: $0, duration: m.progress.duration) }
        .onReceive(progress.durations) { follow(position: m.progress.position, duration: $0) }
        .onAppear { prefetch() }
        .onChangeCompat(of: path) { _, _ in prefetch() }
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(Text(live ? "Live" : "\(clock(m.scrub ?? progress.position)) of \(clock(dur))"))
        .accessibilityAdjustableAction { dir in
            guard enabled else { return }
            m.player.send(.seekTo(ScrubMath.scrolled(from: progress.position, notches: dir == .increment ? 2 : -2, duration: dur)))
        }
    }

    /// The current track's waveform, and the next one's so a track change shows its waveform at once. The current track is asked for last,
    /// which makes it run first.
    private func prefetch() {
        let items = m.items
        if let at = items.firstIndex(where: { $0.id == m.focusItem?.id }), at + 1 < items.count, !items[at + 1].isStream { store.request(items[at + 1].path) }
        if let item = m.focusItem, !item.isStream { store.request(item.path) }
    }
}

/// The line along the top of the bar, drawn 1.5 points above the middle of its 14-point hit area: 3 points, 5 under the pointer, with a knob. Live radio shows the track only.
private struct EdgeTrack: View {
    let width: CGFloat
    let fraction: CGFloat
    let active: Bool
    let enabled: Bool
    let live: Bool
    var body: some View {
        let height: CGFloat = active ? 5 : 3
        ZStack(alignment: .leading) {
            Rectangle().fill(Brand.rule).frame(width: width, height: height)
            if !live { Rectangle().fill(Brand.accent).frame(width: max(0, width * fraction), height: height) }
            if enabled {
                Circle().fill(Brand.ink).frame(width: 12, height: 12).offset(x: min(max(0, width * fraction - 6), width - 12)).opacity(active ? 1 : 0)
            }
        }
        .offset(y: -1.5).allowsHitTesting(false)
    }
}
