import Foundation

// The songs an imported playlist still lacks: which network file is good enough, and the queue that fetches them politely.
// Nothing here touches the network or the database; both are handed in.

/// One song still to come.
struct FillSong: Codable, Equatable {
    var title: String
    var artist = ""
    var album = ""
    var seconds: Double? = nil
    /// Its place in the imported list.
    var at: Int
    var transfer: Int? = nil
    var size: UInt64? = nil
    /// Where the running download will land.
    var dest: String? = nil
    /// Downloaded or found, not yet in the playlist.
    var file: String? = nil
    /// The download was already in Transfers before this asked for it, so it is never cancelled from here.
    var own = false
    var tried: [String] = []
    var failed = false
    /// What the chosen file is, for the page to say. Absent in data stored before.
    var format: String? = nil
    var depth: Int? = nil
    var rate: Int? = nil
    var bitrate: Int? = nil

    /// "FLAC 24/96", or "MP3 320".
    var quality: String? {
        guard let format else { return nil }
        if let depth, let rate {
            return "\(format) \(depth)/" + (rate % 1000 == 0 ? "\(rate / 1000)" : String(format: "%.1f", Double(rate) / 1000))
        }
        return bitrate.map { "\(format) \($0)" } ?? format
    }

    /// The same song twice, in one playlist or two, is fetched once.
    var key: String {
        let t = PlaylistImport.title(title)
        return t.key + "|" + t.version.sorted().joined(separator: " ") + "|" + (PlaylistImport.artists(artist).first ?? "")
    }
}

struct PlaylistFill: Codable, Equatable {
    /// One per imported song: the file that stands there, once there is one.
    var lines: [String?]
    var songs: [FillSong]
    /// Songs the playlist should end up with.
    var total: Int
    var on: Bool

    var ready: Int { total - songs.count }
    var lost: Int { songs.filter(\.failed).count }
    var line: String {
        var out = "\(ready) of \(total) ready"
        let coming = songs.count - lost
        if coming > 0 { out += ", \(coming) \(on ? "on their way" : "missing")" }
        if lost > 0 { out += ", \(lost) not found" }
        return out
    }

    /// From the lines of a match; a song listed twice is wanted once.
    static func make(_ lines: [(song: ImportedSong, path: String?, missing: Bool)], on: Bool) -> PlaylistFill {
        var songs: [FillSong] = [], keys = Set<String>(), paths = Set<String>()
        for (i, l) in lines.enumerated() {
            if let p = l.path { paths.insert(p); continue }
            guard l.missing else { continue }
            let s = FillSong(title: l.song.title, artist: l.song.artist, album: l.song.album, seconds: l.song.seconds, at: i)
            if keys.insert(s.key).inserted { songs.append(s) }
        }
        return PlaylistFill(lines: lines.map(\.path), songs: songs, total: paths.count + songs.count, on: on)
    }

    /// Where a song that arrived goes: after the nearest earlier song of the import that is still in the playlist.
    static func slot(_ lines: [String?], at: Int, current: [String]) -> Int {
        for p in lines.prefix(max(0, at)).reversed() {
            if let p, let i = current.firstIndex(of: p) { return i + 1 }
        }
        return 0
    }
}

/// One file one user offers.
struct FillFile: Equatable {
    var user: String
    var path: String
    var size: UInt64
    var ext: String
    var bitrate: Int? = nil
    var duration: Int? = nil
    var sampleRate: Int? = nil
    var bitDepth: Int? = nil
    var free = true
    var speed = 0
    var queue = 0
}

enum FillRules {
    private static let lossy: Set<String> = ["mp3", "m4a", "aac", "ogg", "opus", "wma"]
    private static let lossless: Set<String> = ["flac", "alac", "wav", "aiff", "aif", "dsf", "dff", "ape", "wv"]
    /// Words that make a file a different recording.
    private static let versions = ["live", "unplugged", "remix", "rmx", "karaoke", "instrumental", "cover", "acoustic", "sped", "slowed", "nightcore", "demo", "acapella"]

    /// The title without brackets, guest list and remaster notes.
    static func plainTitle(_ s: String) -> String {
        var t = s
        for p in [#"\s+[-–—]\s[^-–—]*(?i:remaster|version|edit|mono|stereo|live|remix)[^-–—]*$"#, #"\s*[\(\[][^\)\]]*[\)\]]"#, #"\s+(?i:feat\.|ft\.|featuring)\s.*$"#] {
            let cut = t.replacingOccurrences(of: p, with: "", options: .regularExpression)
            if !cut.trimmingCharacters(in: .whitespaces).isEmpty { t = cut }
        }
        return t
    }

    /// The version words the wanted song carries itself.
    private static func asked(_ song: FillSong) -> Set<String> {
        var out = Set<String>()
        for v in PlaylistImport.title(song.title).version { out.formUnion(PlaylistImport.words(v).filter(versions.contains)) }
        if PlaylistImport.liveAlbum(song.album) { out.insert("live") }
        return out
    }

    /// Artist and title first, then the title alone.
    static func queries(_ song: FillSong) -> [String] {
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "").split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
        let artist = song.artist.split(whereSeparator: { $0 == "," || $0 == ";" }).first.map(String.init) ?? ""
        let title = clean(([plainTitle(song.title)] + asked(song).sorted()).joined(separator: " "))
        var out: [String] = []
        for q in [clean(artist + " " + title), title] where !q.isEmpty && !out.contains(q) { out.append(q) }
        return out
    }

    private static func isLossless(_ f: FillFile) -> Bool {
        let e = f.ext.lowercased()
        return lossless.contains(e) || (e == "m4a" && f.bitDepth != nil)
    }

    private static func quality(_ f: FillFile) -> Int {
        guard isLossless(f) else { return f.bitrate == 320 ? 1_000 : min(f.bitrate ?? 0, 999) }
        let dsd = f.ext.lowercased() == "dsf" || f.ext.lowercased() == "dff"
        return 10_000_000_000 + (dsd ? 24 : f.bitDepth ?? 16) * 10_000_000 + (f.sampleRate ?? 44_100)
    }

    private static func better(_ a: FillFile, _ b: FillFile) -> Bool {
        let qa = quality(a), qb = quality(b)
        if qa != qb { return qa > qb }
        if a.free != b.free { return a.free }
        if a.speed != b.speed { return a.speed > b.speed }
        if a.queue != b.queue { return a.queue < b.queue }
        return (a.user, a.path) < (b.user, b.path)
    }

    /// The files that are this song, best first, one per user.
    static func rank(_ files: [FillFile], for song: FillSong, blocked: (String) -> Bool = { _ in false }) -> [FillFile] {
        let title = PlaylistImport.words(plainTitle(song.title))
        let artists = PlaylistImport.artists(song.artist)
        let wanted = asked(song), allowed = wanted.union(title).union(PlaylistImport.words(song.artist))
        guard !title.isEmpty else { return [] }

        func isSong(_ f: FillFile) -> Bool {
            let e = f.ext.lowercased()
            guard isLossless(f) || (lossy.contains(e) && (f.bitrate ?? 0) >= 256) else { return false }
            let parts = f.path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).map(String.init)
            guard let file = parts.last else { return false }
            let name = PlaylistImport.words((file as NSString).deletingPathExtension)
            guard Set(title).isSubset(of: name) else { return false }
            // the artist may stand in the file name or in any folder, as whole words
            if !artists.isEmpty {
                let found = (parts.dropLast().map { PlaylistImport.words($0) } + [name]).contains { w in
                    w.indices.contains { i in
                        var joined = ""
                        for x in w[i...] { joined += x; if artists.contains(joined) { return true } }
                        return false
                    }
                }
                guard found else { return false }
            }
            var said = Set(name)
            if parts.count > 1 { said.formUnion(PlaylistImport.words(parts[parts.count - 2])) }
            if wanted.contains("live") && said.contains("unplugged") { said.insert("live") }
            if wanted.contains("remix") && said.contains("rmx") { said.insert("remix") }
            return wanted.isSubset(of: said) && !versions.contains { said.contains($0) && !allowed.contains($0) }
        }

        let same = files.filter { !blocked($0.user) && isSong($0) }
        func within(_ limit: Double) -> [FillFile] {
            guard let s = song.seconds, s > 0 else { return same }
            return same.filter { f in f.duration.map { abs(Double($0) - s) <= limit } ?? true }
        }
        var found = within(5)
        if found.isEmpty { found = within(10) }
        var users = Set<String>()
        return found.sorted(by: better).filter { users.insert($0.user).inserted }
    }
}

struct FillTransfer {
    enum State { case active, moving, failed, cancelled, finished }
    var id: Int
    var user: String
    var size: UInt64
    var done: UInt64
    var state: State
}

protocol FillNetwork: AnyObject {
    var online: Bool { get }
    /// Transfers are held back: paused by hand, or for music that is streaming.
    var paused: Bool { get }
    /// A search of its own; the Search page does not see it.
    func ask(_ query: String) -> Int
    /// What came in for it. The search is closed by this.
    func answers(_ search: Int) -> [FillFile]
    /// `fresh` is false when Transfers already had this file.
    func fetch(_ file: FillFile) -> (id: Int, fresh: Bool, dest: String)
    func transfers() -> [FillTransfer]
    func drop(_ id: Int)
    func blocked(_ user: String) -> Bool
}

protocol FillLibrary: AnyObject {
    func fills() -> [String: PlaylistFill]
    func save(_ fill: PlaylistFill?, playlist: String)
    /// The path the library knows this file by.
    func known(_ path: String) -> String?
    /// The size of a file on disk, nil when there is none.
    func size(_ path: String) -> UInt64?
    func paths(playlist: String) -> [String]
    func insert(_ path: String, playlist: String, at: Int)
    /// A download is on disk and the library has not read it.
    func arrived(_ path: String)
}

final class PlaylistFiller {
    static let window: TimeInterval = 12, stall: TimeInterval = 90, searchSpan: TimeInterval = 220
    static let searchLimit = 30, atOnce = 3, tries = 4

    private let library: FillLibrary
    private let network: () -> FillNetwork?
    private let now: () -> Date
    private(set) var fills: [String: PlaylistFill] = [:]
    /// Songs that reached their playlist in this run: playlist, then song key, to the file.
    private(set) var placed: [String: [String: String]] = [:]
    private var search: (key: String, id: Int, step: Int, until: Date)?
    private var step: [String: Int] = [:]
    private var files: [String: [FillFile]] = [:]
    private var sent: [Date] = []
    private var progress: [Int: (done: UInt64, since: Date)] = [:]
    private var percent: [Int: Int] = [:]
    /// Downloads started here and the playlists waiting for them.
    private var started: [Int: Set<String>] = [:]
    private var announced = Set<String>()

    init(library: FillLibrary, network: @escaping () -> FillNetwork?, now: @escaping () -> Date = Date.init) {
        self.library = library; self.network = network; self.now = now
        fills = library.fills()
    }

    var searching: String? { search?.key }
    func percent(_ song: FillSong) -> Int { song.transfer.flatMap { percent[$0] } ?? 0 }

    func add(_ fill: PlaylistFill, playlist: String) {
        library.save(fill.songs.isEmpty ? nil : fill, playlist: playlist)
        fills = library.fills()
    }

    func setOn(_ on: Bool, playlist: String? = nil) {
        edit { id, f in if playlist == nil || playlist == id { f.on = on } }
    }

    func retry(playlist: String, at: Int) {
        edit { id, f in
            guard id == playlist, let i = f.songs.firstIndex(where: { $0.at == at }) else { return }
            f.songs[i].failed = false; f.songs[i].tried = []; f.on = true
            step[f.songs[i].key] = nil; files[f.songs[i].key] = nil
        }
    }

    /// Songs that turned up in the library some other way, by their key.
    func found(_ matches: [String: String]) {
        edit { _, f in
            for i in f.songs.indices {
                guard f.songs[i].file == nil, let path = matches[f.songs[i].key] else { continue }
                if let t = f.songs[i].transfer, !f.songs[i].own, progress[t]?.done ?? 0 == 0 { network()?.drop(t); f.songs[i].transfer = nil }
                f.songs[i].file = path
            }
        }
    }

    /// A download finished at this path (the client may have numbered the name).
    func finished(transfer: Int, path: String) {
        edit { _, f in
            for i in f.songs.indices where f.songs[i].transfer == transfer { f.songs[i].file = path; f.songs[i].transfer = nil }
        }
    }

    private func edit(_ change: (String, inout PlaylistFill) -> Void) {
        let old = library.fills()
        var new = old
        for id in old.keys.sorted() { change(id, &new[id]!) }
        for (id, f) in new where f != old[id] { library.save(f.songs.isEmpty ? nil : f, playlist: id) }
        fills = new.filter { !$0.value.songs.isEmpty }
    }

    func tick() {
        place()
        let net = network()
        dropOrphans(net)
        guard let net, net.online else { search = nil; progress = [:]; return }
        follow(net)
        guard !net.paused else { return }
        take(net)
        start(net)
        ask(net)
    }

    /// Puts what has reached the library into its playlists.
    private func place() {
        // one arrival serves every playlist that waits for the same song
        var arrived: [String: String] = [:], done: [String: [String: String]] = [:]
        for f in library.fills().values { for s in f.songs { if let p = s.file, let k = library.known(p) { arrived[s.key] = k } } }
        edit { id, f in
            var i = 0
            while i < f.songs.count {
                let s = f.songs[i]
                if let path = arrived[s.key] {
                    let current = library.paths(playlist: id)
                    if !current.contains(path) { library.insert(path, playlist: id, at: PlaylistFill.slot(f.lines, at: s.at, current: current)) }
                    if f.lines.indices.contains(s.at) { f.lines[s.at] = path }
                    f.songs.remove(at: i)
                    done[id, default: [:]][s.key] = path
                    continue
                }
                if let p = s.file {
                    if library.size(p) == nil { f.songs[i].file = nil }
                    else if announced.insert(p).inserted { library.arrived(p) }
                }
                i += 1
            }
        }
        for (id, songs) in done { placed[id, default: [:]].merge(songs) { _, new in new } }
    }

    private func dropOrphans(_ net: FillNetwork?) {
        let alive = library.fills()
        for (id, f) in alive { for s in f.songs { if let t = s.transfer, !s.own { started[t, default: []].insert(id) } } }
        guard let net else { return }
        let gone = started.filter { $0.value.allSatisfy { alive[$0] == nil } }.map(\.key)
        guard !gone.isEmpty else { return }
        for t in net.transfers() where gone.contains(t.id) && t.done == 0 { net.drop(t.id) }
        for t in gone { started[t] = nil }
    }

    private func follow(_ net: FillNetwork) {
        let list = Dictionary(net.transfers().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let time = now(), paused = net.paused
        edit { _, f in
            for i in f.songs.indices {
                let s = f.songs[i]
                guard let id = s.transfer else { continue }
                // numbers start again after a restart, so the size has to agree
                let t = list[id].flatMap { s.size == nil || $0.size == s.size ? $0 : nil }
                func letGo() { f.songs[i].transfer = nil; progress[id] = nil }
                guard let t, t.state != .finished else {
                    if let d = s.dest, library.size(d) == s.size { f.songs[i].file = d }
                    letGo(); continue
                }
                percent[id] = t.size == 0 ? 0 : Int(min(1, Double(t.done) / Double(t.size)) * 100)
                if t.state == .cancelled { f.songs[i].failed = true; letGo(); continue }
                let seen = progress[id]
                if seen == nil || paused || t.done != seen!.done { progress[id] = (t.done, time) }
                if t.state == .failed || (!paused && time.timeIntervalSince(progress[id]!.since) >= Self.stall) {
                    if !s.own { net.drop(id); started[id] = nil }
                    if !f.songs[i].tried.contains(t.user) { f.songs[i].tried.append(t.user) }
                    letGo()
                }
            }
        }
    }

    private func take(_ net: FillNetwork) {
        guard let s = search, now() >= s.until else { return }
        search = nil
        let answers = net.answers(s.id)
        guard let song = fills.values.flatMap(\.songs).first(where: { $0.key == s.key }) else { return }
        let ranked = FillRules.rank(answers, for: song, blocked: net.blocked)
        if !ranked.isEmpty { files[s.key] = ranked; return }
        if s.step + 1 < FillRules.queries(song).count { step[s.key] = s.step + 1; return }
        edit { _, f in for i in f.songs.indices where f.songs[i].key == s.key { f.songs[i].failed = true } }
    }

    /// Songs waiting for a search or a download slot, playlist by playlist in list order.
    private var queue: [(playlist: String, song: FillSong)] {
        let busy = Set(fills.values.flatMap(\.songs).filter { $0.transfer != nil || $0.file != nil }.map(\.key))
        var seen = busy
        return fills.keys.sorted().flatMap { id -> [(String, FillSong)] in
            let f = fills[id]!
            return f.on ? f.songs.filter { !$0.failed && seen.insert($0.key).inserted }.map { (id, $0) } : []
        }
    }

    private func start(_ net: FillNetwork) {
        let list = net.transfers()
        let ours = Set(fills.values.flatMap(\.songs).compactMap(\.transfer))
        // the person's own downloads count while they move; one waiting in a queue does not hold these back
        var running = ours.count + list.filter { $0.state == .moving && !ours.contains($0.id) }.count
        var users = Set(list.filter { $0.state == .moving || ($0.state == .active && ours.contains($0.id)) }.map(\.user))
        for (playlist, song) in queue {
            guard running < Self.atOnce else { return }
            guard let ranked = files[song.key] else { continue }
            let left = ranked.filter { !song.tried.contains($0.user) && !net.blocked($0.user) }
            if song.tried.count >= Self.tries || left.isEmpty {
                edit { id, f in for i in f.songs.indices where id == playlist && f.songs[i].at == song.at { f.songs[i].failed = true } }
                continue
            }
            guard let file = left.first(where: { !users.contains($0.user) }) else { continue }
            let got = net.fetch(file)
            edit { id, f in
                for i in f.songs.indices where id == playlist && f.songs[i].at == song.at {
                    f.songs[i].transfer = got.id; f.songs[i].size = file.size; f.songs[i].dest = got.dest; f.songs[i].own = !got.fresh
                    f.songs[i].format = file.ext.uppercased(); f.songs[i].depth = file.bitDepth; f.songs[i].rate = file.sampleRate; f.songs[i].bitrate = file.bitrate
                    f.songs[i].tried.append(file.user)
                }
            }
            if got.fresh { started[got.id, default: []].insert(playlist) }
            progress[got.id] = (0, now()); percent[got.id] = 0
            users.insert(file.user); running += 1
        }
    }

    private func ask(_ net: FillNetwork) {
        sent.removeAll { now().timeIntervalSince($0) >= Self.searchSpan }
        guard search == nil, sent.count < Self.searchLimit else { return }
        let waiting = queue.map(\.song)
        // answers go stale, so no searching far ahead of the downloads
        guard waiting.filter({ files[$0.key] != nil }).count < Self.atOnce, let song = waiting.first(where: { files[$0.key] == nil }) else { return }
        let queries = FillRules.queries(song)
        let n = step[song.key] ?? 0
        guard n < queries.count else {
            edit { _, f in for i in f.songs.indices where f.songs[i].key == song.key { f.songs[i].failed = true } }
            return
        }
        sent.append(now())
        search = (song.key, net.ask(queries[n]), n, now().addingTimeInterval(Self.window))
    }
}
