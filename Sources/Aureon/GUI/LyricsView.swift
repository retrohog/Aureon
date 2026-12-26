import SwiftUI

// Lyrics on the Now Playing page: a sing-along view with the line being sung sharp and glowing, the lines around it softly blurred, and the page
// following the song. Words that carry their own times (enhanced LRC, or lyrics Aureon wrote itself) light up one by one.
//
//   • The playhead is read from `ProgressModel`; only a tiny observer view does, and it tells the stage when the *line* changes, so the stage
//     redraws a few times a minute, not thirty times a second.
//   • Between those updates the active line runs on a `TimelineView` that extends the last known playhead by the wall-clock time, so word
//     highlights move smoothly at the display's refresh rate (120 Hz on ProMotion).
//   • Blur, glow and the scroll are skipped when Reduce Motion is on: lines then change brightness only.
//   • Scrolling with the wheel or trackpad is the system's own; the page waits a few seconds after you scroll, and a pill brings you back.

/// How the playhead becomes a lyric time. Pure, so the rules are testable.
enum LyricsTiming {
    /// A line eases in over a moment, so it starts this much early and is in place when its first word is sung.
    static let lead = 0.25
    /// The listener's manual offset: positive shows the words earlier, negative later. Steps of a tenth of a second within ±2 s.
    static let offsetRange: ClosedRange<Double> = -2...2
    static func stepped(_ current: Double, by delta: Double) -> Double { min(offsetRange.upperBound, max(offsetRange.lowerBound, ((current + delta) * 10).rounded() / 10)) }
    /// What is heard is `latency` seconds behind the playhead (the delay the real-time stages add), so the words wait for it; the offset moves them on top of that.
    static func lyricTime(position: Double, offset: Double, latency: Double) -> Double { position + offset - latency }
    static func activeLine(in l: Lyrics, position: Double, offset: Double, latency: Double) -> Int? {
        l.activeIndex(at: lyricTime(position: position, offset: offset, latency: latency))
    }
    /// The latency of the real-time stages in seconds.
    static func latency(frames: Int, sampleRate: Double) -> Double { sampleRate > 0 ? max(0, Double(frames)) / sampleRate : 0 }
}

/// The playhead, extended between updates so the highlight does not step. Not observable: views read it when they draw.
final class PlayheadClock: @unchecked Sendable {
    private let lock = NSLock()
    private var position = 0.0
    private var stamp = CACurrentMediaTime()
    private var playing = false
    private var shift = 0.0

    func set(position p: Double, playing now: Bool) {
        lock.lock(); position = p; stamp = CACurrentMediaTime(); playing = now; lock.unlock()
    }

    /// The offset and latency correction (seconds), applied to everything read from the clock.
    func set(shift s: Double) { lock.lock(); shift = s; lock.unlock() }

    /// The lyric time now: the last known playhead, carried forward by the wall clock, and corrected.
    func now() -> Double {
        lock.lock(); defer { lock.unlock() }
        return (playing ? position + (CACurrentMediaTime() - stamp) : position) + shift
    }
}

/// The line being sung, published only when it changes. The playhead arrives about ten times a second; the line is worked out at the display's
/// refresh rate from the clock that carries it forward (`sample`), so a line lights up when it starts, not up to a tenth of a second after.
@MainActor
final class LyricsCursor: ObservableObject {
    @Published private(set) var active: Int?
    @Published private(set) var isPlaying = false
    let clock = PlayheadClock()
    var lead = LyricsTiming.lead
    private var lyrics: Lyrics?

    /// A new playhead reading from the player.
    func update(position: Double, playing: Bool, lyrics: Lyrics, offset: Double, latency: Double) {
        self.lyrics = lyrics
        clock.set(shift: offset - latency)
        clock.set(position: position, playing: playing)
        if playing != isPlaying { isPlaying = playing }
        sample()
    }

    /// Works out the line from the clock. Cheap (a binary search), and it only publishes a change.
    func sample() {
        guard let lyrics else { return }
        let a = lyrics.activeIndex(at: clock.now() + lead)
        if a != active { active = a }
    }

    func setShift(offset: Double, latency: Double) { clock.set(shift: offset - latency); sample() }

    func reset() { active = nil; lyrics = nil }
}

// MARK: - How the words are set

/// The size and alignment of the lyric lines: the layouts of Now Playing each set them their own way (Stage centres them large, Classic keeps them to the left).
struct LyricStyle: Equatable {
    var size: CGFloat = 26
    var centered = false
    var gap: CGFloat = 16
    /// Where the line being sung rests, as a fraction of the height (0.4: a little above the middle).
    var rest: CGFloat = 0.4
    /// Lines away from the current one are softly blurred; off, they are only dimmed and scaled (the words stay readable at rest).
    var blurs = true

    static let standard = LyricStyle()
}

private struct LyricStyleKey: EnvironmentKey { static let defaultValue = LyricStyle.standard }
extension EnvironmentValues {
    var lyricStyle: LyricStyle {
        get { self[LyricStyleKey.self] }
        set { self[LyricStyleKey.self] = newValue }
    }
}

// MARK: - The section on the Now Playing page

struct LyricsSection: View {
    @EnvironmentObject var m: PlayerModel
    @ObservedObject private var service = LyricsService.shared
    @AppStorage("aureon.lyrics.offset") private var offset = 0.0
    /// Height of the panel, so the stage can fill it.
    var availableHeight: CGFloat = 800
    var onClose: () -> Void = {}
    /// False: only the words (and a small timing and options control at the corner), as the layouts of Now Playing show them.
    var chrome = true

    var body: some View {
        let item = m.focusItem
        let isPodcast = item.map { PodcastPath.isPodcast($0.path) } ?? false
        let isSong = item != nil && item?.isStream != true && !isPodcast
        VStack(alignment: .leading, spacing: 12) {
            if chrome { header }
            if isSong { content }
            else { Text(item == nil ? "Play a song to see its words." : isPodcast ? "Podcasts have no lyrics." : "Radio streams have no lyrics.").font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary).padding(.top, 8) }
            Spacer(minLength: 0)
        }
        .padding(chrome ? 16 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(Motion.glide, value: service.phase)
    }

    /// How tall the words are: what is left of the panel under its header (with the frame), or all of it (without it: the words stand alone, with no controls
    /// floating over them; the timing lives in Settings and the options in the More menu). It never exceeds the room it was given.
    static func stageHeight(available: CGFloat, chrome: Bool) -> CGFloat {
        chrome ? max(200, available - 150) : max(40, available)
    }
    private var stageHeight: CGFloat { Self.stageHeight(available: availableHeight, chrome: chrome) }

    // MARK: header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Lyrics").kicker().foregroundStyle(Brand.inkSecondary)
                Spacer()
                menu
                Button(action: onClose) { Image(systemName: "xmark") }.buttonStyle(IconButtonStyle()).help("Close the lyrics").accessibilityLabel("Close the lyrics")
            }
            HStack(spacing: 8) {
                if let l = service.lyrics, service.phase == .ready { Text(sourceLine(l)).font(Typo.sans(11)).foregroundStyle(Brand.inkTertiary).lineLimit(1) }
                if service.upgrading { ProgressView().controlSize(.mini); Text("looking for a timed version").font(Typo.sans(11)).foregroundStyle(Brand.inkTertiary) }
            }
            .frame(minHeight: 14)
        }
        .foregroundStyle(Brand.ink)
    }

    private func sourceLine(_ l: Lyrics) -> String {
        var parts = [l.source.isEmpty ? l.origin.rawValue : l.source]
        parts.append(l.wordSynced ? "synced by word" : (l.synced ? "synced" : "not timed"))
        return parts.joined(separator: " · ")
    }

    private var menu: some View {
        Menu {
            LyricsMenuItems()
            Divider()
            Button("Close the Lyrics", systemImage: "xmark") { onClose() }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Lyrics options")
    }

    // MARK: content

    @ViewBuilder private var content: some View {
        let accent = Brand.accent
        switch service.phase {
        case .idle:
            // the lookup starts as soon as the page is up; this is only seen if it could not (no title yet, or it was cleared)
            HStack(spacing: 12) {
                Text("Lyrics appear here when Aureon has looked for them.").font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary)
                Spacer()
                RuleButton(title: "Look for Lyrics", symbol: "magnifyingglass") { LyricsDriver.start(m) }
            }.frame(minHeight: 40)
        case .loading(let msg):
            status(spinner: true, msg)
        case .ready:
            if let l = service.lyrics {
                if l.synced { LyricsStage(lyrics: l, accent: accent, height: stageHeight) }
                else { PlainLyrics(lyrics: l, height: stageHeight) }
                if let note = service.saveNote { Text(note).font(Typo.sans(11.5)).foregroundStyle(Brand.inkSecondary) }
            }
        case .instrumental:
            VStack(spacing: 8) {
                Image(systemName: "pianokeys").font(Typo.sans(26, .ultraLight)).foregroundStyle(Brand.inkSecondary)
                Text("Instrumental").font(Typo.sans(14, .medium)).foregroundStyle(Brand.inkSecondary)
            }.frame(maxWidth: .infinity, minHeight: 90)
        case .missing:
            missing
        case .failed(let msg):
            VStack(alignment: .leading, spacing: 12) {
                Label(msg, systemImage: "exclamationmark.triangle.fill").font(Typo.sans(12.5)).foregroundStyle(Brand.caution).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    RuleButton(title: "Look Again", symbol: "arrow.clockwise") { service.reload() }
                }
            }.padding(.vertical, 8)
        }
    }

    private func status(spinner: Bool, _ text: String) -> some View {
        HStack(spacing: 12) {
            if spinner { ProgressView().controlSize(.small) }
            Text(text + "…").font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary)
            Spacer()
        }.frame(minHeight: 40)
    }

    /// Nothing anywhere.
    private var missing: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No lyrics found for this song").font(Typo.sans(14, .semibold)).foregroundStyle(Brand.inkSecondary)
            Text(searched).font(Typo.sans(12)).foregroundStyle(Brand.inkTertiary).fixedSize(horizontal: false, vertical: true)
            if service.request?.isLocalFile == true {
                Text("To add them yourself, put a .lrc file with the song's name next to it" + (service.onlineLookup ? "." : ", or turn on the online lookup."))
                    .font(Typo.sans(11.5)).foregroundStyle(Brand.inkTertiary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if !service.onlineLookup { RuleButton(title: "Look Online", symbol: "network") { service.onlineLookup = true } }
                else { RuleButton(title: service.onlineUnreachable ? "Try Again" : "Look Again", symbol: "arrow.clockwise") { service.reload() } }
            }
        }
        .padding(.vertical, 8)
    }

    private var searched: String {
        var places = ["the folder", "the file's tags"]
        if service.onlineLookup && service.isOnlineAllowedNow { places.append("LRCLIB online") }
        let list = places.count == 2 ? places.joined(separator: " and ") : places.dropLast().joined(separator: ", ") + " and " + places.last!
        return "Aureon looked in " + list + "." + (service.onlineUnreachable ? " The online service could not be reached; it will be tried again." : "")
    }
}

extension LyricsService {
    /// For the page's wording: whether an online search would run right now.
    var isOnlineAllowedNow: Bool { isOnlineAllowed() }
}

// MARK: - Plain lyrics

private struct PlainLyrics: View {
    let lyrics: Lyrics
    let height: CGFloat
    @EnvironmentObject var progress: ProgressModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var follow = LyricsFollow()
    @State private var following = true
    @State private var resume: Task<Void, Never>?

    /// Without times the words cannot follow the singer; they drift down the page as the song plays, a paragraph at a time.
    private var rows: [(id: Int, text: String)] {
        lyrics.lines.enumerated().filter { !$0.element.text.trimmingCharacters(in: .whitespaces).isEmpty }.map { ($0.offset, $0.element.text) }
    }

    var body: some View {
        let list = rows
        let current = LyricsMotion.plainLine(progress: progress.duration > 0 ? progress.position / progress.duration : 0, count: list.count)
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    Color.clear.frame(height: height * 0.1)
                    ForEach(list, id: \.id) { r in
                        Text(r.text).font(Typo.sans(17, .medium)).foregroundStyle(Brand.inkSecondary).frame(maxWidth: .infinity, alignment: .leading).id(r.id)
                    }
                    Color.clear.frame(height: height * 0.5)
                }
                .padding(.vertical, 8)
            }
            .onUserScrollStart {
                follow.userScrolled(at: Date.timeIntervalSinceReferenceDate); following = false
                resume?.cancel()
                resume = Task { try? await Task.sleep(nanoseconds: UInt64(LyricsMotion.resumeAfter * 1_000_000_000)); if !Task.isCancelled { following = true } }
            }
            .onChangeCompat(of: current) { _, c in
                guard following, list.indices.contains(c) else { return }
                withAnimation(.easeInOut(duration: reduceMotion ? 0.15 : 0.9)) { proxy.scrollTo(list[c].id, anchor: UnitPoint(x: 0.5, y: LyricsMotion.focus)) }
            }
        }
        .frame(height: height)
        .mask(EdgeFade())
    }
}

private struct EdgeFade: View {
    var body: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.07), .init(color: .black, location: 0.93), .init(color: .clear, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - The sing-along stage

struct LyricsStage: View {
    @EnvironmentObject var m: PlayerModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let lyrics: Lyrics
    let accent: Color
    let height: CGFloat
    @StateObject private var cursor = LyricsCursor()
    @AppStorage("aureon.lyrics.offset") private var offset = 0.0
    @Environment(\.lyricStyle) private var style
    @State private var following = true
    @State private var follow = LyricsFollow()
    @State private var resume: Task<Void, Never>?

    var body: some View {
        let active = cursor.active
        ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: style.centered ? .center : .leading, spacing: style.gap) {
                        Color.clear.frame(height: height * (style.rest - 0.04))
                        if let first = lyrics.lines.first, first.time > 3 {
                            IntroDots(until: first.time, isActive: active == nil, cursor: cursor, accent: accent).id(-1)
                        }
                        ForEach(lyrics.lines) { line in
                            LyricRow(line: line, relative: relative(line.id, active), ends: line.id == active ? lyrics.wordEnds(ofLine: line.id) : [],
                                     breakEnd: line.isBreak ? lyrics.end(ofLine: line.id) : 0, cursor: cursor, accent: accent, reduceMotion: reduceMotion, style: style)
                                .equatable()
                                .id(line.id)
                                .onTapGesture { seek(to: line) }
                        }
                        Color.clear.frame(height: height * 0.5)
                    }
                    .padding(.horizontal, 8)
                }
                .onUserScrollStart { userScrolled() }
                .onChangeCompat(of: active) { _, a in if following { scroll(proxy, to: a) } }
                .onChangeCompat(of: following) { _, f in if f { scroll(proxy, to: cursor.active) } }
                .onAppear { scroll(proxy, to: cursor.active, animated: false) }
            }
            .frame(height: height)
            .mask(EdgeFade())

            if !following {
                Button {
                    resume?.cancel(); follow.resume(); following = true
                } label: {
                    Label("Follow the song", systemImage: "arrow.down.to.line").font(Typo.sans(12, .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 8).background(Slab().fill(.ultraThinMaterial)).overlay(Slab().strokeBorder(Brand.ink.opacity(0.2), lineWidth: 0.8))
                }
                .buttonStyle(.plain).foregroundStyle(Brand.ink).padding(.bottom, 8).transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
            // the playhead reaches the stage through these two views only: the player's reading ten times a second, and the display-rate sampling between
            PlayheadObserver(lyrics: lyrics, cursor: cursor, offset: offset).frame(width: 0, height: 0)
            FrameSampler(cursor: cursor).frame(width: 0, height: 0)
        }
        .animation(Motion.touch, value: following)
        .onChangeCompat(of: lyrics) { _, _ in cursor.reset(); following = true }
    }

    /// How far a line is from the one being sung, limited to what changes how it looks.
    private func relative(_ id: Int, _ active: Int?) -> Int {
        guard let active else { return min(id + 1, 6) }                // before the first line: everything is still to come
        return max(-6, min(6, id - active))
    }

    private func scroll(_ proxy: ScrollViewProxy, to line: Int?, animated: Bool = true) {
        let target = line ?? (lyrics.lines.first.map { $0.time > 3 ? -1 : 0 } ?? 0)
        // the active line rests at 40 % of the panel's height
        if animated { withAnimation(LyricsMotion.animation(reduceMotion: reduceMotion)) { proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: style.rest)) } }
        else { proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: style.rest)) }
    }

    /// The wheel or trackpad took over: the words stay where the listener put them, and follow the song again after three quiet seconds.
    private func userScrolled() {
        follow.userScrolled(at: Date.timeIntervalSinceReferenceDate)
        following = false
        resume?.cancel()
        resume = Task {
            try? await Task.sleep(nanoseconds: UInt64(LyricsMotion.resumeAfter * 1_000_000_000))
            if !Task.isCancelled, follow.isFollowing(at: Date.timeIntervalSinceReferenceDate) { following = true }
        }
    }

    private func seek(to line: LyricLine) {
        guard !line.isBreak else { return }
        m.player.send(.seekTo(line.time))
        resume?.cancel(); follow.resume(); following = true
    }
}

/// Feeds the playhead to the cursor. It re-evaluates with every playhead update, which is why it is nothing but this.
struct PlayheadObserver: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var progress: ProgressModel
    let lyrics: Lyrics
    @ObservedObject var cursor: LyricsCursor
    let offset: Double

    /// The delay of the real-time stages, which the listener hears after the playhead has passed.
    private var latency: Double { LyricsTiming.latency(frames: m.status.rtLatencyFrames, sampleRate: m.status.info?.sampleRate ?? 0) }
    private var playing: Bool { m.isActive && m.status.state == .playing }

    var body: some View {
        Color.clear
            .onChangeCompat(of: progress.position) { _, p in cursor.update(position: p, playing: playing, lyrics: lyrics, offset: offset, latency: latency) }
            .onChangeCompat(of: m.status.state) { _, _ in cursor.update(position: progress.position, playing: playing, lyrics: lyrics, offset: offset, latency: latency) }
            .onChangeCompat(of: offset) { _, _ in cursor.setShift(offset: offset, latency: latency) }
            .onAppear { cursor.update(position: progress.position, playing: playing, lyrics: lyrics, offset: offset, latency: latency) }
    }
}

/// Works out the line at the display's refresh rate while the song plays: the clock carries the playhead forward between the player's readings,
/// so the line changes on the frame it should. Nothing is drawn here; the cursor publishes only when the line changes.
struct FrameSampler: View {
    @ObservedObject var cursor: LyricsCursor
    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !cursor.isPlaying)) { tl in
            Color.clear.onChangeCompat(of: tl.date) { _, _ in cursor.sample() }
        }
    }
}

// MARK: - Rows

private struct LyricRow: View, Equatable {
    let line: LyricLine
    /// 0: being sung; negative: already sung; positive: still to come (all limited to ±6).
    let relative: Int
    let ends: [Double]
    let breakEnd: Double
    let cursor: LyricsCursor
    let accent: Color
    let reduceMotion: Bool
    let style: LyricStyle

    static func == (a: LyricRow, b: LyricRow) -> Bool {
        a.line.id == b.line.id && a.relative == b.relative && a.accent == b.accent && a.reduceMotion == b.reduceMotion && a.line.text == b.line.text && a.breakEnd == b.breakEnd && a.style == b.style
    }

    private var isActive: Bool { relative == 0 }
    private var distance: Int { abs(relative) }

    var body: some View {
        Group {
            if line.isBreak {
                BreakDots(start: line.time, end: breakEnd, active: isActive, cursor: cursor, accent: accent)
            } else if isActive, !line.words.isEmpty {
                ActiveWords(line: line, ends: ends, cursor: cursor, reduceMotion: reduceMotion)
            } else {
                Text(line.text)
            }
        }
        .font(Typo.face(style.size * CGFloat(Look.current.textScale), style.size >= 34 ? Typo.sansWeight(.medium) : Typo.titleWeight(.regular, size: style.size)))
        .foregroundStyle(Brand.ink.opacity(opacity))
        .multilineTextAlignment(style.centered ? .center : .leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: style.centered ? .center : .leading)
        .scaleEffect(LyricsMotion.scale(relative: relative, reduceMotion: reduceMotion), anchor: style.centered ? .center : .leading)
        .blur(radius: reduceMotion || !style.blurs ? 0 : LyricsMotion.blur(relative: relative))
        .animation(LyricsMotion.animation(reduceMotion: reduceMotion), value: relative)
        .contentShape(Rectangle())
        .accessibilityLabel(line.isBreak ? "Instrumental" : line.text)
    }

    private var opacity: Double { LyricsMotion.opacity(relative: relative) }
}

/// The active line when its words have times: each word brightens as it is sung.
private struct ActiveWords: View {
    let line: LyricLine
    let ends: [Double]
    @ObservedObject var cursor: LyricsCursor
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !cursor.isPlaying)) { _ in
            let t = cursor.clock.now()
            Text(attributed(at: t))
        }
    }

    private func attributed(at t: Double) -> AttributedString {
        var out = AttributedString()
        for (i, w) in line.words.enumerated() {
            let end = i < ends.count ? ends[i] : w.start + 0.4
            var f = end > w.start ? (t - w.start) / (end - w.start) : (t >= w.start ? 1 : 0)
            f = max(0, min(1, f))
            f = f * f * (3 - 2 * f)                                              // smoothstep: eases in and out
            var piece = AttributedString(w.text)
            piece.foregroundColor = Brand.ink.opacity(reduceMotion ? (t >= w.start ? 1 : 0.4) : 0.4 + 0.6 * f)
            out.append(piece)
        }
        return out
    }
}

/// "• • •" for an instrumental stretch: the dots fill as the stretch passes.
private struct BreakDots: View {
    let start: Double, end: Double
    let active: Bool
    @ObservedObject var cursor: LyricsCursor
    let accent: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !active || !cursor.isPlaying)) { _ in
            let t = cursor.clock.now()
            let f = active && end > start ? max(0, min(1, (t - start) / (end - start))) : 0
            HStack(spacing: 12) {
                ForEach(0..<3, id: \.self) { i in
                    let lit = max(0, min(1, f * 3 - Double(i)))
                    Circle().fill(Brand.ink.opacity(0.3 + 0.7 * lit)).frame(width: 10, height: 10).scaleEffect(0.8 + 0.4 * lit)
                }
            }
            .padding(.vertical, 8)
        }
    }
}

/// Before the first line: the same dots, filling up to its start.
private struct IntroDots: View {
    let until: Double
    let isActive: Bool
    let cursor: LyricsCursor
    let accent: Color

    var body: some View {
        BreakDots(start: 0, end: until, active: isActive, cursor: cursor, accent: accent)
    }
}

/// The things that can be done about the lyrics of the current song, as menu items (in the lyrics panel's menu and in Now Playing's More menu).
struct LyricsMenuItems: View {
    @ObservedObject private var service = LyricsService.shared
    var body: some View {
        Button("Karaoke", systemImage: "music.mic") { AddonNav.shared.open(.karaoke) }
        Button("Look for the Lyrics Again", systemImage: "arrow.clockwise") { service.reload() }
        if service.lyrics != nil, service.request?.isLocalFile == true {
            if let r = service.request, TagEditing.isEditable(r.path) { Button("Save Lyrics in the File's Tags", systemImage: "tag") { service.saveToTags() } }
            Button("Save Lyrics as .lrc Next to the Song", systemImage: "doc.badge.plus") { service.saveAsLRC() }
        }
    }
}

/// Settings → Now Playing → Lyrics: how far the words are moved against the music, −2 s … +2 s in steps of a tenth, for every song.
struct LyricsTimingRow: View {
    @AppStorage("aureon.lyrics.offset") private var offset = 0.0
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Lyrics timing").font(Typo.sans(13, .medium))
                Text("Positive shows the words earlier, negative later. Applies to every song.").font(Typo.caption).foregroundStyle(Brand.inkSecondary)
            }
            Spacer(minLength: 12)
            HStack(spacing: 0) {
                Button { offset = LyricsTiming.stepped(offset, by: -0.1) } label: { Image(systemName: "minus") }.buttonStyle(IconButtonStyle())
                    .help("Show the words later").accessibilityLabel("Words later")
                Text(String(format: "%+.1f s", offset)).font(Typo.mono(12, .regular)).foregroundStyle(offset == 0 ? Brand.inkSecondary : Brand.accentText)
                    .frame(width: 60).accessibilityLabel("Lyrics timing").accessibilityValue(String(format: "%+.1f seconds", offset))
                Button { offset = LyricsTiming.stepped(offset, by: 0.1) } label: { Image(systemName: "plus") }.buttonStyle(IconButtonStyle())
                    .help("Show the words earlier").accessibilityLabel("Words earlier")
            }
            .background(Capsule().fill(Brand.ink.opacity(0.08)))
            Button("Reset") { offset = 0 }.buttonStyle(.plain).font(Typo.sans(12)).foregroundStyle(offset == 0 ? Brand.inkTertiary : Brand.accentText).disabled(offset == 0)
        }
    }
}

/// The "Look up lyrics online" switch for the settings page.
struct LyricsSettingsToggle: View {
    @ObservedObject private var service = LyricsService.shared
    var body: some View {
        Toggle("Look up missing lyrics online", isOn: $service.onlineLookup)
    }
}

/// Opens Now Playing at the lyrics of the current song (switching lyrics back on if they were hidden). Songs only: radio has no lyrics.
struct LyricsButton: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var stage: StageModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var sizes = TransportMetrics.bar
    /// Only one button owns ⌘L: the player bar's.
    var shortcut = true
    /// On Now Playing it also puts the words away.
    var toggles = false
    var body: some View {
        let item = m.focusItem
        let isSong = item.map { !$0.isStream } ?? false
        let showing = toggles && isSong && m.look.showLyrics && stage.npTab == .lyrics
        Button {
            if showing { m.look.showLyrics = false } else { stage.showLyrics(m, reduceMotion: reduceMotion) }
        } label: {
            Image(systemName: "quote.bubble")
        }
        .buttonStyle(PlayerIconStyle(sizes: sizes, on: showing)).disabled(!isSong)
        .keyboardShortcut(shortcut ? KeyboardShortcut("l", modifiers: .command) : nil)
        .help(isSong ? (shortcut ? "Lyrics (⌘L)" : "Lyrics")
              : item == nil ? "Lyrics: play a song first" : "Lyrics: radio streams have none")
        .layoutProbe("lyricsButton")
        .accessibilityLabel("Show lyrics")
    }
}
