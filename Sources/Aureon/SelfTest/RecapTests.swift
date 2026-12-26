import Foundation

func recapTests() -> [(String, TestFn)] {
    let t = RecapTests()
    return [("recap.stable", t.sameInputSameRecap), ("recap.different", t.listenersDiffer), ("recap.figures", t.figuresMatchACount), ("recap.small", t.smallAndEmptyTags), ("recap.covers", t.coversHangApart), ("recap.speed", t.longLogIsQuick)]
}

struct RecapListener {
    var entries: [PlayLogEntry] = []
    var tracks: [String: TrackDTO] = [:]

    static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    static let newYear = 1_767_225_600.0        // 1 January 2026, UTC

    mutating func play(day: Int, at seconds: Double, artist: String, album: String, number: Int, year: Int?, genre: String, length: Double) {
        let title = "Song \(artist) \(album) \(number)", path = "/m/\(artist)/\(album)/\(number)"
        entries.append(PlayLogEntry(date: Self.newYear + Double(day) * 86400 + seconds, path: path, title: title, artist: artist, album: album, seconds: length))
        tracks[path] = TrackDTO(id: path, path: path, title: title, trackNumber: number, duration: length, codec: "FLAC", sampleRate: 44100, bitDepth: 16, channels: 2, year: year, credits: [], genres: [genre])
    }

    /// Late nights, a handful of metal bands, one song over and over.
    static func metal() -> RecapListener {
        var l = RecapListener(), r = SplitMix(seed: 11)
        for day in 0..<360 where Int.random(in: 0..<10, using: &r) < 6 {
            var t = Double(Int.random(in: 82000..<84000, using: &r))
            for k in 0..<Int.random(in: 4..<12, using: &r) {
                let a = day > 90 && day < 120 ? 1 : Int.random(in: 0..<6, using: &r)
                let fav = (day > 200 && day < 207 && k % 2 == 0) || (day == 203)
                l.play(day: day, at: t, artist: fav ? "Iron Vale" : "Band \(a)", album: fav ? "Anvil" : "Record \(a)", number: fav ? 3 : Int.random(in: 1..<9, using: &r), year: 2004, genre: "Metal", length: 300)
                t += 310
            }
        }
        return l
    }

    /// Daytime, whole albums in order, old recordings.
    static func classical() -> RecapListener {
        var l = RecapListener(), r = SplitMix(seed: 22)
        for day in 0..<365 where day % 7 < 5 && !(210..<240).contains(day) {
            let a = day % 3 == 0 ? 0 : Int.random(in: 0..<12, using: &r)
            var t = 9 * 3600.0
            for n in 1...6 {
                l.play(day: day, at: t, artist: "Composer \(a % 8)", album: "Symphonies \(a)", number: n, year: 1958 + a, genre: "Classical", length: 520)
                t += 521
            }
        }
        return l
    }

    /// Two thousand artists, mostly one song each.
    static func explorer() -> RecapListener {
        var l = RecapListener(), r = SplitMix(seed: 33)
        let genres = ["Jazz", "Techno", "Folk", "Ambient", "Highlife", "Dub"]
        var next = 0
        for day in 0..<300 {
            var t = Double(Int.random(in: 40000..<52000, using: &r)) + (day % 7 == 2 || day % 7 == 3 ? 4 * 3600 : 0)
            for _ in 0..<10 {
                let a = next < 2000 ? next : Int.random(in: 0..<2000, using: &r)
                next += 1
                l.play(day: day, at: t, artist: "Name \(a)", album: "LP \(a)", number: 1 + a % 5, year: 1970 + a % 55, genre: genres[day % 11 == 0 ? Int.random(in: 0..<6, using: &r) : day / 50], length: 240)
                t += 250
            }
        }
        return l
    }

    static func tiny(_ count: Int = 40) -> RecapListener {
        var l = RecapListener()
        for i in 0..<count { l.play(day: 40 + i / 5, at: 7 * 3600 + Double(i % 5) * 200, artist: "Quiet \(i % 3)", album: "Small", number: 1 + i % 4, year: nil, genre: "Pop", length: 190) }
        return l
    }

    func recap() -> YearRecap? { YearRecap.make(entries, year: 2026, tracks: tracks, calendar: Self.calendar) }
    func candidates() -> [YearRecap.Card] { YearRecap.candidates(entries, year: 2026, tracks: tracks, calendar: Self.calendar) }
}

struct RecapTests {
    private let all = [RecapListener.metal(), .classical(), .explorer(), .tiny()]

    func sameInputSameRecap() {
        for l in all {
            var other = l
            other.entries.reverse()
            let a = l.recap()
            expect(a != nil && a == other.recap(), "order of the log does not matter")
            let back = a.flatMap { try? JSONDecoder().decode(YearRecap.self, from: JSONEncoder().encode($0)) }
            expect(back?.cards.map(\.text) == a?.cards.map(\.text) && back?.cable == a?.cable, "survives encoding")
        }
    }

    func listenersDiffer() {
        let r = all.compactMap { $0.recap() }
        expect(Set(r.map(\.cable.name)).count == r.count, "no name twice")
        for i in r.indices { for j in r.indices where j > i {
            let shared = Set(r[i].cards.map(\.id)).intersection(r[j].cards.map(\.id))
            expect(shared.count <= 3, "listeners \(i) and \(j) share \(shared.sorted())")
        } }
        for x in r {
            expect(x.cable.months.count == 12 && x.cable.months.max() == 1 && x.cable.hours.count == 24 && x.cable.covers.count <= 3)
            expect(zip(x.cable.covers, x.cable.covers.dropFirst()).allSatisfy { $1.month - $0.month > 1 }, "covers apart and in month order")
            expect(x.cards.count >= 3 && x.cards.count <= 7)
            let subjects = x.cards.flatMap(\.subjects)
            expect(Set(subjects).count == subjects.count, "no subject twice")
        }
    }

    /// Each sentence is checked against a plain recount of the log.
    func figuresMatchACount() {
        let cal = RecapListener.calendar
        var kinds = Set<String>()
        for l in all {
            let es = l.entries.sorted { $0.date < $1.date }
            func part(_ c: Calendar.Component, _ e: PlayLogEntry) -> Int { cal.component(c, from: Date(timeIntervalSince1970: e.date)) }
            func day(_ e: PlayLogEntry) -> Int { Int((e.date - RecapListener.newYear) / 86400) }
            let total = es.reduce(0) { $0 + $1.seconds }
            func minutes(_ s: Double) -> String {
                let m = Int((s / 60).rounded()), h = m / 60, r = m % 60
                let hs = h == 1 ? "1 hour" : "\(h) hours", ms = r == 1 ? "1 minute" : "\(r) minutes"
                return h == 0 ? ms : r == 0 ? hs : hs + " " + ms
            }
            func named(_ c: YearRecap.Card) -> PlayLogEntry { es.first { $0.path == c.path }! }
            for c in l.candidates() {
                kinds.insert(c.id)
                var want: [String] = []
                switch c.id {
                case "repeatDay":
                    let most = Dictionary(grouping: es) { "\(day($0))|\($0.title)" }.values.map(\.count).max()!
                    want = [most == 2 ? "twice" : "\(most) times"]
                case "takeover":
                    let who = named(c).artist
                    let shares = (1...12).compactMap { m -> Int? in
                        let month = es.filter { part(.month, $0) == m }
                        guard month.count >= 10 else { return nil }
                        return Int((month.filter { $0.artist == who }.reduce(0) { $0 + $1.seconds } / month.reduce(0) { $0 + $1.seconds } * 100).rounded())
                    }
                    want = ["\(shares.max()!)%"]
                case "finished":
                    let album = es.filter { $0.album == named(c).album }
                    let last = album.map { l.tracks[$0.path]!.trackNumber! }.max()!
                    var runs = 0, at = 0, previous = -1.0e12
                    for e in es {
                        let n = l.tracks[e.path]!.trackNumber!
                        if e.album == named(c).album && n == 1 { at = 1 }
                        else if e.album == named(c).album && n == at + 1 && e.date - previous < 900 { at = n }
                        else { at = 0 }
                        if at == last { runs += 1; at = 0 }
                        previous = e.date
                    }
                    want = [runs == 2 ? "twice" : "\(runs) times", "\(last)"]
                case "hour":
                    let h = (0..<24).map { h in es.filter { part(.hour, $0) == h }.reduce(0) { $0 + $1.seconds } }
                    want = [String(format: "%02d:00", h.firstIndex(of: h.max()!)!), minutes(h.max()!)]
                case "session":
                    var best = (0.0, 0), now = (0.0, 0), end = -1.0e12
                    for e in es {
                        if e.date - end > 900 { now = (0, 0) }
                        now = (now.0 + e.seconds, now.1 + 1); end = e.date + e.seconds
                        if now.0 > best.0 { best = now }
                    }
                    want = [minutes(best.0)]
                case "comeback":
                    let days = es.filter { $0.path == c.path }.map(day)
                    let gaps = zip(days, days.dropFirst()).map { $1 - $0 }
                    expect(gaps.contains { $0 >= 60 && c.text.contains("\($0) days") }, c.text)
                case "discovery":
                    let n = es.filter { $0.artist == named(c).artist }.count
                    want = ["\(n) "]
                case "decade":
                    let dated = es.filter { l.tracks[$0.path]!.year != nil }
                    let by = Dictionary(grouping: dated) { l.tracks[$0.path]!.year! / 10 * 10 }.mapValues { $0.reduce(0) { $0 + $1.seconds } }
                    let d = by.max { $0.value < $1.value }!
                    want = ["\(d.key)s", "\(Int((d.value / dated.reduce(0) { $0 + $1.seconds } * 100).rounded()))%"]
                case "weekend":
                    want = ["\(Int((es.filter { [1, 7].contains(part(.weekday, $0)) }.reduce(0) { $0 + $1.seconds } / total * 100).rounded()))%"]
                case "obsession":
                    let mine = es.filter { $0.path == c.path }.map(day)
                    let week = mine.map { d in mine.filter { $0 >= d && $0 < d + 7 }.count }.max()!
                    want = ["\(week) ", "\(mine.count)"]
                case "loyal":
                    let first = day(es[0])
                    let weeks = Set(es.filter { $0.artist == named(c).artist }.map { (day($0) - first) / 7 }).count
                    want = ["\(weeks) "]
                case "quiet":
                    let by = (part(.month, es[0])...part(.month, es.last!)).map { m in es.filter { part(.month, $0) == m } }
                    let q = by.min { $0.reduce(0) { $0 + $1.seconds } < $1.reduce(0) { $0 + $1.seconds } }!
                    if !q.isEmpty { want = ["\(q.count) play"] }
                case "owl":
                    let n = es.filter { [3, 4].contains(part(.hour, $0)) }.count
                    want = [n == 1 ? "once" : n == 2 ? "twice" : "\(n) times"]
                case "streak":
                    var best = 0, run = 0, previous = -9
                    for d in Set(es.map(day)).sorted() { run = d == previous + 1 ? run + 1 : 1; previous = d; best = max(best, run) }
                    want = ["\(best) "]
                case "total": want = [minutes(total)]
                case "song":
                    want = ["\(Dictionary(grouping: es, by: \.title).values.map(\.count).max()!)"]
                case "once":
                    let by = Dictionary(grouping: es, by: \.artist)
                    want = ["\(by.values.filter { $0.count == 1 }.count) ", "\(by.count)"]
                case "oldest": want = ["\(es.compactMap { l.tracks[$0.path]!.year }.min()!)"]
                case "bigDay":
                    let d = Dictionary(grouping: es, by: day).values.max { $0.reduce(0) { $0 + $1.seconds } < $1.reduce(0) { $0 + $1.seconds } }!
                    want = [minutes(d.reduce(0) { $0 + $1.seconds })]
                default: break
                }
                for w in want { expect(c.text.contains(w), "\(c.id): wanted \(w) in \(c.text)") }
                expect(!c.text.contains("!"), c.text)
            }
        }
        expect(kinds.count >= 18, "kinds seen: \(kinds.sorted())")
    }

    func smallAndEmptyTags() {
        expect(RecapListener.tiny(29).recap() == nil, "too little to tell")
        expect(RecapListener().recap() == nil)
        expect((RecapListener.tiny(30).recap()?.cards.count ?? 0) == 3)
        var blank = RecapListener.tiny()
        for i in blank.entries.indices { blank.entries[i].title = ""; blank.entries[i].artist = ""; blank.entries[i].album = "" }
        blank.tracks = [:]
        let r = blank.recap()
        expect(r != nil && r!.cable.covers.isEmpty && !r!.cards.contains { $0.text.contains("“”") || $0.text.contains(" by .") })
    }

    func coversHangApart() {
        var l = RecapListener()
        // March, April, May, November, July: most heard first
        for (album, day, count) in [("A", 70, 20), ("B", 100, 15), ("C", 130, 12), ("D", 320, 10), ("E", 190, 8)] {
            for i in 0..<count { l.play(day: day, at: Double(i) * 200, artist: "Artist \(album)", album: album, number: 1, year: nil, genre: "Pop", length: 190) }
        }
        let r = l.recap()
        expect(r?.cable.covers.map(\.album) == ["A", "C", "D"], "a neighbouring month is passed over")
        expect(r?.cable.covers.map(\.month) == [2, 4, 10] && r?.artists == 5)
        expect(r?.cable == l.recap()?.cable, "same input, same cable")
    }

    func longLogIsQuick() {
        var l = RecapListener(), r = SplitMix(seed: 44)
        for i in 0..<50_000 {
            let a = Int.random(in: 0..<900, using: &r)
            l.play(day: i * 365 / 50_000, at: Double(i % 137) * 600, artist: "A\(a)", album: "B\(a)", number: 1 + i % 9, year: 1990, genre: "Rock", length: 200)
        }
        let start = Date()
        expect(l.recap() != nil)
        let took = Date().timeIntervalSince(start)
        print("    recap of 50,000 plays: \(String(format: "%.2f", took)) s")
        expect(took < 1, "took \(took) s")
    }
}
