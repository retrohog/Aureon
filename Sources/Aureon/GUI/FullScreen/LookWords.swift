import SwiftUI
import QuartzCore

// Lyrics: the line being sung as large as fits; without timed lyrics, the song's name.

/// The line on show and the one that is leaving.
final class WordsState {
    var now = FullScreenWords.Content.nothing, before = FullScreenWords.Content.nothing
    var changed = 0.0
    private var position = -1.0, stamp = 0.0
    private var fits: [String: (size: Double, rows: [String])] = [:]

    /// The playhead between the engine's reports.
    func time(position p: Double, playing: Bool) -> Double {
        let t = CACurrentMediaTime()
        if p != position { position = p; stamp = t }
        return p + (playing ? min(0.5, t - stamp) : 0)
    }

    func show(_ c: FullScreenWords.Content) {
        guard c != now else { return }
        before = now; now = c; changed = CACurrentMediaTime()
    }

    func fit(_ line: String, size: FullScreenWords.Size, height: Double, _ ctx: GraphicsContext) -> (size: Double, rows: [String]) {
        let key = "\(Int(height))\(size.rawValue)\(TypeFace.family)|\(line)"
        if let f = fits[key] { return f }
        let f = FullScreenWords.fit(line, size: size, width: { row in
            Double(ctx.resolve(Text(row).font(Typo.face(100, .heavy)).tracking(-2.2)).measure(in: CGSize(width: 100_000, height: 1000)).width)
        }, boxHeight: height)
        if fits.count > 300 { fits = [:] }
        fits[key] = f
        return f
    }
}

struct LookWords: View {
    let s: FullScreenSample
    let colors: FullScreenColors
    let preview: Bool
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var progress: ProgressModel
    @ObservedObject private var service = LyricsService.shared
    @AppStorage("aureon.lyrics.offset") private var offset = 0.0
    @AppStorage(FullScreenPrefs.lyricsSizeKey) private var sizeID = FullScreenWords.Size.large.rawValue
    @StateObject private var state = Box(WordsState())

    var body: some View {
        let playing = m.isActive && m.status.state == .playing
        let lyrics = service.phase == .ready && service.request?.path == m.focusItem?.path ? service.lyrics : nil
        let latency = LyricsTiming.latency(frames: m.status.rtLatencyFrames, sampleRate: m.status.info?.sampleRate ?? 0)
        let time = LyricsTiming.lyricTime(position: state.v.time(position: progress.position, playing: playing), offset: offset, latency: latency)
        let song = m.focusDisplay
        var content = FullScreenWords.content(lyrics, time: time + LyricsTiming.lead, title: song?.title ?? "", artist: song?.artist ?? "")
        if preview && content == .nothing && song == nil { content = .title("Aureon", artist: "") }
        state.v.show(content)
        // the line is picked a little early, so the change is over when its first word is sung
        let since: Double = s.still || !playing ? 1 : CACurrentMediaTime() - state.v.changed
        let fade = FullScreenWords.fades(since)
        let travel: Double = smooth(since / 0.5)
        return Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(colors.night.mixed(with: colors.deep, 0.75).color))
            var g = ctx
            g.fitDesign(size)
            g.glow(1296, 54, 900, 640, colors.a, 0.22 + 0.2 * s.calm)
            draw(state.v.before, in: g, alpha: fade.old, dy: -24 * (1 - fade.old))
            draw(state.v.now, in: g, alpha: fade.new, dy: s.still ? 0 : 24 * (1 - travel))
            for i in 0..<48 {
                let h = 4 + 62 * s.bands[i]
                g.fill(Path(roundedRect: CGRect(x: 700 + Double(i) * 14, y: 858 - h, width: 7, height: h), cornerRadius: 3.5), with: .color(colors.b.mixed(with: colors.c, Double(i) / 47).color))
            }
        }
        .task(id: LyricsDriver.trigger(for: m, show: true)) { if !preview { await LyricsDriver.ask(m, show: true) } }
    }

    private func smooth(_ x: Double) -> Double {
        let v = min(1, max(0, x))
        return v * v * (3 - 2 * v)
    }

    private func draw(_ content: FullScreenWords.Content, in ctx: GraphicsContext, alpha: Double, dy: Double) {
        guard alpha > 0 else { return }
        let line: String, artist: String
        switch content {
        case .line(let l): line = l; artist = ""
        case .title(let t, let a): line = t; artist = a
        case .nothing: return
        }
        let box = artist.isEmpty ? FullScreenWords.box.height : 480
        let f = state.v.fit(line, size: FullScreenPrefs.lyricsSize(sizeID), height: box, ctx), lead = f.size * 0.98
        let under = artist.isEmpty ? 0.0 : 100
        let top = 90 + (FullScreenWords.box.height - Double(f.rows.count) * lead - under) / 2 + dy
        var g = ctx
        g.opacity = alpha
        let ink = colors.c.mixed(with: RGB(1, 1, 1), 0.55).color
        for (i, row) in f.rows.enumerated() {
            g.draw(Text(row).font(Typo.face(f.size, .heavy)).tracking(-f.size * 0.022).foregroundColor(ink), at: CGPoint(x: 84, y: top + (Double(i) + 0.5) * lead), anchor: .leading)
        }
        if !artist.isEmpty {
            g.draw(Text(artist).font(Typo.face(58, .medium)).foregroundColor(ink.opacity(0.75)), at: CGPoint(x: 86, y: top + Double(f.rows.count) * lead + 60), anchor: .leading)
        }
    }
}
