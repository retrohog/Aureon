import SwiftUI

/// The player at the bottom of every page: the seek line along its top, then on one centre line what is playing on the left, the transport in the exact
/// middle of the window, and lyrics, queue, output, sleep timer and volume on the right. It sits on the window's colour, with no frame.
struct PlayerBar: View {
    @EnvironmentObject var m: PlayerModel
    enum Shape { case simple, capsule, frontPanel }
    static func shape(_ t: Theme, _ o: BarOptions) -> Shape {
        switch o.style {
        case .simple: .simple
        case .hiFi: .frontPanel
        case .standard: t.hasFrontPanel ? .frontPanel : t.hasCapsuleBar ? .capsule : .simple
        }
    }
    private static var current: Shape { shape(Theme.current, WindowLayout.current.bar) }
    static var height: CGFloat { switch current { case .frontPanel: ReceiverPlan.height; case .capsule: CapsuleBar.height; case .simple: Metrics.playerBarHeight } }
    static var bottomInset: CGFloat { current == .capsule ? CapsuleBar.below : 0 }
    /// The space the bar takes at the bottom of the window, for panels that have to stop above it.
    static var reserved: CGFloat { height + bottomInset }

    static let margin: CGFloat = 24
    static let sideGap: CGFloat = 12, keyGap: CGFloat = 8, itemGap: CGFloat = 4, timeGap: CGFloat = 12, timeWidth: CGFloat = 56
    static let coverSide: CGFloat = 48, titleMinimum: CGFloat = 96, tagWidth: CGFloat = 72, knobSize: CGFloat = 52

    /// What the window's width has room for. Buttons never shrink: whole things leave, in the order of these fields.
    struct Plan: Equatable { var tag = true, volume = true, sleep = true, add = true, times = true }

    static func centreWidth(times: Bool) -> CGFloat {
        let z = TransportMetrics.bar
        let keys = 2 * z.hit + 2 * z.skipHit + z.playHit + 4 * keyGap
        return keys + (times ? 2 * (timeWidth + timeGap) : 0)
    }
    /// The room each side has, so the middle stays in the middle.
    static func sideWidth(window w: CGFloat, times: Bool) -> CGFloat { (w - 2 * margin - centreWidth(times: times)) / 2 - sideGap }
    static func leftWidth(_ p: Plan, _ o: BarOptions = BarOptions()) -> CGFloat {
        let z = TransportMetrics.bar
        let keys: CGFloat = (o.like ? 1 : 0) + (p.add && o.add ? 1 : 0)
        return coverSide + 12 + titleMinimum + (keys > 0 ? 12 + keys * z.hit + (keys - 1) * keyGap : 0)
    }
    /// The width of the slider or the knob beside the mute button.
    static func volumeWidth(_ o: BarOptions) -> CGFloat { o.volume == .knob ? knobSize : CGFloat(o.sliderWidth) }
    static func rightWidth(_ p: Plan, _ o: BarOptions = BarOptions()) -> CGFloat {
        let z = TransportMetrics.bar
        let buttons = CGFloat([o.lyrics, o.queue, o.output, p.sleep && o.sleep, o.fullScreen, true].filter { $0 }.count)          // the volume button is always there
        return buttons * z.hit + (buttons - 1) * itemGap + (p.volume && o.volume != .button ? itemGap + volumeWidth(o) : 0) + (p.tag && o.quality ? tagWidth + 12 : 0)
    }
    static func plan(width w: CGFloat, _ o: BarOptions = BarOptions()) -> Plan {
        var p = Plan()
        let order: [WritableKeyPath<Plan, Bool>] = [\.tag, \.volume, \.sleep, \.add, \.times]
        for next in order {
            if max(leftWidth(p, o), rightWidth(p, o)) <= sideWidth(window: w, times: p.times) { break }
            p[keyPath: next] = false
        }
        return p
    }

    var body: some View {
        switch Self.shape(m.theme, m.layout.bar) {
        case .frontPanel: ReceiverBar()
        case .capsule: CapsuleBar()
        case .simple: bar
        }
    }

    private var bar: some View {
        GeometryReader { g in row(width: g.size.width).frame(width: g.size.width, height: g.size.height) }
            .frame(height: Self.height)
            .background(Brand.window)
            .overlay(alignment: .top) { BarSeekLine() }
    }

    private func row(width: CGFloat) -> some View {
        let o = m.layout.bar, p = Self.plan(width: width, o)
        let side = max(0, Self.sideWidth(window: width, times: p.times))
        return ZStack {
            HStack(spacing: 0) {
                NowPlayingSummary(showsHeart: o.like, showsAdd: p.add && o.add).frame(width: side, alignment: .leading)
                Spacer(minLength: 0)
                BarRightColumn(plan: p, options: o).frame(width: side, alignment: .trailing)
            }
            .padding(.horizontal, Self.margin)
            BarCentre(times: p.times)
        }
    }
}

/// The seek line: the hit area is 14 points, 4 of them over the page above.
struct BarSeekLine: View {
    var body: some View {
        WaveformScrubber(style: .edge, tint: Brand.accent).stageMatched(.waveform).offset(y: -4)
    }
}

/// Elapsed time (ON AIR for live radio), the transport, total time.
struct BarCentre: View {
    let times: Bool
    var body: some View {
        HStack(spacing: PlayerBar.timeGap) {
            if times { BarTime(remaining: false).frame(width: PlayerBar.timeWidth, alignment: .trailing) }
            TransportButtons(sizes: TransportMetrics.bar, spacing: PlayerBar.keyGap)
            if times { BarTime(remaining: true).frame(width: PlayerBar.timeWidth, alignment: .leading) }
        }
    }
}

/// The right of the bar. The last glyph or the slider's end sits on the margin.
struct BarRightColumn: View {
    let plan: PlayerBar.Plan
    var options = BarOptions()

    var body: some View {
        let z = TransportMetrics.bar, inline = plan.volume && options.volume != .button
        HStack(spacing: PlayerBar.itemGap) {
            if plan.tag && options.quality { QualityPill().padding(.trailing, 12 - PlayerBar.itemGap) }
            if options.lyrics { LyricsButton() }
            if options.queue { QueueButton() }
            if options.output { QuickPanelButton(anchor: .bar) }
            if plan.sleep && options.sleep { SleepTimerButton() }
            if options.fullScreen { FullScreenButton().layoutProbe("fullScreen") }
            if inline { VolumeControl(width: PlayerBar.volumeWidth(options), readout: false, knob: options.volume == .knob) } else { VolumeButton() }
        }
        .padding(.trailing, inline ? 0 : -(z.hit - z.icon) / 2)
        // the button owns ⌘L, which keeps working when the button is put away
        .background { if !options.lyrics { LyricsButton().opacity(0).allowsHitTesting(false).accessibilityHidden(true) } }
    }
}

/// The cover and the names: the cover opens Now Playing; the title with the artist under it, then the heart and the playlist button.
struct NowPlayingSummary: View {
    var showsHeart = true
    var showsAdd = true
    var coverSide = PlayerBar.coverSide
    /// The cover as the label of a record.
    var record = false
    @Environment(\.barInk) private var bar
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var stage: StageModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let item = m.focusItem
        HStack(spacing: 12) {
            Button { stage.open(m, reduceMotion: reduceMotion) } label: {
                let art = CoverView(image: m.hero.image ?? item?.thumb, palette: m.hero.palette, corner: record ? 0 : 8, symbol: item?.isStream == true ? "dot.radiowaves.left.and.right" : "music.note")
                Group { if record { RecordCover { art } } else { art.stageMatched(.cover) } }
                    .frame(width: coverSide, height: coverSide)
            }
            .buttonStyle(.plain).disabled(item == nil).help("Open Now Playing")
            .accessibilityLabel("Open Now Playing").layoutProbe("cover")
            names
            if let item, !item.isStream, showsHeart || showsAdd {
                HStack(spacing: PlayerBar.keyGap) {
                    if showsHeart { NPHeart(path: item.path, sizes: TransportMetrics.bar) }
                    if showsAdd { AddToPlaylistButton(path: item.path) }
                }
            }
        }
    }

    private var names: some View {
        let d = m.focusDisplay, item = m.focusItem
        let scale = CGFloat(Look.current.textScale)
        return VStack(alignment: .leading, spacing: 2) {
            Text(d?.title ?? "Not playing").font(Typo.face(15.5 * scale, Typo.sansWeight(.semibold))).foregroundStyle(bar?.ink ?? HWPanel.readout)
            Text(d.map { $0.artist.isEmpty ? (item?.album ?? "") : $0.artist } ?? "Add music or tune a station")
                .font(Typo.face(13.5 * scale, Typo.sansWeight(.regular))).foregroundStyle(bar?.soft ?? HWPanel.readoutDim)
        }
        .lineLimit(1).truncationMode(.tail)
    }
}

/// One time readout: the elapsed time, or the length. For live radio: ON AIR.
struct BarTime: View {
    @EnvironmentObject var m: PlayerModel
    /// The text last heard of: the view is redrawn when it changes, not every time the position does.
    @StateObject private var heard = Box("")
    let remaining: Bool
    /// Now Playing puts the text on the outer edge of its box, so the times end where the column does.
    var outer = false
    @Environment(\.barInk) private var bar

    nonisolated static func text(position: Double, duration: Double, remaining: Bool, timeLeft: Bool) -> String {
        let dur = max(duration, 0.001)
        return remaining ? (timeLeft ? "-" + clock(max(0, dur - position)) : clock(dur)) : clock(position)
    }

    private func hear(position: Double, duration: Double) {
        let t = Self.text(position: position, duration: duration, remaining: remaining, timeLeft: m.layout.bar.timeLeft)
        if t != heard.v { heard.v = t }
    }

    var body: some View {
        let strong = bar?.ink ?? HWPanel.readout, dim = bar?.soft ?? HWPanel.readoutDim
        let live = m.status.sourceInfo?.isLive == true && m.isActive
        let shown = Self.text(position: m.scrub ?? m.progress.position, duration: m.progress.duration, remaining: remaining, timeLeft: m.layout.bar.timeLeft)
        Group {
            if live { Text(remaining ? "" : "ON AIR").foregroundStyle(dim) }
            else { Text(shown).foregroundStyle(remaining ? dim : strong) }
        }
        .font(Typo.sans(12.5, .medium)).monospacedDigit().fixedSize().frame(minWidth: 36, alignment: remaining != outer ? .leading : .trailing)
        .accessibilityHidden(true)
        .onReceive(m.progress.positions) { hear(position: $0, duration: m.progress.duration) }
        .onReceive(m.progress.durations) { hear(position: m.progress.position, duration: $0) }
    }
}
