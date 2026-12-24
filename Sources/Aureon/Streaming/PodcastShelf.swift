import Foundation

/// `podcast://<key>.<type>`: the name an episode goes by in the queue, likes and playlists.
enum PodcastPath {
    static let scheme = "podcast://"
    static let types = ["mp3", "m4a", "aac", "wav", "flac", "aif", "aiff"]
    static func isPodcast(_ p: String) -> Bool { p.hasPrefix(scheme) }
    static func key(showID: String, episodeID: String) -> String { PodcastDownloader.key(showID + "|" + episodeID) }
    static func make(key: String, type: String) -> String { scheme + key + "." + type }
    static func key(of path: String) -> String? {
        guard isPodcast(path) else { return nil }
        let k = path.dropFirst(scheme.count).prefix { $0 != "." }
        return k.isEmpty ? nil : String(k)
    }
    /// The extension in the address's path (never its query), else the enclosure's MIME type, else mp3.
    static func type(mime: String?, address: String) -> String {
        let ext = URL(string: address)?.pathExtension.lowercased() ?? ""
        if ext == "mp4" { return "m4a" }
        if types.contains(ext) { return ext }
        let m = (mime ?? "").lowercased()
        if m.contains("mp4") || m.contains("m4a") { return "m4a" }
        if m.contains("aac") { return "aac" }
        if m.contains("flac") { return "flac" }
        if m.contains("wav") { return "wav" }
        return "mp3"
    }
}

/// An episode the listener has played, liked, queued, downloaded or put in a playlist.
struct ShelfEpisode: Codable, Equatable {
    var key: String
    var guid = ""
    var title = "Episode"
    var show = ""
    var showID = ""
    var artwork: String? = nil
    var feed: String? = nil
    var audio: String
    var type = "mp3"
    var date: Date? = nil
    var duration: Double? = nil
    var size: Int? = nil
    var position = 0.0
    var played = false
    /// Downloaded because the listener asked for it, so it is never tidied away.
    var explicit = false
    /// When it was last played or saved.
    var touched = 0.0

    var path: String { PodcastPath.make(key: key, type: type) }

    init(key: String, audio: String) { self.key = key; self.audio = audio }

    private enum Keys: String, CodingKey { case key, guid, title, show, showID, artwork, feed, audio, type, date, duration, size, position, played, explicit, touched }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        key = try c.decode(String.self, forKey: .key)
        audio = try c.decode(String.self, forKey: .audio)
        guid = (try? c.decodeIfPresent(String.self, forKey: .guid)) ?? ""
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Episode"
        show = (try? c.decodeIfPresent(String.self, forKey: .show)) ?? ""
        showID = (try? c.decodeIfPresent(String.self, forKey: .showID)) ?? ""
        artwork = try? c.decodeIfPresent(String.self, forKey: .artwork)
        feed = try? c.decodeIfPresent(String.self, forKey: .feed)
        type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? "mp3"
        date = try? c.decodeIfPresent(Date.self, forKey: .date)
        duration = try? c.decodeIfPresent(Double.self, forKey: .duration)
        size = try? c.decodeIfPresent(Int.self, forKey: .size)
        position = (try? c.decodeIfPresent(Double.self, forKey: .position)) ?? 0
        played = (try? c.decodeIfPresent(Bool.self, forKey: .played)) ?? false
        explicit = (try? c.decodeIfPresent(Bool.self, forKey: .explicit)) ?? false
        touched = (try? c.decodeIfPresent(Double.self, forKey: .touched)) ?? 0
    }
}

/// One unreadable entry is skipped instead of losing the whole file.
private struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from d: Decoder) throws { value = try? T(from: d) }
}

private struct ShelfFile: Codable {
    var shows: [PodcastShow] = []
    var episodes: [ShelfEpisode] = []
    var latest: [String: Double] = [:]          // show id → date of its newest episode, seen when the show was opened

    init(shows: [PodcastShow], episodes: [ShelfEpisode], latest: [String: Double]) { self.shows = shows; self.episodes = episodes; self.latest = latest }

    private enum Keys: String, CodingKey { case shows, episodes, latest }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        shows = ((try? c.decodeIfPresent([Lenient<PodcastShow>].self, forKey: .shows)) ?? []).compactMap(\.value)
        episodes = ((try? c.decodeIfPresent([Lenient<ShelfEpisode>].self, forKey: .episodes)) ?? []).compactMap(\.value)
        latest = (try? c.decodeIfPresent([String: Double].self, forKey: .latest)) ?? [:]
    }
}

/// Followed shows and known episodes, kept in a small JSON file.
final class PodcastShelf: @unchecked Sendable {
    static let shared = PodcastShelf(file: ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil || ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil ? nil
        : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Aureon/podcasts.json"))

    private let file: URL?
    private let lock = NSLock()
    private let writer = DispatchQueue(label: "aureon.podcast.shelf", qos: .utility)
    private var shows: [PodcastShow] = []
    private var episodes: [String: ShelfEpisode] = [:]
    private var latest: [String: Double] = [:]
    private var dirty = false
    private var changed: (@Sendable () -> Void)?

    /// Called (on any thread) when something a page shows has changed; positions saved while playing do not count.
    var onChange: (@Sendable () -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return changed }
        set { lock.lock(); changed = newValue; lock.unlock() }
    }

    init(file: URL?) {
        self.file = file
        guard let file, let d = try? Data(contentsOf: file), let f = try? JSONDecoder().decode(ShelfFile.self, from: d) else { return }
        shows = f.shows; latest = f.latest
        for e in f.episodes { episodes[e.key] = e }
    }

    // MARK: reading

    func episode(_ path: String) -> ShelfEpisode? {
        guard let k = PodcastPath.key(of: path) else { return nil }
        lock.lock(); defer { lock.unlock() }
        return episodes[k]
    }

    var allEpisodes: [ShelfEpisode] { lock.lock(); defer { lock.unlock() }; return Array(episodes.values) }

    /// The path of an episode as a feed lists it, the one already on the shelf when it is known.
    func path(for ep: PodcastEpisode, of show: PodcastShow) -> String {
        let k = PodcastPath.key(showID: show.id, episodeID: ep.id)
        lock.lock(); defer { lock.unlock() }
        return episodes[k]?.path ?? PodcastPath.make(key: k, type: PodcastPath.type(mime: ep.type, address: ep.audioURL))
    }

    /// An episode as a row of Liked Songs, a playlist or the queue.
    func track(_ path: String) -> TrackDTO? {
        guard let e = episode(path) else { return nil }
        return TrackDTO(id: e.path, path: e.path, title: e.title, trackNumber: nil, discNumber: nil, duration: e.duration ?? 0, codec: e.type.uppercased(),
                        sampleRate: 0, bitDepth: 0, channels: 0, year: nil, releaseID: nil, releaseTitle: "Podcast", workID: nil, workTitle: nil, catalog: nil,
                        movementID: nil, movementNumber: nil, movementTitle: nil,
                        credits: [CreditDTO(role: CreditRole.artist.rawValue, name: e.show, instrument: nil, partyID: "")], genres: [], mbRecordingID: nil)
    }

    /// Followed shows: newest episode first where that is known, else by name.
    var followed: [PodcastShow] {
        lock.lock(); defer { lock.unlock() }
        return shows.sorted { a, b in
            let x = latest[a.id] ?? 0, y = latest[b.id] ?? 0
            return x != y ? x > y : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    func isFollowing(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return shows.contains { $0.id == id } }

    // MARK: writing

    @discardableResult
    func remember(_ ep: PodcastEpisode, of show: PodcastShow, artwork: String? = nil, feed: String? = nil) -> String {
        let k = PodcastPath.key(showID: show.id, episodeID: ep.id)
        lock.lock()
        let old = episodes[k]
        var e = old ?? ShelfEpisode(key: k, audio: ep.audioURL)
        if old == nil { e.type = PodcastPath.type(mime: ep.type, address: ep.audioURL); e.touched = Date().timeIntervalSince1970 }
        e.guid = ep.id; e.title = ep.title; e.show = show.name; e.showID = show.id; e.audio = ep.audioURL
        e.artwork = ep.image ?? artwork ?? show.artwork ?? e.artwork
        e.feed = feed ?? show.feedURL ?? e.feed
        e.date = ep.date ?? e.date; e.duration = ep.duration ?? e.duration; e.size = ep.bytes ?? e.size
        episodes[k] = e
        lock.unlock()
        if e != old { save(notify: true) }
        return e.path
    }

    func follow(_ show: PodcastShow) {
        lock.lock(); shows.removeAll { $0.id == show.id }; shows.append(show); lock.unlock()
        save(notify: true)
    }

    func unfollow(_ id: String) {
        lock.lock(); shows.removeAll { $0.id == id }; lock.unlock()
        save(notify: true)
    }

    func noteLatest(_ showID: String, _ date: Date) {
        lock.lock()
        let new = latest[showID] != date.timeIntervalSince1970
        latest[showID] = date.timeIntervalSince1970
        lock.unlock()
        if new { save(notify: false) }
    }

    private func edit(_ path: String, notify: Bool, _ change: (inout ShelfEpisode) -> Void) {
        guard let k = PodcastPath.key(of: path) else { return }
        lock.lock()
        guard var e = episodes[k] else { lock.unlock(); return }
        let old = e
        change(&e)
        episodes[k] = e
        lock.unlock()
        if e != old { save(notify: notify) }
    }

    func setPlayed(_ path: String, _ played: Bool) { edit(path, notify: true) { $0.played = played; $0.position = 0 } }
    func setExplicit(_ path: String, _ on: Bool) { edit(path, notify: true) { $0.explicit = on; if on { $0.touched = Date().timeIntervalSince1970 } } }
    func touch(_ path: String) { edit(path, notify: true) { $0.touched = Date().timeIntervalSince1970 } }

    // MARK: where it was left

    /// Not in the first 30 seconds or the last 60, where it starts over; reaching the last 60 counts as played.
    static func resumeRule(position: Double, duration: Double) -> (position: Double, played: Bool) {
        if duration > 0 && position >= 30 && position > duration - 60 { return (0, true) }
        return (position >= 30 ? position : 0, false)
    }

    func resumePoint(_ path: String) -> Double { episode(path)?.position ?? 0 }

    func note(_ path: String, position: Double, duration: Double) {
        let r = Self.resumeRule(position: position, duration: duration)
        let had = episode(path)
        // only a change of state redraws the pages
        let visible = had.map { ($0.position > 0) != (r.position > 0) || (r.played && !$0.played) } ?? false
        edit(path, notify: visible) { e in
            e.position = r.position
            if r.played { e.played = true }
            if duration > 0 && e.duration == nil { e.duration = duration }
        }
    }

    /// Forgets episodes nothing refers to: not in `keep`, not downloaded on request, not half heard, and not among the 300 used last.
    func prune(keeping keep: Set<String>, recent: Int = 300, onDisk: (ShelfEpisode) -> Bool = { _ in false }) {
        let all = allEpisodes
        let newest = Set(all.sorted { $0.touched > $1.touched }.prefix(recent).map(\.key))
        let kept = Set(keep.compactMap { PodcastPath.key(of: $0) })
        let drop = all.filter { !newest.contains($0.key) && !kept.contains($0.key) && !$0.explicit && $0.position == 0 && !onDisk($0) }
        guard !drop.isEmpty else { return }
        lock.lock(); for e in drop { episodes[e.key] = nil }; lock.unlock()
        save(notify: true)
    }

    // MARK: saving

    private func save(notify: Bool) {
        lock.lock()
        let first = !dirty
        dirty = true
        let tell = changed
        lock.unlock()
        if first, file != nil { writer.asyncAfter(deadline: .now() + 0.5) { [self] in write() } }
        if notify { tell?() }
    }

    private func write() {
        lock.lock()
        guard dirty else { lock.unlock(); return }
        dirty = false
        let snapshot = ShelfFile(shows: shows, episodes: Array(episodes.values), latest: latest)
        lock.unlock()
        guard let file, let d = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: file, options: .atomic)
    }

    /// Writes now (quitting, tests).
    func flush() { writer.sync { write() } }
}
