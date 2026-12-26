import SwiftUI

/// The parts of the page that are plain numbers, so they can be tested.
enum KaraokeFill {
    struct Word: Equatable { var text: String; var start: Double; var end: Double }

    /// The words of a line with their times. Without word times the line's length is shared out by letters, so the fill moves evenly.
    static func words(_ line: LyricLine, end: Double, ends: [Double]) -> [Word] {
        if !line.words.isEmpty { return line.words.enumerated().map { i, w in Word(text: w.text, start: w.start, end: i < ends.count ? ends[i] : w.start + 0.4) } }
        let parts = (line.isBreak ? "• • •" : line.text).split(separator: " ").map { String($0) + " " }
        let total = Double(max(1, parts.reduce(0) { $0 + $1.count }))
        var at = line.time
        return parts.map { p -> Word in
            let next = at + max(0, end - line.time) * Double(p.count) / total
            defer { at = next }
            return Word(text: p, start: at, end: next)
        }
    }

    /// Where the plug sits after a drag or a click: close to a mark is the mark, otherwise steps of a twentieth.
    static func snapped(_ v: Double) -> Double {
        let c = min(2, max(0, v))
        return abs(c - c.rounded()) <= 0.08 ? c.rounded() : (c * 20).rounded() / 20
    }

    /// One press of an arrow key: a tenth, never past either end.
    static func stepped(_ v: Double, by d: Double) -> Double { min(2, max(0, ((v + d) * 10).rounded() / 10)) }

    static func spoken(_ v: Double) -> String {
        if v == 0 { return "Music only" }
        if v == 1 { return "Whole song" }
        if v == 2 { return "Voice only" }
        return v < 1 ? "Voice at \(Int((v * 100).rounded())) per cent" : "Music at \(Int(((2 - v) * 100).rounded())) per cent"
    }

    /// A cover colour darkened until white text reads on it.
    static func dark(_ c: RGB, limit: Double) -> RGB {
        var out = c
        while WCAG.luminance(out) > limit { out = out.mixed(with: RGB(0, 0, 0), 0.1) }
        return out
    }
}

let karaokeCream = Color(.sRGB, red: 0.965, green: 0.949, blue: 0.918, opacity: 1)
let karaokeInk = Color(.sRGB, red: 0.106, green: 0.106, blue: 0.133, opacity: 1)

struct KaraokePage: View {
    @EnvironmentObject var m: PlayerModel
    @ObservedObject private var nav = AddonNav.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header.padding(.horizontal, 40).padding(.top, 28)
            if m.focusItem == nil {
                KaraokeNote(text: "Nothing is playing. Play a song to sing along.")
            } else {
                KaraokeStage()
                KaraokeVocals().padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.white)
        .background(backdrop)
        .onAppear { VoiceRemoval.shared.attach(player: m) }
        .onDisappear { if nav.page != .karaoke { KaraokePlugStore.shared.leave() } }
    }

    private var backdrop: some View {
        let p = m.hero.palette
        let colors = [KaraokeFill.dark(p.grid[0], limit: 0.04).color, KaraokeFill.dark(p.grid[4], limit: 0.09).color, KaraokeFill.dark(p.accent, limit: 0.17).color]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var header: some View {
        let item = m.focusItem
        return HStack(spacing: 16) {
            if let item {
                CoverView(image: m.hero.image ?? item.thumb, palette: m.hero.palette, corner: 12).frame(width: 64, height: 64).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(Typo.face(Typo.sized(22), .bold)).lineLimit(2)
                    Text(item.artist).font(Typo.sans(14.5)).opacity(0.8).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if item != nil {
                Button { nav.fills.toggle() } label: { pill(nav.fills ? "Leave full window" : "Fill the screen", fill: .white.opacity(0.13), ink: .white) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(nav.fills ? KeyboardShortcut.cancelAction : nil)
                    .help(nav.fills ? "Leave full window (Escape)" : "Show karaoke over the whole window")
                    .accessibilityLabel(nav.fills ? "Leave full window" : "Fill the screen")
            }
            Button {
                m.vocalLevel = 1                       // nobody should be left wondering where the singer went
                nav.fills = false; nav.page = nil
            } label: { pill("Done", fill: karaokeCream, ink: karaokeInk) }
                .buttonStyle(.plain).help("Close karaoke and bring the voice back").accessibilityLabel("Done")
        }
    }

    private func pill(_ title: String, fill: Color, ink: Color) -> some View {
        Text(title).font(Typo.face(Typo.sized(14.5), .bold)).foregroundStyle(ink).lineLimit(1).fixedSize()
            .padding(.horizontal, 20).frame(minHeight: 42).background(Capsule().fill(fill)).contentShape(Capsule())
    }
}

private struct KaraokeNote: View {
    let text: String
    var body: some View {
        Text(text).font(Typo.sans(18, .medium)).opacity(0.85).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 40).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// The words, with the voice removal card beside them or one line under them.
private struct KaraokeStage: View {
    @ObservedObject private var voice = VoiceRemoval.shared
    @ObservedObject private var store = KaraokePlugStore.shared

    var body: some View {
        GeometryReader { g in
            let card = store.plug.card(model: voice.model, song: voice.song)
            let form = KaraokeCardForm.of(width: g.size.width, height: g.size.height, scale: CGFloat(Look.current.textScale))
            VStack(spacing: 8) {
                // the words make way sideways, so the card never lies on the line being sung
                KaraokeWords(inset: card != nil && form == .card ? KaraokeCardForm.width : 0)
                    .padding(.horizontal, 40)
                    .overlay(alignment: .bottomTrailing) {
                        if let card, form == .card { KaraokeVoiceCard(card: card, form: form).padding(.trailing, 24) }
                    }
                if let card, form == .line { KaraokeVoiceCard(card: card, form: form).padding(.horizontal, 40) }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

private struct KaraokeWords: View {
    let inset: CGFloat
    @EnvironmentObject var m: PlayerModel
    @ObservedObject private var service = LyricsService.shared

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: LyricsDriver.trigger(for: m, show: true)) { await LyricsDriver.ask(m, show: true) }
    }

    @ViewBuilder private var content: some View {
        let item = m.focusItem
        let path = item?.path ?? ""
        if item?.isStream == true || PodcastPath.isPodcast(path) {
            note("There are no lyrics for this.")
        } else if service.request?.path != path {
            note("Looking for the lyrics…")
        } else {
            switch service.phase {
            case .ready:
                if let l = service.lyrics {
                    if l.synced { KaraokeTimed(lyrics: l, inset: inset).id("\(path)|\(l.source)|\(l.lines.count)") }
                    else { plain(l).id(path) }
                }
            case .idle, .loading: note("Looking for the lyrics…")
            case .instrumental: note("This one is instrumental. The vocals slider still works.")
            case .missing, .failed: note("No lyrics for this song. The vocals slider still works.")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Typo.sans(18, .medium)).opacity(0.85).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, inset)
    }

    private func plain(_ l: Lyrics) -> some View {
        ScrollView {
            Text(l.plainText).font(Typo.face(Typo.sized(24), .bold)).lineSpacing(8).opacity(0.85)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8).padding(.trailing, inset)
        }
    }
}

/// The line being sung, two either side, the page moving up a line at a time.
private struct KaraokeTimed: View {
    @EnvironmentObject var m: PlayerModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let lyrics: Lyrics
    let inset: CGFloat
    @StateObject private var cursor = LyricsCursor()
    @AppStorage("aureon.lyrics.offset") private var offset = 0.0

    var body: some View {
        ZStack {
            GeometryReader { g in stage(g.size) }
            PlayheadObserver(lyrics: lyrics, cursor: cursor, offset: offset).frame(width: 0, height: 0)
            FrameSampler(cursor: cursor).frame(width: 0, height: 0)
        }
    }

    private func stage(_ size: CGSize) -> some View {
        // the drawn sizes belong to a tall, wide panel; a small one shrinks them
        let k = max(0.5, min(1, min(size.width / 900, size.height / 400)))
        let active = cursor.active
        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24 * k) {
                    Color.clear.frame(height: size.height / 2)
                    ForEach(lyrics.lines) { line in row(line, active: active, k: k).padding(.trailing, inset).id(line.id) }
                    Color.clear.frame(height: size.height / 2)
                }
            }
            .scrollDisabled(true)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08), .init(color: .black, location: 0.92), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .onAppear { proxy.scrollTo(active ?? 0, anchor: UnitPoint(x: 0, y: 0.5)) }
            .onChangeCompat(of: active) { _, a in move(proxy, a) }
            .onChangeCompat(of: size) { _, _ in proxy.scrollTo(cursor.active ?? 0, anchor: UnitPoint(x: 0, y: 0.5)) }
        }
    }

    private func move(_ proxy: ScrollViewProxy, _ line: Int?) {
        withAnimation(reduceMotion ? nil : Motion.carpet) { proxy.scrollTo(line ?? 0, anchor: UnitPoint(x: 0, y: 0.5)) }
    }

    private func row(_ line: LyricLine, active: Int?, k: CGFloat) -> some View {
        let rel = active.map { line.id - $0 } ?? line.id + 1
        let far = abs(rel) > 2
        let dim: Double = far ? 0 : (rel == 0 ? 1 : (abs(rel) == 1 ? 0.55 : (rel < 0 ? 0.38 : 0.32)))
        let size: CGFloat = (rel == 0 ? 66 : (abs(rel) == 1 ? 40 : 34)) * k * CGFloat(Look.current.textScale)
        return Button {
            if !line.isBreak { m.player.send(.seekTo(line.time)) }
        } label: {
            Group {
                if rel == 0 { KaraokeActive(words: KaraokeFill.words(line, end: lyrics.end(ofLine: line.id), ends: lyrics.wordEnds(ofLine: line.id)), cursor: cursor) }
                else { Text(line.isBreak ? "• • •" : line.text).tracking(-1) }
            }
            .modifier(KaraokeSize(size: size))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(dim)
        .animation(reduceMotion ? nil : Motion.carpet, value: rel)
        .allowsHitTesting(!far)
        .accessibilityHidden(far)
        .accessibilityLabel(line.isBreak ? "Instrumental" : line.text)
        .help(line.isBreak ? "Instrumental" : "Jump to this line")
    }
}

/// The type size as an animatable value, so a line grows into place instead of jumping.
private struct KaraokeSize: ViewModifier, Animatable {
    var size: CGFloat
    var animatableData: CGFloat {
        get { size }
        set { size = newValue }
    }
    func body(content: Content) -> some View { content.font(Typo.face(size, .bold)) }
}

private struct KaraokeActive: View {
    let words: [KaraokeFill.Word]
    @ObservedObject var cursor: LyricsCursor

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !cursor.isPlaying)) { _ in
            Text(filled(cursor.clock.now())).tracking(-2)
        }
    }

    private func filled(_ t: Double) -> AttributedString {
        var out = AttributedString()
        for w in words {
            let f = w.end > w.start ? max(0, min(1, (t - w.start) / (w.end - w.start))) : (t >= w.start ? 1 : 0)
            var piece = AttributedString(w.text)
            // from faint white to the lit cream
            piece.foregroundColor = Color(.sRGB, red: 1, green: 1 - 0.086 * f, blue: 1 - 0.212 * f, opacity: 0.42 + 0.58 * f)
            out.append(piece)
        }
        return out
    }
}

/// The vocals level as a cable: the plug slides between the music alone, the whole song and the voice alone.
private struct KaraokeVocals: View {
    @EnvironmentObject var m: PlayerModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var voice = VoiceRemoval.shared
    @ObservedObject private var store = KaraokePlugStore.shared
    /// Where the pointer holds the plug during a drag, before snapping.
    @State private var drag: Double?
    @State private var stuck = false
    @FocusState private var focused: Bool

    var body: some View {
        let waiting = m.vocalLevel != 1 && m.isActive && !m.status.vocalsActive
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in slider(g.size.width) }.frame(height: 92)
            if m.vocalLevel != 1 {
                Text(stuck && waiting ? reason : "Bit-perfect playback pauses while the level is not at Whole song.")
                    .font(Typo.sans(12)).opacity(0.85).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 40)
            }
            if store.plug.declined && store.plug.holdable(voice.model, voice.song) {
                Button("Cleaner voice removal") { store.ask(m) }
                    .buttonStyle(.plain).font(Typo.sans(12, .medium)).underline().padding(.horizontal, 40)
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

    private func slider(_ width: CGFloat) -> some View {
        let first = width * 0.36, last = width - 84
        let step = max(1, (last - first) / 2)
        let level = Double(m.vocalLevel)
        let shown = drag ?? level
        let wish = store.plug.wish
        let aim = wish ?? level                // keys carry on from the place asked for
        return ZStack(alignment: .topLeading) {
            KaraokeCable(first: first, last: last, step: step, shown: shown, wish: wish)
                .animation(store.slides && drag == nil && !reduceMotion ? Motion.carpet : nil, value: shown)
            ForEach(0..<3, id: \.self) { i in
                Text(KaraokeFill.spoken(Double(i))).font(Typo.face(Typo.sized(16), level == Double(i) ? .bold : .medium))
                    .opacity(level == Double(i) ? 1 : 0.75).lineLimit(1).fixedSize()
                    .position(x: first + step * CGFloat(i), y: 72)
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                focused = true
                let raw = min(2, max(0, Double((v.location.x - first) / step)))
                drag = raw
                store.drag(to: KaraokeFill.snapped(raw), m)
            }
            .onEnded { _ in drag = nil })
        .focusable()
        .focused($focused)
        .onKeyPressCompat(.leftArrow, whileFocused: focused, repeats: true) { _ in store.drag(to: KaraokeFill.stepped(aim, by: -0.1), m); return .handled }
        .onKeyPressCompat(.rightArrow, whileFocused: focused, repeats: true) { _ in store.drag(to: KaraokeFill.stepped(aim, by: 0.1), m); return .handled }
        .help("Drag towards Music only to take the voice out, or towards Voice only to hear it alone")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vocals")
        .accessibilityValue(KaraokeFill.spoken(level) + (wish.map { ", waiting to move to \(KaraokeFill.spoken($0))" } ?? ""))
        .accessibilityAdjustableAction { dir in store.drag(to: KaraokeFill.stepped(aim, by: dir == .increment ? 0.1 : -0.1), m) }
    }

}

private struct KaraokeCable: View, Animatable {
    let first: CGFloat, last: CGFloat, step: CGFloat
    var shown: Double
    let wish: Double?
    var animatableData: Double {
        get { shown }
        set { shown = newValue }
    }

    var body: some View {
        Canvas { c, _ in draw(c, x: first + step * CGFloat(shown)) }
    }

    private func draw(_ c: GraphicsContext, x: CGFloat) {
        let y: CGFloat = 28
        func line(_ a: CGFloat, _ b: CGFloat, at h: CGFloat) -> Path { Path { $0.move(to: CGPoint(x: a, y: h)); $0.addLine(to: CGPoint(x: b, y: h)) } }
        c.stroke(line(first, last, at: y), with: .color(.white.opacity(0.19)), style: StrokeStyle(lineWidth: 12, lineCap: .round))
        for mark in [first, (first + last) / 2, last] { c.fill(Path(ellipseIn: CGRect(x: mark - 5, y: y - 5, width: 10, height: 10)), with: .color(.white.opacity(0.8))) }
        c.stroke(line(-20, x, at: y), with: .color(karaokeCream), style: StrokeStyle(lineWidth: 15))
        c.stroke(line(-20, x, at: y - 5), with: .color(.black.opacity(0.12)), style: StrokeStyle(lineWidth: 3))
        if let wish {
            let there = CGAffineTransform(translationX: first + step * CGFloat(wish), y: y).scaledBy(x: 0.55, y: 0.55).translatedBy(x: -15, y: 0)
            c.stroke(Path(CableMark.grip).applying(there), with: .color(.white.opacity(0.45)), lineWidth: 1.5)
        }
        // the plug's own units, with the middle of the grip on the value
        let fit = CGAffineTransform(translationX: x, y: y).scaledBy(x: 0.55, y: 0.55).translatedBy(x: -15, y: 0)
        c.fill(Path(CGRect(x: 76, y: -16, width: 24, height: 32)).applying(fit), with: .color(karaokeInk))
        c.fill(Path(CableMark.pin).applying(fit), with: .color(CableMark.gold.color))
        c.fill(Path(CableMark.grip).applying(fit), with: .color(CableMark.orange.color))
        c.fill(Path(roundedRect: CGRect(x: -6, y: -26, width: 42, height: 7), cornerRadius: 3.5).applying(fit), with: .color(.white.opacity(0.35)))
    }
}
