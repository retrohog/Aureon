import Foundation

// The facts behind the yearly recap: one planet drawn from the year's listening, then the stories that are unusual for this listener. No screens here.

struct YearRecap: Codable, Equatable {
    enum Surface: String, Codable { case smooth, banded, swirled, cratered, speckled }
    struct Moon: Codable, Equatable {
        var album: String, artist: String, path: String
        var size: Double            // 0...1 against the most heard album
        var phase: Double           // 0...1 round the orbit, from the day first played
        var seconds: Double
    }
    struct Planet: Codable, Equatable {
        var name: String
        var rings: [Double]         // 12 months, 0...1
        var moons: [Moon]
        var hours: [Double]         // 24 hours, 0...1
        var surface: Surface
        var turbulence: Double      // 0...1
        var tilt: Double            // degrees, positive leans to the night
        var spin: Double            // 0...1, long sittings turn slowly
        var coverPaths: [String]
    }
    struct Chart: Codable, Equatable {
        enum Kind: String, Codable { case hours, week, months, list }
        var kind: Kind
        var values: [Double]        // week runs Monday to Sunday
        var labels: [String]
    }
    struct Card: Codable, Equatable {
        var id: String
        var headline: String
        var text: String
        var surprise: Double
        var subjects: [String]      // two cards never share one
        var path: String?
        var chart: Chart?
    }

    var year: Int
    var seed: UInt64
    var plays: Int
    var seconds: Double
    var planet: Planet
    var cards: [Card]
    var closing: Card

    /// Below this there is not enough to tell.
    static let minimumPlays = 30

    static func make(_ entries: [PlayLogEntry], year: Int, tracks: [String: TrackDTO], calendar: Calendar) -> YearRecap? {
        guard let y = RecapYear(entries, year: year, tracks: tracks, calendar: calendar), y.plays.count >= minimumPlays else { return nil }
        let planet = y.planet()
        return YearRecap(year: year, seed: y.seed, plays: y.plays.count, seconds: y.total, planet: planet,
                         cards: pick(y.candidates(), count: min(7, max(3, y.plays.count / 10)), seed: y.seed), closing: y.closing(planet.name))
    }

    /// Every story the year can tell, chosen or not.
    static func candidates(_ entries: [PlayLogEntry], year: Int, tracks: [String: TrackDTO], calendar: Calendar) -> [Card] {
        RecapYear(entries, year: year, tracks: tracks, calendar: calendar)?.candidates() ?? []
    }

    private static func pick(_ all: [Card], count: Int, seed: UInt64) -> [Card] {
        // a little seeded noise, so near ties do not fall the same way for everyone
        let ranked = all.map { (card: $0, score: $0.surprise + Double(RecapYear.hash($0.id, seed) % 1000) / 8000) }.sorted { ($0.score, $1.card.id) > ($1.score, $0.card.id) }
        var used = Set<String>(), chosen: [Card] = []
        for r in ranked where chosen.count < count && used.isDisjoint(with: r.card.subjects) {
            used.formUnion(r.card.subjects); chosen.append(r.card)
        }
        guard chosen.count > 2 else { return chosen }
        // the strongest is kept for last, the others alternate between charts, covers and plain words
        let finale = chosen.removeFirst()
        func shape(_ c: Card) -> Int { c.chart != nil ? 0 : c.path != nil ? 1 : 2 }
        var ordered: [Card] = []
        while !chosen.isEmpty {
            let i = chosen.firstIndex { c in ordered.last.map { shape($0) != shape(c) } ?? true } ?? 0
            ordered.append(chosen.remove(at: i))
        }
        return ordered + [finale]
    }
}

private struct RecapPlay {
    var e: PlayLogEntry
    var month: Int, day: Int, hour: Int, weekday: Int, dayOfMonth: Int      // month 0...11, weekday 0 = Monday, day counts from the era
    var artist: String, song: String, album: String                         // lowercased keys, empty when the tag is
    var track: TrackDTO?
}

private struct RecapGroup {
    var plays: [Int] = []
    var seconds = 0.0
}

private struct RecapYear {
    let year: Int
    var plays: [RecapPlay] = []
    var total = 0.0
    var seed: UInt64 = 0
    var artists: [String: RecapGroup] = [:], songs: [String: RecapGroup] = [:], albums: [String: RecapGroup] = [:]
    var sessions: [Range<Int>] = []
    var months = [Double](repeating: 0, count: 12), hours = [Double](repeating: 0, count: 24), week = [Double](repeating: 0, count: 7)
    var days: [Int: RecapGroup] = [:]
    var heardBefore = Set<String>()     // artists in the log from earlier years
    var logStart = 0.0
    var yearStart = 0.0, yearLength = 1.0
    // runs through an album in order, per album key
    var inOrder: [String: Int] = [:], finishes: [String: Int] = [:], lastTrack: [String: Int] = [:]

    static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    static let sessionGap = 900.0

    static func hash(_ s: String, _ h: UInt64 = 0xcbf29ce484222325) -> UInt64 {
        var h = h
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        var mix = SplitMix(seed: h)
        return mix.next()
    }

    init?(_ entries: [PlayLogEntry], year: Int, tracks: [String: TrackDTO], calendar: Calendar) {
        self.year = year
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)), let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { return nil }
        yearStart = start.timeIntervalSince1970
        let yearEnd = end.timeIntervalSince1970
        yearLength = yearEnd - yearStart
        logStart = .greatestFiniteMagnitude
        var mine: [PlayLogEntry] = []
        for e in entries {
            logStart = min(logStart, e.date)
            if e.date >= yearStart && e.date < yearEnd { mine.append(e) }
            else if e.date < yearStart && !e.artist.isEmpty { heardBefore.insert(e.artist.lowercased()) }
        }
        if mine.isEmpty { return nil }
        mine.sort { ($0.date, $0.path) < ($1.date, $1.path) }
        plays.reserveCapacity(mine.count)
        // the calendar is asked once a day; asking for every play is far too slow on a long log
        var from = 0.0, until = 0.0, month = 0, day = 0, weekday = 0, dom = 1
        var h: UInt64 = 0xcbf29ce484222325
        for e in mine {
            let date = Date(timeIntervalSince1970: e.date)
            if e.date >= until || e.date < from {
                guard let d = calendar.dateInterval(of: .day, for: date) else { continue }
                from = d.start.timeIntervalSince1970; until = d.end.timeIntervalSince1970
                let c = calendar.dateComponents([.month, .day, .weekday], from: date)
                month = (c.month ?? 1) - 1; dom = c.day ?? 1; weekday = ((c.weekday ?? 2) + 5) % 7
                day = calendar.ordinality(of: .day, in: .era, for: date) ?? Int(from / 86400)
            }
            let hour = until - from == 86400 ? Int((e.date - from) / 3600) : calendar.component(.hour, from: date)
            let artist = e.artist.lowercased()
            let song = (e.title.isEmpty ? e.path : e.title.lowercased()) + "|" + artist
            let album = e.album.isEmpty ? "" : e.album.lowercased() + "|" + artist
            let i = plays.count
            plays.append(RecapPlay(e: e, month: month, day: day, hour: min(23, max(0, hour)), weekday: weekday, dayOfMonth: dom, artist: artist, song: song, album: album, track: tracks[e.path]))
            total += e.seconds
            months[month] += e.seconds; hours[plays[i].hour] += e.seconds; week[weekday] += e.seconds
            days[day, default: RecapGroup()].plays.append(i); days[day]!.seconds += e.seconds
            if !artist.isEmpty { artists[artist, default: RecapGroup()].plays.append(i); artists[artist]!.seconds += e.seconds }
            songs[song, default: RecapGroup()].plays.append(i); songs[song]!.seconds += e.seconds
            if !album.isEmpty { albums[album, default: RecapGroup()].plays.append(i); albums[album]!.seconds += e.seconds }
            h = Self.hash("\(Int(e.date))|\(Int(e.seconds))|\(e.title)|\(e.artist)|\(e.album)", h)
        }
        if plays.isEmpty { return nil }
        seed = h
        var first = 0
        for i in 1...plays.count where i == plays.count || plays[i].e.date - (plays[i - 1].e.date + plays[i - 1].e.seconds) > Self.sessionGap {
            sessions.append(first..<i); first = i
        }
        findRuns()
    }

    private mutating func findRuns() {
        for p in plays where !p.album.isEmpty { if let n = p.track?.trackNumber, (p.track?.discNumber ?? 1) == 1 { lastTrack[p.album] = max(lastTrack[p.album] ?? 0, n) } }
        for s in sessions {
            var i = s.lowerBound
            while i < s.upperBound {
                let p = plays[i]
                var j = i + 1
                if !p.album.isEmpty, let n = p.track?.trackNumber, (p.track?.discNumber ?? 1) == 1 {
                    while j < s.upperBound, plays[j].album == p.album, plays[j].track?.trackNumber == n + (j - i), (plays[j].track?.discNumber ?? 1) == 1 { j += 1 }
                    if j - i >= 4 {
                        inOrder[p.album, default: 0] += j - i
                        if n == 1 && n + j - i - 1 == lastTrack[p.album] { finishes[p.album, default: 0] += 1 }
                    }
                }
                i = j
            }
        }
    }

    // MARK: words

    private func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
    private func times(_ n: Int) -> String { n == 1 ? "once" : n == 2 ? "twice" : "\(n) times" }
    private func span(_ s: Double) -> String {
        let m = max(1, Int((s / 60).rounded()))
        if m < 60 { return count(m, "minute") }
        return m % 60 == 0 ? count(m / 60, "hour") : count(m / 60, "hour") + " " + count(m % 60, "minute")
    }
    private func date(_ i: Int) -> String { "\(plays[i].dayOfMonth) \(Self.monthNames[plays[i].month])" }
    private func clock(_ h: Int) -> String { String(format: "%02d:00", h) }
    private func title(_ i: Int) -> String { plays[i].e.title.isEmpty ? "an untitled track" : "“\(plays[i].e.title)”" }
    private func song(_ i: Int) -> String { plays[i].e.artist.isEmpty ? title(i) : "\(title(i)) by \(plays[i].e.artist)" }
    private func percent(_ part: Double) -> Int { Int((part * 100).rounded()) }
    private func phrase(_ id: String, _ options: [String]) -> String { options[Int(Self.hash(id, seed) % UInt64(options.count))] }
    private func capital(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    private func card(_ id: String, _ surprise: Double, _ headlines: [String], _ texts: [String], _ subjects: [String], play: Int? = nil, chart: YearRecap.Chart? = nil) -> YearRecap.Card {
        YearRecap.Card(id: id, headline: phrase(id + "h", headlines), text: capital(phrase(id, texts)), surprise: min(1, max(0, surprise)),
                       subjects: subjects.filter { !$0.isEmpty }, path: play.map { plays[$0].e.path }, chart: chart)
    }

    private func about(_ i: Int) -> String { plays[i].artist.isEmpty ? plays[i].song : plays[i].artist }

    /// Most first, ties by key, so dictionary order never shows.
    private func top(_ d: [String: RecapGroup], _ value: (RecapGroup) -> Double) -> (key: String, group: RecapGroup)? {
        var best: (key: String, group: RecapGroup)?, most = -Double.infinity
        for (k, g) in d {
            let v = value(g)
            if v > most || (v == most && k < best!.key) { most = v; best = (k, g) }
        }
        return best
    }

    // MARK: planet

    private var nightShare: Double { total > 0 ? [22, 23, 0, 1, 2, 3, 4].reduce(0) { $0 + hours[$1] } / total : 0 }
    private var averageSession: Double { total / Double(max(1, sessions.count)) }

    func planet() -> YearRecap.Planet {
        let n = Double(plays.count)
        let variety = Double(artists.count) / n
        let maxMonth = max(1, months.max() ?? 1), maxHour = max(1, hours.max() ?? 1)
        let ranked = albums.sorted { ($0.value.seconds, $1.key) > ($1.value.seconds, $0.key) }.prefix(5)
        let moons = ranked.map { a -> YearRecap.Moon in
            let p = plays[a.value.plays[0]]
            return YearRecap.Moon(album: p.e.album, artist: p.e.artist, path: p.e.path, size: a.value.seconds / max(1, ranked.first!.value.seconds),
                                  phase: (p.e.date - yearStart) / yearLength, seconds: a.value.seconds)
        }
        let light = (6..<18).reduce(0) { $0 + hours[$1] }
        let surface: YearRecap.Surface = variety < 0.03 ? .smooth : variety < 0.08 ? .banded : variety < 0.18 ? .swirled : variety < 0.4 ? .cratered : .speckled
        return YearRecap.Planet(name: name(), rings: months.map { $0 / maxMonth }, moons: moons, hours: hours.map { $0 / maxHour }, surface: surface,
                                turbulence: min(1, variety.squareRoot()), tilt: total > 0 ? (total - 2 * light) / total * 35 : 0,
                                spin: 1800 / (1800 + averageSession), coverPaths: moons.map(\.path))
    }

    private func name() -> String {
        let n = Double(plays.count)
        let dated = plays.filter { $0.track?.year != nil }
        let old = Double(dated.filter { $0.track!.year! < year - 25 }.count) / Double(max(1, dated.count))
        let traits = [nightShare * 2, Double(inOrder.values.reduce(0, +)) / n * 1.3, (1 - Double(songs.count) / n) * 0.9,
                      Double(artists.count) / n * 2.5, old, averageSession / 9000]
        // night, albums, repeats, new names, old music, long sittings
        let first = [["Midnight", "Nocturnal", "Moonlit", "Lamplit", "Sleepless", "Starless", "Vesper"],
                     ["Patient", "Devoted", "Whole", "Orderly", "Faithful", "Unhurried", "Deliberate"],
                     ["Looping", "Stubborn", "Circling", "Familiar", "Insistent", "Returning", "Echoing"],
                     ["Restless", "Wandering", "Curious", "Uncharted", "Roaming", "Scattered", "Far"],
                     ["Amber", "Sepia", "Ancient", "Weathered", "Gramophone", "Heirloom", "Dusty"],
                     ["Endless", "Marathon", "Deep", "Slow", "Vast", "Tireless", "Long"]]
        let second = [["Lantern", "Owl", "Eclipse", "Harbour", "Candle", "Comet", "Dusk"],
                      ["Library", "Cathedral", "Archive", "Atlas", "Chapter", "Opus", "Gallery"],
                      ["Orbit", "Carousel", "Spiral", "Refrain", "Pendulum", "Ember", "Ritual"],
                      ["Frontier", "Compass", "Voyager", "Meridian", "Nomad", "Passage", "Horizon"],
                      ["Relic", "Attic", "Jukebox", "Monument", "Fossil", "Almanac", "Parlour"],
                      ["Expanse", "Plateau", "Tundra", "Current", "Odyssey", "Reach", "Ocean"]]
        let order = traits.indices.sorted { (traits[$0], $1) > (traits[$1], $0) }
        return first[order[0]][Int(Self.hash("first", seed) % 7)] + " " + second[order[1]][Int(Self.hash("second", seed) % 7)]
    }

    func closing(_ planet: String) -> YearRecap.Card {
        let what = "\(count(plays.count, "play")), \(span(total)) and \(count(artists.count, "artist"))"
        return card("closing", 0, [planet], ["\(what) made \(planet). There is only the one.", "\(planet) is built from \(what). Nobody else has these.",
                    "That was \(year): \(what). Keep \(planet) somewhere safe.", "\(what), pressed into a single world called \(planet)."], [])
    }

    // MARK: stories

    func candidates() -> [YearRecap.Card] {
        var out: [YearRecap.Card] = []
        let n = plays.count

        // most plays of one song in one day
        var daily: [String: (Int, Int)] = [:], repeatDay = (n: 0, play: 0)
        for (i, p) in plays.enumerated() {
            let k = "\(p.day)|\(p.song)"
            let v = (daily[k]?.0 ?? 0) + 1
            daily[k] = (v, i)
            if v > repeatDay.n { repeatDay = (v, i) }
        }
        if repeatDay.n >= 3 {
            let i = repeatDay.play, k = times(repeatDay.n)
            out.append(card("repeatDay", 0.25 + Double(repeatDay.n - 3) / 12, ["On repeat", "Again, again", "One more time"],
                            ["\(date(i)): you played \(song(i)) \(k) before the day was out.", "On \(date(i)), \(song(i)) came round \(k). It clearly had something to say.",
                             "\(song(i)), \(k), all on \(date(i)). No notes."], [about(i), "day\(plays[i].day)"], play: i))
        }

        // an artist who owned a month
        var byMonth = [[String: RecapGroup]](repeating: [:], count: 12), monthSeconds = months, monthPlays = [Int](repeating: 0, count: 12)
        for (i, p) in plays.enumerated() {
            monthPlays[p.month] += 1
            if !p.artist.isEmpty { byMonth[p.month][p.artist, default: RecapGroup()].plays.append(i); byMonth[p.month][p.artist]!.seconds += p.e.seconds }
        }
        var takeover: (share: Double, month: Int, key: String, play: Int)?
        for m in 0..<12 where monthPlays[m] >= 10 {
            guard let a = top(byMonth[m], { $0.seconds }), a.group.plays.count >= 8 else { continue }
            let share = a.group.seconds / max(1, monthSeconds[m])
            if share > (takeover?.share ?? 0.35) { takeover = (share, m, a.key, a.group.plays[0]) }
        }
        if let t = takeover {
            var v = [Double](repeating: 0, count: 12)
            for i in artists[t.key]!.plays { v[plays[i].month] += plays[i].e.seconds / 3600 }
            let who = plays[t.play].e.artist, m = Self.monthNames[t.month], p = percent(t.share)
            // owning a month means less when the same name owns the whole year
            out.append(card("takeover", (t.share - artists[t.key]!.seconds / max(1, total)) * 1.6 + 0.15, ["A hostile takeover", "\(m) belonged to someone", "Under new management"],
                            ["\(who) took \(p)% of your listening in \(m).", "In \(m), \(p)% of everything you heard was \(who). The rest queued politely.",
                             "\(m) leaned hard on \(who): \(p)% of everything you played."], [t.key], play: t.play,
                            chart: .init(kind: .months, values: v, labels: Self.monthNames)))
        }

        // albums in order
        if let a = top(albums.filter { $0.value.plays.count >= 8 && inOrder[$0.key] != nil }, { Double(inOrder[plays[$0.plays[0]].album]!) / Double($0.plays.count) }) {
            let share = Double(inOrder[a.key]!) / Double(a.group.plays.count), i = a.group.plays[0], name = plays[i].e.album
            if share >= 0.7 {
                let p = percent(share)
                out.append(card("inOrder", share * 0.75, ["The proper way", "No skipping", "Track order matters"],
                                ["\(p)% of your plays from \(name) came in running order, the way it was cut.", "You treat \(name) as one piece: \(p)% of its plays ran in album order.",
                                 "\(name) is not a shuffle record to you. \(p)% of the time it went in order."], [about(i), a.key], play: i))
            }
        }
        if let f = finishes.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), f.value >= 2 {
            let i = albums[f.key]!.plays[0], name = plays[i].e.album, last = lastTrack[f.key]!
            out.append(card("finished", 0.3 + Double(f.value) / 15, ["Seen through to the end", "All the way", "Cover to cover"],
                            ["You went from track 1 to track \(last) of \(name) \(times(f.value)).", "\(name), tracks 1 to \(last), unbroken, \(times(f.value)). Commitment.",
                             "The album you finished most was \(name): \(times(f.value)) from track 1 to track \(last)."], [about(i), f.key], play: i))
        }

        // the hour
        if let m = hours.max(), m > 0, let h = hours.firstIndex(of: m) {
            let share = m / total, odd = h >= 22 || h < 7
            out.append(card("hour", (share - 0.08) * 2 + (odd ? 0.35 : 0.05), ["Your hour", "Same time, every time", "The appointed hour"],
                            ["The hour starting \(clock(h)) is yours: \(span(m)) of music landed there.", "If anyone needs you at \(clock(h)), you are busy. \(span(m)) of listening says so.",
                             "\(clock(h)) is when it happens. That one hour collected \(span(m))."], ["hours"],
                            chart: .init(kind: .hours, values: hours.map { $0 / 60 }, labels: (0..<24).map(clock))))
        }

        // longest sitting
        var longest = (seconds: 0.0, range: 0..<0)
        for s in sessions { let t = s.reduce(0) { $0 + plays[$1].e.seconds }; if t > longest.seconds { longest = (t, s) } }
        if longest.range.count >= 3 && longest.seconds >= 1800 {
            let i = longest.range.lowerBound, c = count(longest.range.count, "song")
            var seen = Set<String>(), names: [String] = []
            for j in longest.range where names.count < 6 && seen.insert(plays[j].song).inserted { names.append(plays[j].e.title.isEmpty ? "Untitled" : plays[j].e.title) }
            let excess = longest.seconds / max(600, averageSession)
            out.append(card("session", (excess - 2) / 10 + longest.seconds / 36000, ["The long one", "Did you blink", "One sitting"],
                            ["On \(date(i)) you ran \(c) back to back, \(span(longest.seconds)), starting with \(title(i)).",
                             "Your longest sitting began on \(date(i)) with \(title(i)) and did not stop for \(span(longest.seconds)).",
                             "\(span(longest.seconds)), \(c), no real pause. \(date(i)) was not for interruptions."], ["day\(plays[i].day)", "session"],
                            chart: .init(kind: .list, values: [], labels: names)))
        }

        // dropped for months, then back
        var back: (score: Double, gap: Int, play: Int, before: Int)?
        for (_, g) in songs where g.plays.count >= 3 {
            for k in 2..<g.plays.count {
                let gap = plays[g.plays[k]].day - plays[g.plays[k - 1]].day
                let score = Double(gap) / 300 * min(1, 0.3 + Double(k) / 10)
                if gap >= 60 && (back == nil || score > back!.score || (score == back!.score && g.plays[k] < back!.play)) { back = (score, gap, g.plays[k], k) }
            }
        }
        if let b = back {
            out.append(card("comeback", b.score + 0.2, ["The return", "Look who is back", "Unfinished business"],
                            ["\(song(b.play)) vanished for \(b.gap) days, then walked back in on \(date(b.play)).",
                             "You left \(title(b.play)) alone for \(b.gap) days. On \(date(b.play)) you gave in.",
                             "After \(b.gap) days of silence, \(song(b.play)) returned on \(date(b.play))."], [about(b.play)], play: b.play))
        }

        out.append(card("first", 0.28, ["How it started", "Opening track", "First things first"],
                        ["\(year) opened on \(date(0)) with \(song(0)).", "The first thing you played this year was \(song(0)), on \(date(0)). It set a tone.",
                         "On \(date(0)) the year began, and \(song(0)) got there first."], [about(0)], play: 0))
        out.append(card("last", 0.24, ["The last word", "Closing track", "Where it ended"],
                        ["The latest thing on the log for \(year) is \(song(n - 1)), on \(date(n - 1)).", "\(song(n - 1)) had the last word, on \(date(n - 1)).",
                         "On \(date(n - 1)) the needle last lifted off \(song(n - 1))."], [about(n - 1)], play: n - 1))

        // found this year; the first month of a new log does not count, everything looks new then
        if let d = top(artists.filter { !heardBefore.contains($0.key) && plays[$0.value.plays[0]].e.date > logStart + 30 * 86400 && $0.value.plays.count >= 8 }, { Double($0.plays.count) }) {
            let i = d.group.plays[0], who = plays[i].e.artist, k = times(d.group.plays.count)
            out.append(card("discovery", 0.2 + Double(d.group.plays.count) / Double(n) * 2.5, ["New in your life", "The find of the year", "Nice to meet you"],
                            ["You first played \(who) on \(date(i)), and went on to play them \(k).", "Before \(date(i)) there was no \(who) here. Since then: \(count(d.group.plays.count, "play")).",
                             "\(who) arrived on \(date(i)) and stayed for \(count(d.group.plays.count, "play"))."], [d.key], play: i))
        }

        // decade
        var decades: [Int: Double] = [:], dated = 0, datedSeconds = 0.0
        for p in plays { if let y = p.track?.year, y > 1000 { decades[y / 10 * 10, default: 0] += p.e.seconds; dated += 1; datedSeconds += p.e.seconds } }
        if dated >= 20, let d = decades.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), d.value > datedSeconds * 0.45 {
            let p = percent(d.value / datedSeconds), keys = decades.keys.sorted(), age = Double(year - d.key)
            out.append(card("decade", d.value / datedSeconds * min(1, age / 45), ["Where you live", "Your decade", "Time travel"],
                            ["You live in the \(d.key)s: \(p)% of your dated listening comes from there.", "\(p)% of the music with a date on it was from the \(d.key)s. Make yourself at home.",
                             "The calendar says \(year). Your speakers say the \(d.key)s, \(p)% of the time."], ["decade"],
                            chart: .init(kind: .list, values: keys.map { decades[$0]! / 3600 }, labels: keys.map { "\($0)s" })))
        }

        // weekdays against weekends
        var split = [[Double]](repeating: [Double](repeating: 0, count: 24), count: 2)
        for p in plays { split[p.weekday >= 5 ? 1 : 0][p.hour] += p.e.seconds }
        if split[0].max()! > 0 && split[1].max()! > 0 {
            let a = split[0].firstIndex(of: split[0].max()!)!, b = split[1].firstIndex(of: split[1].max()!)!
            let apart = min(abs(a - b), 24 - abs(a - b)), share = split[1].reduce(0, +) / total
            if apart >= 3 || abs(share - 2.0 / 7) > 0.2 {
                let p = percent(share)
                out.append(card("weekend", Double(apart) / 14 + abs(share - 2.0 / 7), ["Two of you", "Weekday you, weekend you", "Split personality"],
                                ["On weekdays you peak at \(clock(a)), at weekends at \(clock(b)). Weekends hold \(p)% of your listening.",
                                 "Monday to Friday your hour is \(clock(a)); Saturday and Sunday move it to \(clock(b)). The weekend gets \(p)% of the total.",
                                 "Weekends take \(p)% of your listening, peaking at \(clock(b)). Weekday you prefers \(clock(a))."], ["hours"],
                                chart: .init(kind: .week, values: week.map { $0 / 3600 }, labels: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])))
            }
        }

        // one week of one song
        var burst: (n: Int, play: Int, all: Int)?
        for (_, g) in songs where g.plays.count >= 6 {
            var lo = 0
            for hi in g.plays.indices {
                while plays[g.plays[hi]].day - plays[g.plays[lo]].day >= 7 { lo += 1 }
                let c = hi - lo + 1
                if c >= 6 && c * 10 >= g.plays.count * 6 && (burst == nil || c > burst!.n || (c == burst!.n && g.plays[lo] < burst!.play)) { burst = (c, g.plays[lo], g.plays.count) }
            }
        }
        if let b = burst {
            let of = b.n == b.all ? "every one of its \(b.all) plays this year" : "\(b.n) of its \(b.all) plays this year"
            out.append(card("obsession", 0.25 + Double(b.n) / 40, ["A week of it", "The phase", "It was a lot"],
                            ["In the seven days from \(date(b.play)) you played \(song(b.play)) \(times(b.n)). All year: \(b.all).",
                             "\(song(b.play)) had one week, starting \(date(b.play)). That week took \(of).",
                             "From \(date(b.play)), one week of \(title(b.play)): \(of). We have all been there."], [about(b.play)], play: b.play))
        }

        // most weeks
        func weeks(_ g: RecapGroup) -> Int { Set(g.plays.map { (plays[$0].day - plays[0].day) / 7 }).count }
        if let a = top(artists.filter { $0.value.plays.count >= 8 }, { Double(weeks($0)) }), weeks(a.group) >= 8 {
            let w = weeks(a.group), i = a.group.plays[0], who = plays[i].e.artist
            let all = Set(plays.map { ($0.day - plays[0].day) / 7 }).count
            out.append(card("loyal", Double(w) / Double(max(26, all)) * 0.8, ["Always there", "The regular", "Old faithful"],
                            ["\(who) turned up in \(w) different weeks, more than anyone else.", "Week in, week out: \(who) was there in \(w) weeks of the year.",
                             "No artist kept showing up like \(who). \(w) separate weeks."], [a.key], play: i))
        }

        // quietest month between the first and last one heard
        let lo = plays[0].month, hi = plays[n - 1].month
        if hi - lo >= 3, let m = (lo...hi).min(by: { (months[$0], $0) < (months[$1], $1) }) {
            let average = (lo...hi).reduce(0) { $0 + months[$1] } / Double(hi - lo + 1)
            let name = Self.monthNames[m], c = monthPlays[m]
            out.append(card("quiet", (1 - months[m] / average) * 0.65, ["The hush", "A quiet one", "Gone fishing"],
                            c == 0 ? ["\(name) has nothing in it at all. Not a single play.", "In \(name) the speakers got the whole month off."]
                                   : ["\(name) was your quietest month: \(count(c, "play")), \(span(months[m])).", "Things went hushed in \(name), with just \(count(c, "play")).",
                                      "\(name) barely made a sound: \(span(months[m])) across \(count(c, "play"))."], ["quiet"],
                            chart: .init(kind: .months, values: months.map { $0 / 3600 }, labels: Self.monthNames)))
        }

        // four in the morning, only when it is rare
        let owls = plays.indices.filter { plays[$0].hour == 3 || plays[$0].hour == 4 }
        if let i = owls.last(where: { plays[$0].hour == 4 }) ?? owls.last, owls.count * 100 <= n * 3 {
            let c = times(owls.count)
            out.append(card("owl", 0.75 - Double(owls.count) / Double(n) * 12, ["What happened here", "The small hours", "Up late, or early"],
                            ["Between 03:00 and 05:00 you pressed play only \(c). That includes \(song(i)) on \(date(i)).",
                             "\(date(i)), somewhere past \(clock(plays[i].hour)): \(song(i)). The small hours saw you just \(c) all year.",
                             "You were up with \(song(i)) on \(date(i)). That happened \(c) between 03:00 and 05:00."], [about(i), "day\(plays[i].day)"], play: i))
        }

        // two genres that met exactly once
        var genreCount: [String: Int] = [:], meets: [String: (Int, Int)] = [:]
        for p in plays { if let g = p.track?.genres.first, !g.isEmpty { genreCount[g, default: 0] += 1 } }
        for s in sessions { for i in s.dropFirst() {
            guard let a = plays[i - 1].track?.genres.first, let b = plays[i].track?.genres.first, a != b, !a.isEmpty, !b.isEmpty else { continue }
            let k = a < b ? a + "\u{1}" + b : b + "\u{1}" + a
            meets[k] = ((meets[k]?.0 ?? 0) + 1, i)
        } }
        func rarity(_ i: Int) -> Int { min(genreCount[plays[i - 1].track!.genres[0]]!, genreCount[plays[i].track!.genres[0]]!) }
        if let m = meets.filter({ $0.value.0 == 1 && rarity($0.value.1) >= 8 }).max(by: { (rarity($0.value.1), $1.value.1) < (rarity($1.value.1), $0.value.1) }) {
            let i = m.value.1, a = plays[i - 1].track!.genres[0], b = plays[i].track!.genres[0]
            out.append(card("genres", 0.3 + Double(rarity(i)) / Double(n), ["Strangers meet", "An unlikely pairing", "First and only date"],
                            ["\(a) went straight into \(b) exactly once all year, on \(date(i)).", "On \(date(i)) you put \(b) right after \(a). It never happened again.",
                             "\(a), then \(b): \(date(i)), \(title(i - 1)) into \(title(i)). A one-off."], ["genres", "day\(plays[i].day)"], play: i))
        }

        // days in a row
        let sorted = days.keys.sorted()
        var run = 1, streak = (n: 1, end: sorted[0])
        for k in sorted.indices.dropFirst() {
            run = sorted[k] == sorted[k - 1] + 1 ? run + 1 : 1
            if run > streak.n { streak = (run, sorted[k]) }
        }
        if streak.n >= 4 {
            let a = days[streak.end - streak.n + 1]!.plays[0], b = days[streak.end]!.plays[0]
            out.append(card("streak", Double(streak.n - 5) / 60, ["Unbroken", "Every single day", "The streak"],
                            ["\(streak.n) days in a row, \(date(a)) to \(date(b)), without missing one.", "From \(date(a)) to \(date(b)) you played something every day: \(streak.n) in a row.",
                             "Your longest run was \(streak.n) days, starting \(date(a)). It ran until \(date(b))."], ["streak"]))
        }

        // all of it, against something real
        if total >= 7200 {
            let h = total / 3600
            let like: String
            if h >= 80 { like = count(Int(h / 40), "full working week") }
            else if h >= 26 { like = count(Int(h / 13), "flight") + " from London to Singapore" }
            else { like = "a walk of \(Int(h * 5)) km at an easy pace" }
            out.append(card("total", 0.1 + h / 3000, ["Added up", "The grand total", "All together now"],
                            ["\(span(total)) of music. That is \(like).", "Put end to end, your year runs \(span(total)): \(like).",
                             "You listened for \(span(total)), which comes to \(like)."], ["total"]))
        }

        // the song of the year
        if let s = top(songs, { Double($0.plays.count) }), s.group.plays.count >= 3 {
            let i = s.group.plays[0], c = s.group.plays.count
            out.append(card("song", 0.2 + Double(c) / Double(n) * 3, ["The one", "Your song, apparently", "Most played"],
                            ["\(song(i)) led the year with \(count(c, "play")).", "Nothing got more turns than \(song(i)): \(c) of them.",
                             "You came back to \(song(i)) \(times(c)), more than to anything else."], [about(i)], play: i))
        }

        // heard once and never again
        let once = artists.values.filter { $0.plays.count == 1 }.count
        if artists.count >= 10 && once * 3 >= artists.count {
            out.append(card("once", Double(once) / Double(artists.count) * min(1, Double(artists.count) / 200), ["Just passing", "One each", "The tasting menu"],
                            ["\(once) of your \(artists.count) artists got exactly one play.", "You met \(artists.count) artists and gave \(once) of them a single song.",
                             "\(once) artists out of \(artists.count) had one turn. You keep moving."], ["once"]))
        }

        // oldest recording
        if let i = plays.indices.filter({ (plays[$0].track?.year ?? 0) > 1000 }).min(by: { (plays[$0].track!.year!, $0) < (plays[$1].track!.year!, $1) }), year - plays[i].track!.year! >= 40 {
            let y = plays[i].track!.year!
            out.append(card("oldest", Double(year - y) / 140, ["The elder", "From the vault", "Older than you think"],
                            ["The oldest thing you played was \(song(i)), dated \(y).", "\(song(i)) is from \(y). You gave it a turn \(year - y) years on.",
                             "Your furthest trip back: \(y), for \(song(i))."], [about(i), "oldest"], play: i))
        }

        // the biggest day
        if let d = days.max(by: { ($0.value.seconds, $1.key) < ($1.value.seconds, $0.key) }), d.value.seconds >= 3600 {
            let i = d.value.plays[0], usual = total / Double(days.count)
            out.append(card("bigDay", (d.value.seconds / usual - 1.5) / 7, ["The big day", "All day long", "Peak day"],
                            ["\(date(i)) was enormous: \(span(d.value.seconds)) of music, \(count(d.value.plays.count, "play")).",
                             "Your loudest day on the calendar was \(date(i)), with \(count(d.value.plays.count, "play")) over \(span(d.value.seconds)).",
                             "Whatever happened on \(date(i)), it needed \(span(d.value.seconds)) of soundtrack."], ["day\(plays[i].day)"], play: i))
        }
        return out
    }
}
