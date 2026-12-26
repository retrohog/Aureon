import Foundation

// The full-screen looks: which there are, what is remembered, and the rules that can be tested without a screen.

enum FullScreenLook: String, CaseIterable, Identifiable {
    case lights, wall, hall, pile, words, letters
    var id: String { rawValue }
    var title: String { switch self { case .lights: "Lights"; case .wall: "Cover wall"; case .hall: "Cover hall"; case .pile: "Cover pile"; case .words: "Lyrics"; case .letters: "Letters" } }
}

enum FullScreenPrefs {
    static let lookKey = "aureon.fullscreen.look", idleKey = "aureon.fullscreen.idle", nameKey = "aureon.fullscreen.name"
    static let lyricsSizeKey = "aureon.fullscreen.lyrics.size"
    static let idleChoices = [0, 2, 5, 10]

    static func look(_ stored: Any?) -> FullScreenLook { (stored as? String).flatMap(FullScreenLook.init(rawValue:)) ?? .lights }
    static func idle(_ stored: Any?) -> Int { (stored as? Int).flatMap { idleChoices.contains($0) ? $0 : nil } ?? 0 }
    static func name(_ stored: Any?) -> Bool { stored as? Bool ?? true }
    static func lyricsSize(_ stored: Any?) -> FullScreenWords.Size { (stored as? String).flatMap(FullScreenWords.Size.init(rawValue:)) ?? .large }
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
}

/// What Lyrics shows, and how a line is broken.
enum FullScreenWords {
    enum Content: Equatable { case line(String), title(String, artist: String), nothing }

    /// The sung line when the lyrics are timed; the song's name before the first line and when they are not.
    static func content(_ lyrics: Lyrics?, time: Double, title: String, artist: String) -> Content {
        if let l = lyrics, l.synced, let i = l.activeIndex(at: time) { return l.lines[i].isBreak ? .nothing : .line(l.lines[i].text) }
        return title.isEmpty ? .nothing : .title(title, artist: artist)
    }

    static let box = (width: 1270.0, height: 620.0)

    enum Size: String, CaseIterable, Identifiable {
        case small, medium, large
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var share: Double { switch self { case .small: 0.45; case .medium: 0.7; case .large: 1 } }
    }

    /// How strong the leaving and the arriving line are, `since` seconds after the change. The new one is nearly full when it is sung.
    static func fades(_ since: Double) -> (old: Double, new: Double) {
        let out: Double = min(1, max(0, since / 0.2))
        let left: Double = 1 - min(1, max(0, (since - 0.08) / 0.25))
        return (1 - out, 1 - left * left)
    }

    /// Large is the largest that fits. The smaller sizes are fitted again under their share of that, so their rows fill out.
    static func fit(_ line: String, size: Size, width: (String) -> Double, boxHeight: Double = box.height) -> (size: Double, rows: [String]) {
        let large = fit(line, width: width, boxHeight: boxHeight)
        return size == .large ? large : fit(line, width: width, boxHeight: boxHeight, largest: large.size * size.share)
    }

    /// The largest size at which the line, broken over up to four rows, fits. `width` measures a row at size 100.
    static func fit(_ line: String, width: (String) -> Double, boxWidth: Double = box.width, boxHeight: Double = box.height, largest: Double? = nil) -> (size: Double, rows: [String]) {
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
                let size = min(largest ?? 330, boxWidth / high * 100, boxHeight / (Double(rows.count) * 0.98))
                // under a smaller limit many breaks reach it, and the fewest rows read best
                let fewer = largest != nil && rows.count != best.rows.count
                let better = fewer ? rows.count < best.rows.count : high - low < best.spread
                if size > best.size + 0.5 || (size > best.size - 0.5 && better) { best = (size, rows, high - low) }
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

/// What Cover wall and Letters hear, kept in one place and stepped once a frame.
final class FullScreenSound {
    private(set) var level = 0.0, low = 0.0, mid = 0.0, high = 0.0
    /// The bass over about a second, and the level over a few: for what is large and must not flicker.
    private(set) var swell = 0.0, mist = 0.0
    /// Each band falling away over a quarter second.
    private(set) var peaks = [Double](repeating: 0, count: 48)
    /// The three latest beats.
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
            if beats.count > 3 { beats.removeFirst() }
        }
        follow(&floor, bass, 0.4)
    }
}

/// Which cover stands where on the wall.
enum FullScreenWall {
    /// `most` covers are read; a wall needs `fewest` besides the playing one, and is first shown with `early`.
    static let most = 40, fewest = 2, early = 8

    /// Fewer covers make fewer, larger rows.
    static func rows(_ count: Int) -> Int { max(2, min(4, count / 4)) }

    /// Each row is shifted by its share of the covers, so a repeat stands as far off as it can.
    static func cover(col: Int, row: Int, count: Int) -> Int {
        let i = (col + max(1, count / rows(count)) * row) % count
        return i < 0 ? i + count : i
    }

    /// How far a tile `far` from the centre comes forward (0 to 1): a low rest, and a ring rolling out from each beat of the given ages.
    static func wave(far: Double, beats: [(age: Double, power: Double)], force: Double) -> Double {
        var v: Double = 0.05 + 0.24 * force
        for beat in beats {
            let off: Double = (far - 190 - beat.age * 560) / 125
            let fade: Double = max(0, 1 - beat.age / 1.8), rise: Double = min(1, beat.age * 14 + 0.3)
            v += beat.power * exp(-off * off) * fade * rise
        }
        return min(1, max(0, v))
    }

    /// How hard the music drives the wall, from the heard level.
    static func force(_ level: Double) -> Double { min(1, max(0, (level - 0.25) / 0.5)) }

    /// Indices into `albums` for the wall, never the playing album's; empty when fewer than `fewest` others are left.
    static func tiles(_ albums: [String], playing: String) -> [Int] {
        let others = albums.indices.filter { albums[$0] != playing }
        guard others.count >= fewest else { return [] }
        // with covers to spare, the last stands in for the playing album, so no other tile moves at a change of song
        guard albums.count > early else { return others }
        let count = albums.count - 1
        return (0..<count).map { albums[$0] == playing ? count : $0 }
    }
}

/// The soft light around the playing cover, in the colours of the cover's own edges. Worked out once for each song.
enum FullScreenHalo {
    /// The cover is read as `side` squared pixels; the light reaches `reach` of them beyond it on every side.
    static let side = 24, reach = 7
    static var whole: Int { side + 2 * reach }

    /// `cover` is `side` x `side` RGBA; the result is `whole` x `whole` premultiplied RGBA.
    static func pixels(_ cover: [UInt8]) -> [UInt8] {
        guard cover.count == side * side * 4 else { return [] }
        let last = side - 1
        // the two outermost pixels, walked once round the edge
        var ring: [(x: Int, y: Int, dx: Int, dy: Int)] = []
        for i in 0..<last { ring.append((i, 0, 0, 1)) }
        for i in 0..<last { ring.append((last, i, -1, 0)) }
        for i in 0..<last { ring.append((last - i, last, 0, -1)) }
        for i in 0..<last { ring.append((0, last - i, 1, 0)) }
        let n = ring.count
        let edge: [[Double]] = ring.map { p -> [Double] in
            let a: Int = (p.y * side + p.x) * 4, b: Int = ((p.y + p.dy) * side + p.x + p.dx) * 4
            return (0..<3).map { c -> Double in (Double(cover[a + c]) + Double(cover[b + c])) / 510 }
        }
        // smoothed along the edge, and very dark parts lifted with their hue kept
        let soft: [[Double]] = (0..<n).map { i -> [Double] in
            var sum: [Double] = [0, 0, 0]
            for o in -3...3 {
                let e = edge[(i + o + n) % n]
                for c in 0..<3 { sum[c] += e[c] / 7 }
            }
            let top: Double = max(sum[0], sum[1], sum[2])
            if top >= 0.26 { return sum }
            if top < 0.03 { return [0.2, 0.2, 0.22] }
            return sum.map { $0 * 0.26 / top }
        }
        var index = [Int](repeating: 0, count: side * side)
        for (i, p) in ring.enumerated() { index[p.y * side + p.x] = i }
        var out = [UInt8](repeating: 0, count: whole * whole * 4)
        for y in 0..<whole {
            for x in 0..<whole {
                let u: Int = x - reach, v: Int = y - reach
                var cu: Int = min(last, max(0, u)), cv: Int = min(last, max(0, v))
                let far: Double = hypot(Double(u - cu), Double(v - cv))
                let fade: Double = max(0, 1 - far / Double(reach))
                let alpha: Double = fade * fade
                // inside the square (hidden by the cover) the nearest edge is taken
                let toEdge = [cu, last - cu, cv, last - cv]
                let least = toEdge.min() ?? 0
                if least > 0 {
                    if toEdge[0] == least { cu = 0 } else if toEdge[1] == least { cu = last } else if toEdge[2] == least { cv = 0 } else { cv = last }
                }
                let colour = soft[index[cv * side + cu]]
                let o: Int = (y * whole + x) * 4
                for c in 0..<3 { out[o + c] = UInt8((min(1, colour[c]) * alpha * 255).rounded()) }
                out[o + 3] = UInt8((alpha * 255).rounded())
            }
        }
        return out
    }
}

/// How Letters breaks a title into rows and pieces.
enum FullScreenLetters {
    static let longest = 90

    /// Capitals in up to four rows of about equal length; a long title without spaces is cut by letters.
    static func rows(_ title: String) -> [String] {
        var text = title.uppercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if text.count > longest { text = String(text.prefix(longest - 1)) + "\u{2026}" }
        guard !text.isEmpty else { return [] }
        let words = text.split(separator: " ").map(String.init)
        let count: Int = text.count
        if words.count == 1 {
            let n: Int = min(4, (count + 15) / 16), each: Int = (count + n - 1) / n
            let letters = Array(text)
            return stride(from: 0, to: count, by: each).map { String(letters[$0..<min($0 + each, count)]) }
        }
        let want: Int = min(words.count, count > 48 ? 4 : count > 24 ? 3 : 2)
        var rows: [String] = [], from = 0
        for row in 1..<want {
            let target: Int = count * row / want
            var cut = from + 1, best = Int.max
            for to in (from + 1)...(words.count - (want - row)) {
                let off: Int = abs(words[0..<to].joined(separator: " ").count - target)
                if off < best { best = off; cut = to }
            }
            rows.append(words[from..<cut].joined(separator: " "))
            from = cut
        }
        rows.append(words[from...].joined(separator: " "))
        return rows
    }

    /// The pieces of a row that stretch on their own, left to right: letters, or whole words where letters join.
    static func units(_ row: String) -> [String] {
        func has(_ range: ClosedRange<UInt32>) -> Bool { row.unicodeScalars.contains { range.contains($0.value) } }
        let leftward = has(0x0590...0x08FF) || has(0xFB1D...0xFEFC)
        guard leftward || has(0x0900...0x1DFF) else { return row.map { String($0) } }
        var words = row.split(separator: " ").map(String.init)
        if leftward { words.reverse() }
        return words.enumerated().flatMap { $0.offset == 0 ? [$0.element] : [" ", $0.element] }
    }
}

/// The geometry of Cover hall: depth 1 is the screen's edge, and larger is farther away.
enum FullScreenHall {
    /// Places along each wall, the distance between them and the depth of one cover.
    static let deep = 12, step = 0.46, depth = 0.4

    /// How strongly the light of a beat falls on depth `z`.
    static func lit(_ z: Double, beats: [(age: Double, power: Double)]) -> Double {
        var most = 0.0
        for beat in beats {
            let off: Double = (z - 1 - beat.age * 2.3) / 0.34
            most = max(most, exp(-off * off) * beat.power)
        }
        return most
    }

    /// The nine entries of the projection that lays a flat square of `side` on a wall, row by row for a row vector.
    /// `half` is the wall's distance from the centre at depth 1, and `unit` half the height there.
    static func shape(z: Double, left: Bool, row: Int, half: Double, unit: Double, cx: Double, cy: Double, side: Double) -> [Double] {
        // the depth at the picture's left edge and how it changes across it
        let a: Double = max(0.05, left ? z : z + depth), b: Double = left ? depth : -depth
        let top: Double = row == 0 ? -0.97 : 0.03, high = 0.94
        let across: Double = b / side / a
        let out: Double = left ? -half : half
        return [cx * across, cy * across, across,
                0, high * unit / side / a, 0,
                cx + out / a, cy + top * unit / a, 1]
    }
}

/// When Cover pile drops a cover, and where it lands.
enum FullScreenPile {
    /// Covers kept on the table, and the seconds after which a fallen one joins the settled picture.
    static let kept = 30, settle = 0.7

    /// Never more than three a second; fewer the quieter the music, and one now and then without any beat.
    static func due(since gap: Double, beat: Bool, force: Double) -> Bool {
        if gap >= 3.5 { return true }
        let wait: Double = max(0.34, 1.6 - 1.4 * min(1, max(0, force) / 0.6))
        return beat && gap >= wait
    }

    /// `x` is a share of the width from the centre; `y` and `size` are in a design 900 high. Fifteen places are taken in turn.
    static func place(_ k: Int, level: Double) -> (x: Double, y: Double, size: Double, tilt: Double) {
        func rnd(_ s: Int) -> Double {
            let v: Double = sin(Double(k) * 127.1 + Double(s) * 311.7) * 43758.5453
            return v - floor(v)
        }
        let at: Int = (k * 7) % 15
        let x: Double = (150 + Double(at % 5) * 285 + (rnd(1) - 0.5) * 120 - 720) / 1440
        let y: Double = 140 + Double(at / 5) * 310 + (rnd(2) - 0.5) * 110
        return (x, y, 210 + 130 * level, (rnd(3) - 0.5) * 0.28)
    }
}
