import Foundation

// A small play log kept on this Mac: the library only stores totals, and a yearly report needs to know when things were played and for how long.

struct PlayLogEntry: Codable, Equatable {
    var date: Double                // when the play began, seconds since 1970
    var path: String
    var title: String
    var artist: String
    var album: String
    var seconds: Double
    var key: String { "\(date)|\(path)" }
}

final class PlayLog: @unchecked Sendable {
    /// Plays shorter than this are not kept (the same rule as the library's play count).
    static let minimum = 10.0

    static let shared: PlayLog = {
        let off = ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil || ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil || ProcessInfo.processInfo.arguments.contains("selftest")
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Aureon", isDirectory: true)
        return PlayLog(file: off ? nil : dir.appendingPathComponent("PlayLog.jsonl"))
    }()

    private let file: URL?
    private let limit: Int
    private let lock = NSLock()
    private var loaded: [PlayLogEntry]?
    private var unsaved: [PlayLogEntry] = []        // only used when there is no file
    private var current: PlayLogEntry?
    private var currentID: UUID?
    private var saved = 0.0
    private var lastTick = 0.0
    private var wasPlaying = false

    init(file: URL?, limit: Int = 60_000) { self.file = file; self.limit = limit }

    /// Called a few times a second with what is playing. Adds up the time actually heard.
    func feed(id: UUID?, path: String, title: String, artist: String, album: String, duration: Double, playing: Bool, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        let t = now.timeIntervalSince1970
        if id != currentID {
            commit()
            currentID = id
            current = id == nil ? nil : PlayLogEntry(date: t, path: path, title: title, artist: artist, album: album, seconds: 0)
            saved = 0
        } else if playing && wasPlaying, var c = current {
            c.title = title; c.artist = artist; c.album = album            // tags can arrive after the song starts
            let step = t - lastTick
            if step > 0 && step <= 5 { c.seconds += step }              // a longer gap is sleep, not listening
            current = c
            if duration > 30 && c.seconds >= duration {                 // the same song again (repeat one)
                commit()
                current = PlayLogEntry(date: t, path: path, title: title, artist: artist, album: album, seconds: 0)
                saved = 0
            } else if c.seconds - saved >= 60 { commit() }
        }
        lastTick = t
        if wasPlaying && !playing { commit() }
        wasPlaying = playing
    }

    /// The report looks songs up by path, so a renamed file takes its plays along.
    func moved(_ moves: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        commit()
        if let path = current?.path, let to = moves[path] { current?.path = to }
        var list = load()
        guard list.contains(where: { moves[$0.path] != nil }) else { return }
        for i in list.indices { if let to = moves[list[i].path] { list[i].path = to } }
        loaded = list
        guard let file else { return }
        let encoder = JSONEncoder()
        var out = Data()
        for e in list { if let d = try? encoder.encode(e) { out.append(d); out.append(0x0A) } }
        try? out.write(to: file, options: .atomic)
    }

    /// Every kept play, oldest first, including the one in progress.
    func entries() -> [PlayLogEntry] {
        lock.lock(); defer { lock.unlock() }
        commit()
        return load()
    }

    /// Writes the play in progress. A later line for the same play replaces the earlier one.
    private func commit() {
        guard let c = current, c.seconds >= Self.minimum, c.seconds > saved else { return }
        saved = c.seconds
        if var list = loaded { Self.merge(c, into: &list, limit: limit); loaded = list }
        guard let file else { Self.merge(c, into: &unsaved, limit: limit); return }
        guard var line = try? JSONEncoder().encode(c) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: file) {
            defer { try? h.close() }
            if (try? h.seekToEnd()) != nil { try? h.write(contentsOf: line) }
        } else {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? line.write(to: file, options: .atomic)
        }
    }

    private static func merge(_ e: PlayLogEntry, into list: inout [PlayLogEntry], limit: Int) {
        if let i = list.lastIndex(where: { $0.key == e.key }) { list[i] = e } else { list.append(e) }
        if list.count > limit { list.removeFirst(list.count - limit) }
    }

    private func load() -> [PlayLogEntry] {
        if let loaded { return loaded }
        guard let file else { return unsaved }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return [] }
        let parsed = Self.parse(data, limit: limit)
        // rewrite when the file carries many replaced or unreadable lines
        if parsed.lines > parsed.entries.count + 500 {
            var out = Data()
            let encoder = JSONEncoder()
            for e in parsed.entries { if let d = try? encoder.encode(e) { out.append(d); out.append(0x0A) } }
            try? out.write(to: file, options: .atomic)
        }
        loaded = parsed.entries
        return parsed.entries
    }

    /// Lines that cannot be read are skipped; the newest `limit` plays are kept.
    static func parse(_ data: Data, limit: Int) -> (entries: [PlayLogEntry], lines: Int) {
        let decoder = JSONDecoder()
        var list: [PlayLogEntry] = [], index: [String: Int] = [:], lines = 0
        for line in data.split(separator: 0x0A) {
            lines += 1
            guard line.count <= 16_384, let e = try? decoder.decode(PlayLogEntry.self, from: Data(line)), e.date.isFinite, e.seconds.isFinite, e.seconds >= 0 else { continue }
            if let i = index[e.key] { list[i] = e } else { index[e.key] = list.count; list.append(e) }
        }
        if list.count > limit { list.removeFirst(list.count - limit) }
        return (list, lines)
    }
}

/// The figures of one listening report, all made from the log.
struct ListeningReport: Equatable {
    struct Top: Equatable, Identifiable { var id: String; var name: String; var detail: String; var seconds: Double; var plays: Int }
    struct Share: Equatable, Identifiable { var id: String { name }; var name: String; var seconds: Double }

    var plays = 0
    var seconds = 0.0
    /// The first day the log knows about, across all years.
    var since: Date?
    var artists: [Top] = []
    var albums: [Top] = []
    var songs: [Top] = []
    var formats: [Share] = []
    var resolutions: [Share] = []
    var hours = [Double](repeating: 0, count: 24)

    var busiestHour: Int? {
        guard let m = hours.max(), m > 0 else { return nil }
        return hours.firstIndex(of: m)
    }

    static func years(_ entries: [PlayLogEntry], calendar: Calendar = .current) -> [Int] {
        Set(entries.map { calendar.component(.year, from: Date(timeIntervalSince1970: $0.date)) }).sorted(by: >)
    }

    static func resolution(_ t: TrackDTO) -> String {
        if t.bitDepth == 1 { return "DSD" }
        if DuplicateFinder.isLossy(t) { return "Lossy" }
        return t.bitDepth > 16 || t.sampleRate > 48_000 ? "Hi-res" : "CD quality or below"
    }

    static func make(_ entries: [PlayLogEntry], year: Int, tracks: [String: TrackDTO], calendar: Calendar = .current, top: Int = 8) -> ListeningReport {
        var r = ListeningReport()
        r.since = entries.map(\.date).min().map { Date(timeIntervalSince1970: $0) }
        var artists: [String: Top] = [:], albums: [String: Top] = [:], songs: [String: Top] = [:]
        var formats: [String: Double] = [:], resolutions: [String: Double] = [:]
        func add(_ d: inout [String: Top], _ key: String, _ name: String, _ detail: String, _ s: Double) {
            var v = d[key] ?? Top(id: key, name: name, detail: detail, seconds: 0, plays: 0)
            v.seconds += s; v.plays += 1
            d[key] = v
        }
        for e in entries {
            let date = Date(timeIntervalSince1970: e.date)
            guard calendar.component(.year, from: date) == year else { continue }
            r.plays += 1; r.seconds += e.seconds
            r.hours[min(23, max(0, calendar.component(.hour, from: date)))] += e.seconds
            if !e.artist.isEmpty { add(&artists, e.artist.lowercased(), e.artist, "", e.seconds) }
            if !e.album.isEmpty { add(&albums, e.album.lowercased() + "|" + e.artist.lowercased(), e.album, e.artist, e.seconds) }
            add(&songs, e.title.lowercased() + "|" + e.artist.lowercased(), e.title, e.artist, e.seconds)
            let t = tracks[e.path]
            formats[t.map { $0.codec.replacingOccurrences(of: " (lossy)", with: "").uppercased() } ?? "Unknown", default: 0] += e.seconds
            resolutions[t.map(resolution) ?? "Unknown", default: 0] += e.seconds
        }
        func best(_ d: [String: Top]) -> [Top] { Array(d.values.sorted { ($0.seconds, $1.id) > ($1.seconds, $0.id) }.prefix(top)) }
        func shares(_ d: [String: Double]) -> [Share] { d.map { Share(name: $0.key, seconds: $0.value) }.sorted { ($0.seconds, $1.name) > ($1.seconds, $0.name) } }
        r.artists = best(artists); r.albums = best(albums); r.songs = best(songs)
        r.formats = shares(formats); r.resolutions = shares(resolutions)
        return r
    }
}
