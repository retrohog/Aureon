import SwiftUI

/// The two lanes and how a move on one becomes a vocals level. Plain numbers, so they can be tested.
enum KaraokeLane: CaseIterable {
    case voice, music

    func gain(_ level: Double) -> Double {
        let g = VocalMix.gains(Float(level))
        return Double(self == .voice ? g.voice : g.music)
    }

    /// The level that gives this lane the gain, with the other lane full.
    func level(gain: Double) -> Double {
        let g = min(1, max(0, gain))
        return self == .voice ? g : 2 - g
    }

    /// Off, or back to the whole song.
    func toggled(_ level: Double) -> Double { gain(level) > 0 ? self.level(gain: 0) : 1 }

    func stepped(_ level: Double, by d: Double) -> Double { self.level(gain: ((gain(level) + d) * 10).rounded() / 10) }
}

private let karaokeCoral = Color(.sRGB, red: 1, green: 0.604, blue: 0.486, opacity: 1)
private let karaokeLit = Color(.sRGB, red: 1, green: 0.918, blue: 0.788, opacity: 1)
private let laneHeight: CGFloat = 48
private let labelWidth: CGFloat = 150

/// The colour a word takes when it was carried, as red, green and blue.
func karaokeCarried(_ who: SingBackup.Carrier) -> (r: Double, g: Double, b: Double)? {
    switch who {
    case .you: return (1, 0.604, 0.486)
    case .artist: return (1, 0.918, 0.788)
    case .nobody: return nil
    }
}

/// The voice and the music as two lanes. With backup on they are the singer and the artist.
struct KaraokeVocals: View {
    @EnvironmentObject var m: PlayerModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var voice = VoiceRemoval.shared
    @ObservedObject private var store = KaraokePlugStore.shared
    @ObservedObject private var backup = KaraokeBackup.shared
    @ObservedObject private var service = LyricsService.shared
    @AppStorage("aureon.lyrics.offset") private var offset = 0.0
    @AppStorage(KaraokeBackup.delayKey) private var delay = SingDelay.moment
    @State private var stuck = false
    /// The lane's gain where a drag began.
    @State private var held: Double?
    @State private var moved = false
    @FocusState private var focused: KaraokeLane?

    var body: some View {
        let waiting = (backup.on || m.vocalLevel != 1) && m.isActive && !m.status.vocalsActive
        VStack(alignment: .leading, spacing: 6) {
            top.padding(.horizontal, 40)
            lanes.frame(height: laneHeight * 2).padding(.horizontal, 40)
            if backup.on { controls.padding(.horizontal, 40) }
            if let message = backup.message { small(message) }
            if backup.on || m.vocalLevel != 1 {
                small(stuck && waiting ? reason : backup.on ? "Bit-perfect playback pauses while backup is on." : "Bit-perfect playback pauses while the level is not at Whole song.")
            }
            if store.plug.declined && store.plug.holdable(voice.model, voice.song) {
                Button("Cleaner voice removal") { store.ask(m) }
                    .buttonStyle(.plain).font(Typo.sans(12, .medium)).underline().padding(.horizontal, 40)
            }
        }
        .background {
            if backup.on {
                PlayheadObserver(lyrics: service.lyrics ?? Lyrics(lines: [], synced: false, origin: .generated, source: ""), cursor: backup.cursor, offset: offset)
                    .frame(width: 0, height: 0)
            }
        }
        .onAppear { store.settle(m) }
        .onChangeCompat(of: voice.model) { _, _ in store.settle(m) }
        .onChangeCompat(of: voice.song) { _, _ in store.settle(m) }
        .task(id: waiting) {
            stuck = false
            guard waiting else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)          // the stage takes a moment to come in
            if !Task.isCancelled { stuck = true }
        }
    }

    private var reason: String {
        if voice.model != .unavailable, case let .unsupported(why) = voice.song { return why }
        if m.isDoP { return "Vocals is not available for DSD." }
        if let line = m.status.pipeline.first(where: { $0.hasPrefix("Vocals ") }) { return line + "." }
        return "The vocals level is not taking effect on this song."
    }

    private var artistName: String {
        let name = m.focusItem?.artist ?? ""
        return name.isEmpty ? "Artist" : name
    }

    private func small(_ text: String) -> some View {
        Text(text).font(Typo.sans(12)).opacity(0.85).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 40)
    }

    private var top: some View {
        HStack(spacing: 12) {
            pill(backup.on ? "Stop backup" : "Sing with backup", main: !backup.on) { if backup.on { backup.stop() } else { backup.start(m) } }
                .help(backup.on ? "Stop listening and bring the whole song back" : "The microphone listens, and the artist sings when you stop. Nothing is recorded.")
            Spacer(minLength: 0)
            state.font(Typo.face(Typo.sized(15), .bold)).lineLimit(1)
        }
    }

    private var state: some View {
        if let wish = store.plug.wish { return Text("\(KaraokeFill.spoken(wish)) when ready").opacity(0.6) }
        guard backup.on else { return Text(KaraokeFill.spoken(Double(m.vocalLevel))).opacity(1) }
        switch backup.carrier {
        case .you: return Text("Your turn").opacity(1)
        case .artist: return Text("\(artistName) is singing").opacity(1)
        case .nobody: return Text("Sing when you are ready").opacity(1)
        }
    }

    // MARK: lanes

    private var lanes: some View {
        let playing = m.isActive && m.status.state == .playing
        return ZStack(alignment: .topLeading) {
            TimelineView(.animation(minimumInterval: nil, paused: !playing || reduceMotion)) { time in
                waves(clock: reduceMotion ? 0 : time.date.timeIntervalSinceReferenceDate)
            }
            .accessibilityHidden(true)
            VStack(spacing: 0) {
                if backup.on {
                    person("You", lit: backup.carrier == .you, color: karaokeCoral)
                    person(artistName, lit: backup.carrier == .artist, color: karaokeLit)
                } else {
                    control(.voice, "Voice", color: karaokeLit)
                    control(.music, "Music", color: .white)
                }
            }
        }
    }

    private func waves(clock: Double) -> some View {
        let level = Double(m.vocalLevel)
        let on = backup.on
        // with Reduce Motion nothing is redrawn per frame, so the lanes follow who has the song
        let top: Double = !on ? KaraokeLane.voice.gain(level) : reduceMotion ? (backup.carrier == .you ? 1 : 0) : backup.you
        let bottom: Double = !on ? KaraokeLane.music.gain(level) : reduceMotion ? (backup.carrier == .artist ? 1 : 0) : backup.artist
        return Canvas { c, size in
            Self.wave(c, width: size.width, y: laneHeight * 0.5, level: top, clock: clock, color: on ? karaokeCoral : karaokeLit, seed: on ? 1 : 2)
            Self.wave(c, width: size.width, y: laneHeight * 1.5, level: bottom, clock: clock, color: on ? karaokeLit : .white, seed: on ? 2 : 5)
        }
    }

    /// A row of upright strokes that moves while its level is up and settles into a thin line at zero.
    private static func wave(_ c: GraphicsContext, width: CGFloat, y: CGFloat, level: Double, clock: Double, color: Color, seed: Double) {
        let step: CGFloat = 10
        let n = Int((width - labelWidth - 3) / step)
        guard n > 0 else { return }
        func rnd(_ i: Int, _ s: Double) -> Double { let x = sin(Double(i) * 127.1 + s * 311.7) * 43758.5453; return x - x.rounded(.down) }
        var strokes = Path()
        for i in 0...n {
            let a = 0.5 + 0.5 * sin(clock * 5.2 + Double(i) * 0.55 + rnd(i, seed) * 5)
            let b = 0.55 + 0.45 * sin(Double(i) / 7 - clock * 1.7 + seed)
            let h = CGFloat(max(0.1, level * Double(laneHeight - 8) * (0.26 + 0.74 * a * b * (0.55 + 0.45 * rnd(i, seed + 3)))))
            let x = labelWidth + CGFloat(i) * step
            strokes.move(to: CGPoint(x: x, y: y - h / 2)); strokes.addLine(to: CGPoint(x: x, y: y + h / 2))
        }
        var flat = Path()
        flat.move(to: CGPoint(x: labelWidth, y: y)); flat.addLine(to: CGPoint(x: labelWidth + CGFloat(n) * step, y: y))
        c.stroke(flat, with: .color(color.opacity(0.5 * max(0, 1 - level))), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        c.stroke(strokes, with: .color(color.opacity(min(1, level))), style: StrokeStyle(lineWidth: 5, lineCap: .round))
    }

    private func name(_ text: String, color: Color) -> some View {
        Text(text).font(Typo.face(Typo.sized(18), .bold)).foregroundStyle(color).lineLimit(1)
            .frame(width: labelWidth - 14, alignment: .leading)
    }

    private func person(_ title: String, lit: Bool, color: Color) -> some View {
        name(title, color: lit ? color : .white).opacity(lit ? 1 : 0.72)
            .frame(maxWidth: .infinity, minHeight: laneHeight, maxHeight: laneHeight, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(lit ? "Singing" : "Quiet")
    }

    private func control(_ lane: KaraokeLane, _ title: String, color: Color) -> some View {
        let level = Double(m.vocalLevel)
        let gain = lane.gain(level)
        let aim = store.plug.wish ?? level                // keys carry on from the place asked for
        func go(_ v: Double) { store.drag(to: KaraokeFill.snapped(v), m) }
        func step(_ d: Double) -> CompatKeyResult { go(lane.stepped(aim, by: d)); return .handled }
        return name(title, color: color).opacity(0.7 + 0.3 * gain)
            .frame(maxWidth: .infinity, minHeight: laneHeight, maxHeight: laneHeight, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    focused = lane
                    let start = held ?? lane.gain(aim)
                    if held == nil { held = start; moved = false }
                    if abs(v.translation.width) + abs(v.translation.height) > 4 { moved = true }
                    if moved { go(lane.level(gain: start - Double(v.translation.height) / 60)) }
                }
                .onEnded { v in
                    if !moved, v.startLocation.x < labelWidth { go(lane.toggled(aim)) }
                    held = nil
                })
            .focusable()
            .focused($focused, equals: lane)
            .onKeyPressCompat(.upArrow, whileFocused: focused == lane, repeats: true) { _ in step(0.1) }
            .onKeyPressCompat(.rightArrow, whileFocused: focused == lane, repeats: true) { _ in step(0.1) }
            .onKeyPressCompat(.downArrow, whileFocused: focused == lane, repeats: true) { _ in step(-0.1) }
            .onKeyPressCompat(.leftArrow, whileFocused: focused == lane, repeats: true) { _ in step(-0.1) }
            .onKeyPressCompat(.return, whileFocused: focused == lane) { _ in go(lane.toggled(aim)); return .handled }
            .help("Drag up or down to set the \(title.lowercased()), or click its name to turn it off or on")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(gain == 0 ? "Off" : gain == 1 ? "Full" : "\(Int((gain * 100).rounded())) per cent")
            .accessibilityAdjustableAction { dir in go(lane.stepped(aim, by: dir == .increment ? 0.1 : -0.1)) }
            .accessibilityAction { go(lane.toggled(aim)) }
    }

    // MARK: backup controls

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { steps; microphone; headphones }
            VStack(alignment: .leading, spacing: 8) {
                steps
                HStack(spacing: 16) { microphone; headphones }
            }
        }
    }

    private var steps: some View {
        HStack(spacing: 6) {
            Text("Singer steps in").font(Typo.sans(13, .medium)).lineLimit(1).fixedSize()
            ForEach(SingDelay.allCases, id: \.self) { d in
                pill(d.title, main: delay == d) { delay = d }
                    .accessibilityAddTraits(delay == d ? .isSelected : [])
            }
        }
    }

    private var microphone: some View {
        Picker("Microphone", selection: Binding(get: { backup.device }, set: { backup.choose($0) })) {
            ForEach(backup.inputs) { Text($0.name).tag($0.id) }
        }
        .labelsHidden().pickerStyle(.menu).frame(maxWidth: 220)
        .environment(\.colorScheme, .dark)
        .accessibilityLabel("Microphone")
    }

    private var headphones: some View {
        Text("Use headphones").font(Typo.sans(13)).opacity(0.85).lineLimit(1).fixedSize()
    }

    private func pill(_ title: String, main: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Typo.face(Typo.sized(13.5), .bold)).foregroundStyle(main ? karaokeInk : .white).lineLimit(1).fixedSize()
                .padding(.horizontal, 16).frame(minHeight: 30)
                .background(Capsule().fill(main ? karaokeCream : .white.opacity(0.16))).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
