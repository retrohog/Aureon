import Foundation
import Combine

/// What the karaoke screen sees of the prepared voice removal. The screen decides the vocals level; nothing here changes it.
@MainActor
final class VoiceRemoval: ObservableObject {
    static let shared = VoiceRemoval(store: .shared, cache: .shared, preparer: .shared)

    enum Model: Equatable { case unavailable, missing, downloading(done: Int64, total: Int64), unpacking, ready, failed(Failure) }
    enum Failure: Equatable { case offline, noSpace(needed: Int64), damaged, other(String) }
    enum Song: Equatable { case unsupported(String), notPrepared, preparing(Double), ready, failed(String) }
    /// Loudness of one slice of the song, 0 to 1.
    struct Column: Equatable { var voice: Float; var music: Float }
    nonisolated static let columnCount = 52

    @Published private(set) var model: Model
    /// The playing song.
    @Published private(set) var song: Song = .notPrepared
    /// The slices prepared so far, in order.
    @Published private(set) var columns: [Column] = []
    let downloadSize: Int64
    var keptBytes: Int64 { cache.totalBytes }

    private let store: VoiceModelStore
    private let cache: VoiceCache
    private let preparer: VoicePreparer
    private var changed: () -> Void = {}
    private var watch: AnyCancellable?
    private var path: String?
    private var job: VoiceJob?
    private var published = Date.distantPast

    init(store: VoiceModelStore, cache: VoiceCache, preparer: VoicePreparer) {
        self.store = store; self.cache = cache; self.preparer = preparer
        downloadSize = store.info.bytes
        model = store.state
        store.onChange = { [weak self] _ in
            // read again on arrival: two changes can reach the main thread out of order
            Task { @MainActor in if let self { self.model = self.store.state } }
        }
    }

    func attach(player: PlayerModel) {
        changed = { [weak player] in player?.player.vocals.reopen() }
        // the change is announced before it is made, so it is read on the next turn
        watch = player.objectWillChange.sink { [weak self, weak player] _ in
            Task { @MainActor in self?.follow((player?.current ?? player?.focusItem)?.path) }
        }
        follow((player.current ?? player.focusItem)?.path)
    }

    /// The playing song changed. A preparation of the song before it is stopped and what it had done is dropped.
    func follow(_ new: String?) {
        guard new != path else { return }
        job?.cancel(); job = nil
        path = new
        // looked up at once, so a song prepared before never passes through .notPrepared and the level need not move
        if let new, let kept = cache.track(path: new) { columns = kept.columns; song = .ready; return }
        columns = []; song = .notPrepared
        refresh()
    }

    private func refresh() {
        guard let path, model != .unavailable else { return }
        let cache = cache
        Task.detached(priority: .userInitiated) { [weak self] in
            let why = VoicePreparer.unsupported(path)
            let kept = why == nil ? cache.track(path: path)?.columns : nil
            await self?.found(path, why, kept)
        }
    }

    /// The answer of a lookup. One that arrives after the song has changed is ignored.
    func found(_ asked: String, _ why: String?, _ kept: [Column]?) {
        guard asked == path, job == nil else { return }
        if let why { song = .unsupported(why) }
        else if let kept { columns = kept; song = .ready }
    }

    func download() { if model != .unavailable { store.download() } }
    func cancelDownload() { store.cancel() }

    func prepare() {
        guard model == .ready, let path, job == nil, song != .ready else { return }
        // looked up here and now: the answer of the lookup made at the change of song may not be in yet
        if let why = VoicePreparer.unsupported(path) { song = .unsupported(why); return }
        if let kept = cache.track(path: path) { columns = kept.columns; song = .ready; changed(); return }
        song = .preparing(0); columns = []; published = .distantPast
        let mine = VoiceJob()
        job = mine
        preparer.prepare(path: path, job: mine, progress: { [weak self] p, slices in
            Task { @MainActor in self?.advance(mine, p, slices) }
        }, done: { [weak self] result in
            Task { @MainActor in self?.finish(mine, result) }
        })
    }

    private func advance(_ from: VoiceJob, _ progress: Double, _ slices: [Column]) {
        guard from === job, Date().timeIntervalSince(published) >= 0.25 else { return }
        published = Date()
        columns = slices; song = .preparing(progress)
    }

    private func finish(_ from: VoiceJob, _ result: Result<[Column], Error>) {
        guard from === job else { return }
        job = nil
        switch result {
        case .success(let slices): columns = slices; song = .ready; changed()
        case .failure(let e): columns = []; song = .failed(e.localizedDescription)
        }
    }

    func cancelPreparing() {
        guard let running = job else { return }
        running.cancel(); job = nil
        columns = []; song = .notPrepared
    }

    func removeModel() {
        cancelPreparing()
        preparer.unload()
        store.delete()
        model = store.state
    }

    func removeKeptVoices() {
        cancelPreparing()
        cache.removeAll()
        if song == .ready { song = .notPrepared; columns = [] }
        changed()
    }
}
