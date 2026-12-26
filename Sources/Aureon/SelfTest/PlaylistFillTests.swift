import Foundation
#if canImport(CoreData)
import SQLite3
#endif

private final class FakeFillNet: FillNetwork {
    var online = true, paused = false
    var asked: [String] = [], fetched: [FillFile] = [], dropped: [Int] = []
    var list: [FillTransfer] = []
    var banned: Set<String> = []
    var reply: (String) -> [FillFile] = { _ in [] }
    func ask(_ query: String) -> Int { asked.append(query); return asked.count }
    func answers(_ search: Int) -> [FillFile] { reply(asked[search - 1]) }
    func fetch(_ file: FillFile) -> (id: Int, fresh: Bool, dest: String) {
        fetched.append(file)
        let id = fetched.count
        list.append(FillTransfer(id: id, user: file.user, size: file.size, done: 0, state: .active))
        return (id, true, "/dl/\(id).flac")
    }
    func transfers() -> [FillTransfer] { list }
    func drop(_ id: Int) { dropped.append(id); list.removeAll { $0.id == id } }
    func blocked(_ user: String) -> Bool { banned.contains(user) }
}

private final class FakeFillLibrary: FillLibrary {
    var stored: [String: Data] = [:]
    var lists: [String: [String]] = [:]
    var library: Set<String> = []
    var disk: [String: UInt64] = [:]
    var rescans: [String] = []
    func fills() -> [String: PlaylistFill] { stored.compactMapValues { try? JSONDecoder().decode(PlaylistFill.self, from: $0) } }
    func save(_ fill: PlaylistFill?, playlist: String) { stored[playlist] = fill.flatMap { try? JSONEncoder().encode($0) } }
    func known(_ path: String) -> String? { library.contains(path) ? path : nil }
    func size(_ path: String) -> UInt64? { disk[path] }
    func paths(playlist: String) -> [String] { lists[playlist] ?? [] }
    func insert(_ path: String, playlist: String, at: Int) { lists[playlist, default: []].insert(path, at: min(at, lists[playlist]?.count ?? 0)) }
    func arrived(_ path: String) { rescans.append(path) }
}

private final class FillClock { var time = Date(timeIntervalSince1970: 1_000_000) }

private func offer(_ user: String, _ name: String, ext: String = "flac", bitrate: Int? = nil, seconds: Int? = 200, bits: Int? = 16, size: UInt64 = 1000, free: Bool = true, speed: Int = 0, queue: Int = 0) -> FillFile {
    FillFile(user: user, path: "Music\\\(name).\(ext)", size: size, ext: ext, bitrate: bitrate, duration: seconds, sampleRate: 44_100, bitDepth: ext == "flac" ? bits : nil, free: free, speed: speed, queue: queue)
}

private func wanted(_ title: String, _ artist: String, album: String = "", seconds: Double? = 200) -> FillSong {
    FillSong(title: title, artist: artist, album: album, seconds: seconds, at: 0)
}

private func fillRules() {
    expect(FillRules.queries(wanted("Don't Go (feat. X) - Remastered 2011", "A, B")) == ["A Dont Go", "Dont Go"], "\(FillRules.queries(wanted("Don't Go (feat. X) - Remastered 2011", "A, B")))")
    expect(FillRules.queries(wanted("So What (Live)", "Miles")).first == "Miles So What live", "a wanted version stays in the query")

    let song = wanted("Karma Police", "Radiohead")
    let base = "Radiohead\\OK\\06 Karma Police"
    let good = [offer("mp3", base, ext: "mp3", bitrate: 320), offer("cd", base), offer("hires", base, bits: 24), offer("v0", base, ext: "mp3", bitrate: 256)]
    let order = FillRules.rank(good, for: song).map(\.user)
    expect(order == ["hires", "cd", "mp3", "v0"], "lossless, then higher, then 320: \(order)")
    let bad = [offer("low", base, ext: "mp3", bitrate: 192), offer("other", "Muse\\06 Karma Police"), offer("half", "Radiohead\\Karma"), offer("live", base + " (Live)"),
               offer("remix", base + " (X Remix)"), offer("kar", base + " karaoke"), offer("inst", base + " instrumental"), offer("cov", base + " cover"),
               offer("ac", base + " acoustic"), offer("sped", base + " sped up"), offer("slow", base + " slowed"), offer("long", base, seconds: 240),
               offer("folder", "Radiohead\\Live at Pompeii\\Karma Police")]
    expect(FillRules.rank(bad, for: song).isEmpty, "\(FillRules.rank(bad, for: song).map(\.user))")
    let near = [offer("eight", base, seconds: 208)]
    expect(FillRules.rank(near, for: song).count == 1, "10 s when nothing is within 5")
    expect(FillRules.rank(near + [offer("two", base, seconds: 202)], for: song).map(\.user) == ["two"], "5 s first")
    expect(FillRules.rank([offer("u", base, seconds: nil)], for: song).count == 1, "unknown length passes")
    expect(FillRules.rank(good, for: song, blocked: { $0 == "hires" }).first?.user == "cd", "blocked skipped")
    let live = wanted("Karma Police (Live)", "Radiohead")
    expect(FillRules.rank([offer("studio", base), offer("live", base + " (Live)")], for: live).map(\.user) == ["live"], "a wanted live version")
    expect(FillRules.rank([offer("u", "Little Mix\\Live and Let Die", seconds: nil)], for: wanted("Live and Let Die", "Little Mix")).count == 1, "words of the name are no version")
    expect(FillRules.rank([offer("a", base, free: false, speed: 9), offer("b", base, speed: 1, queue: 5), offer("c", base, speed: 2, queue: 9), offer("d", base, speed: 2, queue: 1)], for: song).map(\.user) == ["d", "c", "b", "a"], "slot, speed, queue")
}

private struct FillBench {
    let net = FakeFillNet(), lib = FakeFillLibrary(), clock = FillClock()
    let filler: PlaylistFiller
    init(_ songs: [(String, String?)] = [("One", nil)], on: Bool = true) {
        let fill = PlaylistFill.make(songs.map { (ImportedSong(title: $0.0, artist: "Band"), $0.1, $0.1 == nil) }, on: on)
        lib.lists["p"] = songs.compactMap(\.1)
        let l = lib, n = net, c = clock
        l.save(fill, playlist: "p")
        filler = PlaylistFiller(library: l, network: { n }, now: { c.time })
        net.reply = { q in (1...6).map { offer("user\($0)", "Band\\" + q.replacingOccurrences(of: "Band ", with: ""), size: 1000, speed: 100 - $0) } }
    }
    func run(_ seconds: Int) { for _ in 0..<seconds { clock.time += 1; filler.tick() } }
}

private func fillArrives() {
    let b = FillBench([("Zero", "/m/0"), ("One", nil), ("Two", "/m/2"), ("Three", nil)])
    expect(b.filler.fills["p"]?.line == "2 of 4 ready, 2 on their way", b.filler.fills["p"]?.line ?? "")
    b.run(60)
    expect(b.net.fetched.map(\.user) == ["user1", "user2"], "one per user: \(b.net.fetched.map(\.user))")
    b.lib.lists["p"] = ["/m/2", "/m/0"]                               // the person reorders meanwhile
    b.lib.disk["/dl/1.flac"] = 1000
    b.net.list[0].state = .finished
    b.run(2)
    expect(b.lib.rescans == ["/dl/1.flac"], "the library is asked to read it, once: \(b.lib.rescans)")
    b.lib.library.insert("/dl/1.flac")
    b.run(1)
    expect(b.lib.lists["p"] == ["/m/2", "/m/0", "/dl/1.flac"], "after the nearest earlier song: \(b.lib.lists["p"] ?? [])")
    b.filler.found([FillSong(title: "Three", artist: "Band", at: 3).key: "/m/3"])
    b.lib.library.insert("/m/3")
    b.run(1)
    expect(b.lib.lists["p"] == ["/m/2", "/m/3", "/m/0", "/dl/1.flac"], "added by hand: \(b.lib.lists["p"] ?? [])")
    expect(b.lib.stored.isEmpty, "nothing left to wait for")
    expect(b.filler.placed["p"]?[FillSong(title: "One", artist: "Band", at: 1).key] == "/dl/1.flac", "what arrived is remembered for the page")
    expect(PlaylistFill.slot(["/a", nil, "/c"], at: 1, current: ["/c"]) == 0, "no earlier neighbour left")
}

private func fillRetries() {
    let b = FillBench()
    b.run(20)
    expect(b.net.fetched.map(\.user) == ["user1"], "best first")
    b.run(60)
    b.net.list[0].done = 10
    b.run(60)
    expect(b.net.dropped.isEmpty, "bytes reset the 90 s")
    b.net.paused = true
    b.run(300)
    expect(b.net.dropped.isEmpty, "no stall while paused")
    b.net.paused = false
    b.run(95)
    expect(b.net.dropped == [1] && b.net.fetched.map(\.user) == ["user1", "user2"], "\(b.net.fetched.map(\.user))")
    b.net.list[0].state = .failed
    b.run(2)
    b.run(200)
    expect(b.net.fetched.map(\.user) == ["user1", "user2", "user3", "user4"], "four tries: \(b.net.fetched.map(\.user))")
    expect(b.filler.fills["p"]?.lost == 1, "then not found")
    b.filler.retry(playlist: "p", at: 0)
    b.run(20)
    expect(b.net.fetched.count == 5 && b.filler.fills["p"]?.lost == 0, "try again")

    let none = FillBench()
    none.net.reply = { _ in [] }
    none.run(60)
    expect(none.net.asked == ["Band One", "One"] && none.filler.fills["p"]?.lost == 1, "two queries, then not found: \(none.net.asked)")
}

private func fillPoliteness() {
    let many = FillBench((0..<80).map { ("Song \($0)", String?.none) })
    many.net.reply = { _ in [] }
    many.run(219)
    expect(many.net.asked.count <= PlaylistFiller.searchLimit, "\(many.net.asked.count) searches in 220 s")

    let b = FillBench((0..<10).map { ("Song \($0)", String?.none) })
    var n = 0
    b.net.reply = { q in n += 1; return [offer("peer\(n)", "Band\\" + q.replacingOccurrences(of: "Band ", with: ""))] }
    b.run(80)
    expect(b.net.fetched.count == 3, "three at once: \(b.net.fetched.count)")

    let own = FillBench((0..<10).map { ("Song \($0)", String?.none) })
    own.net.list = (90...92).map { FillTransfer(id: $0, user: "x\($0)", size: 5, done: 1, state: .moving) }
    own.run(100)
    expect(own.net.fetched.isEmpty, "the person's running downloads come first")

    let held = FillBench()
    held.net.paused = true
    held.run(50)
    expect(held.net.asked.isEmpty, "nothing while paused")
}

private func fillPersists() {
    let off = FillBench([("One", nil), ("One", nil)], on: false)
    off.run(50)
    expect(off.net.asked.isEmpty && off.filler.fills["p"]?.songs.count == 1, "import only asks nothing; duplicates once")
    off.filler.setOn(true, playlist: "p")
    off.net.online = false
    off.run(50)
    expect(off.net.asked.isEmpty, "waits for a connection")
    off.net.online = true
    off.run(20)
    expect(off.net.fetched.count == 1, "resumes")

    // a restart: a new queue over the same stored state, with the download still in Transfers
    let l = off.lib, n = off.net, c = off.clock
    let again = PlaylistFiller(library: l, network: { n }, now: { c.time })
    expect(again.fills["p"]?.songs.first?.transfer == 1, "the running download is remembered")
    for _ in 0..<30 { c.time += 1; again.tick() }
    expect(n.fetched.count == 1, "not fetched twice")

    l.stored["p"] = nil                                               // the playlist is deleted
    again.tick()
    expect(n.dropped == [1], "a download with no bytes yet goes with it")

    var file = wanted("One", "Band")
    file.format = "FLAC"; file.depth = 24; file.rate = 96_000
    expect(file.quality == "FLAC 24/96", file.quality ?? "")
    file.depth = nil; file.format = "MP3"; file.bitrate = 320
    expect(file.quality == "MP3 320", file.quality ?? "")
    let old = try? JSONDecoder().decode(FillSong.self, from: Data(#"{"title":"T","artist":"A","album":"","at":0,"own":false,"tried":[],"failed":false}"#.utf8))
    expect(old != nil && old?.quality == nil, "data stored before still reads")

    #if canImport(CoreData)
    guard let store = try? LibraryStore(url: nil), let p = store.createPlaylist(name: "x") else { expect(false, "store"); return }
    store.setPlaylistFill(id: p.id, Data("a".utf8))
    expect(store.playlistFills() == [p.id: Data("a".utf8)], "kept on the playlist")
    store.deletePlaylist(id: p.id)
    expect(store.playlistFills().isEmpty, "and gone with it")

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aureon-fill-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("Library.sqlite")
    do {
        guard let disk = try? LibraryStore(url: url), let made = disk.createPlaylist(name: "Kept") else { expect(false, "store on disk"); return }
        disk.setPlaylistFill(id: made.id, Data("b".utf8))
    }
    guard let again = try? LibraryStore(url: url), let kept = again.playlists().first else { expect(false, "reopened"); return }
    expect(again.playlistFills() == [kept.id: Data("b".utf8)], "still waiting after a restart")
    var db: OpaquePointer?, q: OpaquePointer?, columns = Set<String>()
    if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK {
        sqlite3_prepare_v2(db, "SELECT name FROM pragma_table_info('ZPLAYLIST')", -1, &q, nil)
        while sqlite3_step(q) == SQLITE_ROW { if let c = sqlite3_column_text(q, 0) { columns.insert(String(cString: c)) } }
        sqlite3_finalize(q)
    }
    sqlite3_close(db)
    expect(columns == ["Z_PK", "Z_ENT", "Z_OPT", "ZUID", "ZNAME", "ZCREATEDAT", "ZUPDATEDAT"], "the table is the one 1.0 reads: \(columns.sorted())")
    #endif
}

func playlistFillTests() -> [(String, TestFn)] {
    [("import.fill.rules", fillRules), ("import.fill.arrives", fillArrives), ("import.fill.retries", fillRetries), ("import.fill.polite", fillPoliteness), ("import.fill.persists", fillPersists)]
}
