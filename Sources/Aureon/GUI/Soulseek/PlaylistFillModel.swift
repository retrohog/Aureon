import SwiftUI
import SlskCore

// Joins the fill queue (Library/PlaylistFill.swift) to the library and the Soulseek client, and says how far it is.

/// The library side. Playlists keep their waiting songs themselves.
final class FillStoreAdapter: FillLibrary {
    let store: LibraryStore
    var onArrived: (String) -> Void = { _ in }
    init(_ store: LibraryStore) { self.store = store }

    func fills() -> [String: PlaylistFill] { store.playlistFills().compactMapValues { try? JSONDecoder().decode(PlaylistFill.self, from: $0) } }
    func save(_ fill: PlaylistFill?, playlist: String) { store.setPlaylistFill(id: playlist, fill.flatMap { try? JSONEncoder().encode($0) }) }
    func known(_ path: String) -> String? {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let hits = store.tracks(paths: [path, real])
        return hits[path] != nil ? path : (hits[real] != nil ? real : nil)
    }
    func size(_ path: String) -> UInt64? { (try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? UInt64 }
    func paths(playlist: String) -> [String] { store.playlistTracks(id: playlist).map(\.path) }
    func insert(_ path: String, playlist: String, at: Int) {
        guard store.addToPlaylist(id: playlist, paths: [path]) > 0 else { return }
        let end = store.playlistTracks(id: playlist).count - 1
        if at < end { store.movePlaylistEntries(id: playlist, from: IndexSet(integer: end), to: at) }
    }
    func arrived(_ path: String) { onArrived(path) }
}

@MainActor
private final class FillSlsk: FillNetwork {
    private var model: SoulseekModel { SoulseekModel.shared }
    private var client: SlskClient? { model.client }
    nonisolated var online: Bool { MainActor.assumeIsolated { client?.downloadList().online ?? false } }
    nonisolated var paused: Bool { MainActor.assumeIsolated { client?.downloadList().paused ?? false } }
    nonisolated func ask(_ query: String) -> Int { MainActor.assumeIsolated { Int(client?.ask(query) ?? 0) } }
    nonisolated func answers(_ search: Int) -> [FillFile] {
        MainActor.assumeIsolated {
            (client?.answers(UInt32(search)) ?? []).flatMap { r in
                r.files.map(SlskAudio.filled).map { f in
                    FillFile(user: r.user, path: f.path, size: f.size, ext: f.ext, bitrate: f.bitrate, duration: f.duration, sampleRate: f.sampleRate, bitDepth: f.bitDepth,
                             free: r.freeSlot, speed: Int(r.speed), queue: Int(r.queueLength))
                }
            }
        }
    }
    nonisolated func fetch(_ file: FillFile) -> (id: Int, fresh: Bool, dest: String) {
        MainActor.assumeIsolated {
            guard let c = client else { return (0, false, "") }
            let got = c.fetch(user: file.user, path: file.path, size: file.size)
            return (got.id, got.fresh, got.dest.path)
        }
    }
    nonisolated func transfers() -> [FillTransfer] {
        MainActor.assumeIsolated {
            (client?.downloadList().downloads ?? []).map { t in
                let state: FillTransfer.State
                switch t.state {
                case .finished: state = .finished
                case .transferring, .connecting: state = .moving
                case .needsAttention(let why): state = why == "Cancelled" ? .cancelled : .failed
                default: state = .active
                }
                return FillTransfer(id: t.id, user: t.user, size: t.size, done: t.done, state: state)
            }
        }
    }
    nonisolated func drop(_ id: Int) { MainActor.assumeIsolated { client?.drop(id: id) } }
    nonisolated func blocked(_ user: String) -> Bool { MainActor.assumeIsolated { model.isBlocked(user) } }
}

@MainActor
final class PlaylistFillModel: ObservableObject {
    static let shared = PlaylistFillModel()

    /// `id` is the song's place in the imported list; `percent` is there while it downloads.
    struct Row: Equatable, Identifiable { var id: Int; var key: String; var title: String; var artist: String; var state: String; var lost: Bool; var percent: Int?; var quality: String? }
    struct Card: Equatable { var line: String; var on: Bool; var ready: Int; var total: Int; var lines: [String?]; var rows: [Row] }
    @Published private(set) var cards: [String: Card] = [:]
    @Published private(set) var arrived: [String: [String: String]] = [:]

    private var filler: PlaylistFiller?
    private weak var player: PlayerModel?
    private var timer: Timer?
    private var seen: Int64 = -1
    private var matching = false

    /// Also resumes what an earlier run left waiting.
    func start(_ player: PlayerModel) {
        self.player = player
        guard filler == nil, let store = player.library.store else { return }
        let adapter = FillStoreAdapter(store), net = FillSlsk()
        adapter.onArrived = { [weak self] path in MainActor.assumeIsolated { self?.read(path) } }
        filler = PlaylistFiller(library: adapter, network: { net })
        publish()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }

    func add(_ fill: PlaylistFill, playlist: String) { filler?.add(fill, playlist: playlist); publish() }
    func setOn(_ on: Bool, playlist: String? = nil) { filler?.setOn(on, playlist: playlist); publish() }
    func retry(playlist: String, at: Int) { filler?.retry(playlist: playlist, at: at); publish() }

    /// True when a playlist was waiting for this download.
    func finished(_ info: SlskTransferInfo, _ url: URL) -> Bool {
        guard let filler, filler.fills.values.contains(where: { $0.songs.contains { $0.file == url.path || ($0.transfer == info.id && $0.size == info.size) } }) else { return false }
        filler.finished(transfer: info.id, path: url.path)
        publish()
        return true
    }

    /// A file downloaded in an earlier run that the library never read.
    private func read(_ path: String) {
        let folder = SoulseekModel.shared.downloadsFolder
        guard let library = player?.library, path.hasPrefix(folder.path + "/") else { return }
        if library.folders.contains(folder.path) { library.rescan(folder.path) } else { library.addFolder(folder) }
    }

    private func tick() {
        guard let filler, !filler.fills.isEmpty else { return }
        filler.tick()
        publish()
        match()
    }

    /// Songs added to the library by hand, or tagged unlike their file name, are found by the importer's own matching.
    private func match() {
        guard let filler, let store = player?.library.store, !matching, store.revision != seen else { return }
        let songs = filler.fills.values.flatMap(\.songs)
        guard !songs.isEmpty else { return }
        seen = store.revision; matching = true
        Task.detached(priority: .utility) { [weak self] in
            var all: [TrackDTO] = [], offset = 0
            while true { let page = store.allTracks(offset: offset, limit: 2000); all += page; if page.count < 2000 { break }; offset += 2000 }
            let result = PlaylistImport.Index(all).match(ImportedPlaylist(name: "", songs: songs.map { ImportedSong(title: $0.title, artist: $0.artist, album: $0.album, seconds: $0.seconds) }))
            var hits: [String: String] = [:]
            for (song, line) in zip(songs, result.lines) where line.status == .exact || (line.status == .likely && !song.artist.isEmpty) { hits[song.key] = line.path }
            let found = hits
            await MainActor.run { self?.matching = false; if !found.isEmpty { self?.filler?.found(found); self?.publish() } }
        }
    }

    private func row(_ s: FillSong, _ filler: PlaylistFiller) -> Row {
        let state: String, percent = s.transfer == nil || s.failed ? nil : filler.percent(s)
        if s.failed { state = "Not found" }
        else if s.file != nil { state = "Adding" }
        else if let percent { state = "Downloading \(percent) %" + (s.quality.map { ", " + $0 } ?? "") }
        else if filler.searching == s.key { state = "Searching" }
        else { state = "Waiting" }
        return Row(id: s.at, key: s.key, title: s.title, artist: s.artist, state: state, lost: s.failed, percent: percent, quality: s.quality)
    }

    private func publish() {
        guard let filler else { return }
        if arrived != filler.placed { arrived = filler.placed }
        let new = filler.fills.mapValues { f in
            Card(line: f.line, on: f.on, ready: f.ready, total: f.total, lines: f.lines, rows: f.songs.map { row($0, filler) })
        }
        guard new != cards else { return }
        let moved = new.mapValues(\.rows.count) != cards.mapValues(\.rows.count)
        cards = new
        if moved { player?.collections.refresh() }
    }
}

