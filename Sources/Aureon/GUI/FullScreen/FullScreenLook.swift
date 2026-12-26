import Foundation

// The full-screen looks: which there are, what is remembered, and the rules that can be tested without a screen.

enum FullScreenLook: String, CaseIterable, Identifiable {
    case lights, wall, ridges, city, words, needles
    var id: String { rawValue }
    var title: String { switch self { case .lights: "Lights"; case .wall: "Cover wall"; case .ridges: "Ridges"; case .city: "City"; case .words: "Big words"; case .needles: "Needles" } }
}

enum FullScreenPrefs {
    static let lookKey = "aureon.fullscreen.look", idleKey = "aureon.fullscreen.idle", nameKey = "aureon.fullscreen.name", rotateKey = "aureon.fullscreen.rotate"
    static let idleChoices = [0, 2, 5, 10]

    static func look(_ stored: Any?) -> FullScreenLook { (stored as? String).flatMap(FullScreenLook.init(rawValue:)) ?? .lights }
    static func idle(_ stored: Any?) -> Int { (stored as? Int).flatMap { idleChoices.contains($0) ? $0 : nil } ?? 0 }
    static func name(_ stored: Any?) -> Bool { stored as? Bool ?? true }
    static func rotate(_ stored: Any?) -> Bool { stored as? Bool ?? false }
}

/// What decides whether a look may start by itself.
struct FullScreenIdle {
    var minutes = 0
    /// Seconds since the last key, click or pointer movement anywhere.
    var idle = 0.0
    /// Seconds since a look was last closed.
    var sinceClosed = Double.infinity
    var playing = false, locked = false, dj = false, needsInput = false
    /// Another app is keeping the display awake: a film or a call.
    var displayHeld = false

    var mayStart: Bool {
        let wait = Double(minutes) * 60
        return minutes > 0 && idle >= wait && sinceClosed >= wait && playing && !locked && !dj && !needsInput && !displayHeld
    }
}

enum FullScreenRules {
    static let barTime = 3.0, pointerSlack = 4.0, restAfter = 300.0

    static func next(after look: FullScreenLook, by step: Int = 1) -> FullScreenLook {
        let all = FullScreenLook.allCases, n = all.count
        return all[((all.firstIndex(of: look)! + step) % n + n) % n]
    }

    static func moved(from a: CGPoint, to b: CGPoint) -> Bool { hypot(Double(a.x - b.x), Double(a.y - b.y)) > pointerSlack }

    static func barShows(now: Double, lastMove: Double, hovering: Bool, focused: Bool) -> Bool { hovering || focused || now - lastMove < barTime }

    static func othersKeepDisplayAwake(_ held: [(pid: Int, type: String, level: Int)], own: Int) -> Bool {
        held.contains { $0.pid != own && $0.level != 0 && ($0.type == "PreventUserIdleDisplaySleep" || $0.type == "NoDisplaySleepAssertion") }
    }

    /// The analyser's bars (dB) as 48 levels from 0 to 1. The higher bands are lifted, since music carries less energy there.
    static func bands(_ bars: [Float]) -> [Double] {
        let per = bars.count / 48
        guard per > 0 else { return Array(repeating: 0, count: 48) }
        return (0..<48).map { i in
            let db = Double(bars[(i * per)..<((i + 1) * per)].max() ?? -120)
            return min(1, max(0, (db + Double(i) / 47 * 18 + 60) / 48))
        }
    }

    /// One step towards `target`; `rise` and `fall` are time constants in seconds.
    static func ease(_ value: Double, toward target: Double, dt: Double, rise: Double, fall: Double) -> Double {
        let tau = target > value ? rise : fall
        return tau <= 0 ? target : value + (target - value) * (1 - exp(-max(0, dt) / tau))
    }

    /// The printed marks of the dial and where each sits along its arc.
    static let marks: [(db: Double, at: Double)] = [(-20, 0), (-10, 0.2), (-7, 0.32), (-5, 0.43), (-3, 0.55), (-2, 0.62), (-1, 0.69), (0, 0.76), (1, 0.84), (2, 0.92), (3, 1)]
    static let needleSpan = 0.63

    static func needlePlace(_ vu: Double) -> Double {
        guard vu > marks[0].db else { return 0 }
        for (a, b) in zip(marks, marks.dropFirst()) where vu <= b.db { return a.at + (b.at - a.at) * (vu - a.db) / (b.db - a.db) }
        return min(1.03, 1 + (vu - 3) * 0.08)
    }

    /// Radians from upright.
    static func needleAngle(_ vu: Double) -> Double { (needlePlace(vu) * 2 - 1) * needleSpan }
}

/// What Big words shows, and how a line is broken.
enum FullScreenWords {
    enum Content: Equatable { case line(String), title(String, artist: String), nothing }

    /// The sung line when the lyrics are timed; the song's name before the first line and when they are not.
    static func content(_ lyrics: Lyrics?, time: Double, title: String, artist: String) -> Content {
        if let l = lyrics, l.synced, let i = l.activeIndex(at: time) { return l.lines[i].isBreak ? .nothing : .line(l.lines[i].text) }
        return title.isEmpty ? .nothing : .title(title, artist: artist)
    }

    static let box = (width: 1270.0, height: 620.0)

    /// The largest size at which the line, broken over up to four rows, fits. `width` measures a row at size 100.
    static func fit(_ line: String, width: (String) -> Double, boxWidth: Double = box.width, boxHeight: Double = box.height) -> (size: Double, rows: [String]) {
        var words = line.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return (0, []) }
        // a very long line is joined in pairs first, so the search stays short
        while words.count > 24 { words = stride(from: 0, to: words.count, by: 2).map { words[$0..<min($0 + 2, words.count)].joined(separator: " ") } }
        var memo: [String: Double] = [:]
        func measure(_ s: String) -> Double {
            if let w = memo[s] { return w }
            let w = max(1, width(s)); memo[s] = w
            return w
        }
        var best = (size: 0.0, rows: [line], spread: Double.infinity)
        func tryRows(_ from: Int, _ rows: [String], _ low: Double, _ high: Double) {
            if from == words.count {
                let size = min(330, boxWidth / high * 100, boxHeight / (Double(rows.count) * 0.98))
                if size > best.size + 0.5 || (size > best.size - 0.5 && high - low < best.spread) { best = (size, rows, high - low) }
                return
            }
            if rows.count == 4 { return }
            for to in (from + 1)...words.count {
                let row = words[from..<to].joined(separator: " "), w = measure(row)
                tryRows(to, rows + [row], min(low, w), max(high, w))
            }
        }
        tryRows(0, [], .infinity, 0)
        return (best.size, best.rows)
    }
}

/// What Cover wall and Ridges hear, kept in one place and stepped once a frame.
final class FullScreenSound {
    private(set) var level = 0.0, low = 0.0, mid = 0.0, high = 0.0
    /// The bass over about a second, and the level over a few: for what is large and must not flicker.
    private(set) var swell = 0.0, mist = 0.0
    /// Each band falling away over a quarter second.
    private(set) var peaks = [Double](repeating: 0, count: 48)
    /// The two latest beats.
    private(set) var beats: [(at: Double, power: Double)] = []
    private var floor = 0.0
    private var last: Double?

    func step(_ bands: [Double], now: Double) {
        guard bands.count == 48 else { return }
        let first = last == nil
        let dt: Double = min(0.1, max(0, now - (last ?? now)))
        last = now
        func mean(_ r: Range<Int>) -> Double { bands[r].reduce(0, +) / Double(r.count) }
        func follow(_ v: inout Double, _ target: Double, _ tau: Double) {
            v = first ? target : FullScreenRules.ease(v, toward: target, dt: dt, rise: tau, fall: tau)
        }
        let loud: Double = min(1, mean(0..<48) * 1.4), bass: Double = mean(0..<12)
        follow(&level, loud, 0.3); follow(&low, bass, 0.3); follow(&mid, mean(16..<32), 0.3); follow(&high, mean(32..<48), 0.3)
        follow(&swell, bass, 0.55); follow(&mist, loud, 2.5)
        let decay: Double = exp(-dt / 0.25)
        for i in 0..<48 { peaks[i] = max(bands[i], peaks[i] * decay) }
        // a beat is the bass jumping above where it has been; never more than two a second
        if !first, bass > 0.2, bass - floor > 0.07, now - (beats.last?.at ?? -10) > 0.5 {
            beats.append((now, level))
            if beats.count > 2 { beats.removeFirst() }
        }
        follow(&floor, bass, 0.4)
    }
}

/// Which cover stands where on the wall.
enum FullScreenWall {
    static let most = 40, fewest = 6

    /// Fewer covers make fewer, larger rows.
    static func rows(_ count: Int) -> Int { max(1, min(4, count / 4)) }

    /// Never the same within three tiles, as long as there are four covers for every row.
    static func cover(col: Int, row: Int, count: Int) -> Int {
        let i = (col + 4 * row) % count
        return i < 0 ? i + count : i
    }

    /// Indices into `albums` for the wall. The last is held back to stand in for the playing album; empty when there are too few for a wall.
    static func tiles(_ albums: [String], playing: String) -> [Int] {
        let count = albums.count - 1
        guard count >= fewest else { return [] }
        return (0..<count).map { albums[$0] == playing ? count : $0 }
    }
}

/// The land of Ridges: how far it has travelled, and what was playing when each ridge set out.
final class FullScreenRidges {
    static let every = 1.8, count = 11, kept = 14

    struct Record { var k: Int; var level: Double; var points: [Double] }

    private(set) var distance = 26.0
    private(set) var records: [Record] = []
    private var last: Double?

    static func rnd(_ i: Int, _ s: Int) -> Double {
        let x: Double = sin(Double(i) * 127.1 + Double(s) * 311.7) * 43758.5453
        return x - Foundation.floor(x)
    }

    private static func noise(_ x: Double, _ s: Int) -> Double {
        let base = Foundation.floor(x), f: Double = x - base, i = Int(base)
        let a = rnd(i, s), b = rnd(i + 1, s)
        return a + (b - a) * f * f * (3 - 2 * f)
    }

    /// 0 is near silence and 1 is full voice.
    static func force(_ level: Double) -> Double { min(1, max(0, (level - 0.22) / 0.78)) }

    /// Heights of ridge `k`: low bands make broad hills, high bands small sharp peaks.
    static func points(_ k: Int, level: Double, low: Double, mid: Double, high: Double) -> [Double] {
        let loud: Double = force(level)
        let l: Double = min(1, low * 1.25), m: Double = min(1, mid * 1.2), h: Double = min(1, high * 1.6)
        let shift: Double = rnd(k, 4)
        return (0...160).map { i -> Double in
            let x: Double = Double(i) / 160
            let hills: Double = pow(noise(x * 4.3 + Double(k) * 2.3, k + 9), 1.5)
            let rough: Double = noise(x * 13, k + 2)
            let at: Double = x * 34 + shift
            let whole = Foundation.floor(at)
            let tooth: Double = max(0, 1 - abs(at - whole - 0.5) * 2)
            let spike: Double = tooth * tooth * pow(rnd(Int(whole), k), 1.5)
            let still: Double = 0.02 + 0.025 * noise(x * 9, k + 5)
            let broad: Double = hills * (0.25 + 1.05 * l)
            return still + loud * (broad + rough * 0.22 * m + spike * 0.42 * h)
        }
    }

    /// `time` is the look's own clock, which stands still while the music is paused.
    func step(_ sound: FullScreenSound, time: Double, still: Bool) {
        let dt: Double = min(0.1, max(0, time - (last ?? time)))
        last = time
        if !still { distance += (0.6 + 0.75 * sound.level) * dt }
        let head = Int(Foundation.floor(distance / Self.every))
        records.removeAll { $0.k <= head - Self.kept }
        for k in (head - Self.kept + 1)...head where !records.contains(where: { $0.k == k }) {
            records.append(Record(k: k, level: sound.level, points: Self.points(k, level: sound.level, low: sound.low, mid: sound.mid, high: sound.high)))
        }
    }
}
