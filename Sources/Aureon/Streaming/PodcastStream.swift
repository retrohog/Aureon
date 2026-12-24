import Foundation

/// One episode's address on the web. Starts from the feed's address, follows the redirects, remembers where they ended for the session,
/// and goes back to the start once when that address has expired.
final class PodcastLink: @unchecked Sendable {
    struct Answer { var status: Int; var headers: [String: String]; var url: URL; var data: Data }

    let address: String
    var timeout: TimeInterval = 30
    private let lock = NSLock()
    private var resolved: URL?

    init(address: String) { self.address = address }

    private var remembered: URL? { lock.lock(); defer { lock.unlock() }; return resolved }
    private func remember(_ u: URL?) { lock.lock(); resolved = u; lock.unlock() }

    func get(offset: Int64, length: Int) async throws -> Answer {
        let known = remembered
        guard let start = known ?? URL(string: address) else { throw NetworkError.badResponse("bad episode address") }
        var a = try await Self.request(start, offset: offset, length: length, timeout: timeout)
        if known != nil, [403, 404, 410].contains(a.status), let feed = URL(string: address) {
            remember(nil)
            a = try await Self.request(feed, offset: offset, length: length, timeout: timeout)
        }
        if a.status == 206 { remember(a.url) }
        return a
    }

    private final class Collected: @unchecked Sendable {
        let lock = NSLock()
        var answer: Answer
        var finished = false
        init(url: URL) { answer = Answer(status: 0, headers: [:], url: url, data: Data()) }
    }

    /// A ranged GET. An answer other than 206 is cut off at its headers, so a whole file is never read by mistake.
    private static func request(_ url: URL, offset: Int64, length: Int, timeout: TimeInterval) async throws -> Answer {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Answer, Error>) in
            let s = HTTPStreamer(url: url, headers: ["Range": "bytes=\(offset)-\(offset + Int64(length) - 1)"])
            s.maxRedirects = 12
            let box = Collected(url: url)
            let done: (Error?) -> Void = { error in
                box.lock.lock()
                let first = !box.finished
                box.finished = true
                let answer = box.answer
                box.answer.data = Data()
                box.lock.unlock()
                guard first else { return }
                s.cancel()
                if let error, answer.status == 0 { cont.resume(throwing: error) } else { cont.resume(returning: answer) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { done(HTTPStreamer.Failure.timeout) }
            s.start(onResponse: { r in
                box.lock.lock(); box.answer.status = r.status; box.answer.headers = r.headers; box.answer.url = r.url; box.lock.unlock()
                if r.status != 206 { done(nil) }
            }, onBody: { d in
                box.lock.lock(); if !box.finished { box.answer.data.append(d) }; let full = box.answer.data.count >= length; box.lock.unlock()
                if full { done(nil) }
            }, onClose: { e in done(e) })
        }
    }

    /// The whole size from "bytes 0-1/12345"; nil when the server does not say.
    static func total(_ headers: [String: String]) -> Int64? {
        guard let range = headers["content-range"], let slash = range.lastIndex(of: "/") else { return nil }
        return Int64(range[range.index(after: slash)...].trimmingCharacters(in: .whitespaces))
    }
}

struct PodcastFetcher: RangeFetcher {
    let link: PodcastLink
    let size: Int64
    func fetch(offset: Int64, length: Int) async throws -> Data {
        let a = try await link.get(offset: offset, length: length)
        guard a.status == 206 else { throw NetworkError.status(a.status, URL(string: link.address)?.host ?? "") }
        return a.data.count > length ? Data(a.data.prefix(length)) : a.data
    }
}

/// Plays episodes: the finished download when there is one, else straight from the web, saving a copy alongside.
final class PodcastRegistry: @unchecked Sendable {
    static let shared = PodcastRegistry()

    let shelf: PodcastShelf
    let downloader: PodcastDownloader
    var playbackConfig = ChunkedReader.Config()
    /// How long opening waits for a full download when the server cannot send parts of a file.
    var blockingWait: TimeInterval = 60
    /// Downloads that are not asked for are kept for this many of the latest episodes.
    var keptDownloads = 10
    var onProgress: (@Sendable (String, Double?) -> Void)?
    var onSaved: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var links: [String: PodcastLink] = [:]
    private var sizes: [String: Int64] = [:]                 // by audio address; 0: no byte ranges
    private var readers: [(address: String, reader: ChunkedReader)] = []
    private var saving: String?
    private var waiting: String?
    private var unwanted = Set<String>()

    init(shelf: PodcastShelf = .shared, downloader: PodcastDownloader = PodcastDownloader()) { self.shelf = shelf; self.downloader = downloader }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    private func episode(_ path: String) throws -> ShelfEpisode {
        guard let e = shelf.episode(path) else { throw AureonError.message("This episode is no longer known: open its show and play it again.") }
        return e
    }

    private func link(_ address: String) -> PodcastLink {
        locked {
            if let l = links[address] { return l }
            let l = PodcastLink(address: address)
            links[address] = l
            return l
        }
    }

    private func cachedReader(_ address: String) -> ChunkedReader? { locked { readers.first { $0.address == address }?.reader } }

    func localFile(_ path: String) -> URL? { shelf.episode(path).flatMap { downloader.cachedFile(for: $0.audio) } }
    func isStreaming(_ path: String) -> Bool { PodcastPath.isPodcast(path) && localFile(path) == nil }

    /// The episode's size when its server sends byte ranges, 0 when it cannot.
    func probe(_ path: String) async throws -> Int64 {
        let e = try episode(path)
        if let s = locked({ sizes[e.audio] }) { return s }
        let a = try await link(e.audio).get(offset: 0, length: 2)
        let size: Int64
        switch a.status {
        case 206: size = PodcastLink.total(a.headers) ?? 0
        case 200: size = 0
        default: throw NetworkError.status(a.status, URL(string: e.audio)?.host ?? "")
        }
        locked { sizes[e.audio] = size }
        return size
    }

    private func reader(for address: String, size: Int64) -> ChunkedReader {
        let fetcher = PodcastFetcher(link: link(address), size: size)
        return locked {
            if let i = readers.firstIndex(where: { $0.address == address }) {
                let r = readers.remove(at: i)
                readers.append(r)
                return r.reader
            }
            let r = ChunkedReader(fetcher: fetcher, config: playbackConfig)
            readers.append((address, r))
            if readers.count > 3 { readers.removeFirst(readers.count - 3) }
            return r
        }
    }

    /// Called off the main thread by the decoders.
    func openFile(_ path: String) throws -> LosslessFile {
        let e = try episode(path)
        if let f = downloader.cachedFile(for: e.audio) { return try LosslessFile(path: f.path) }
        let size = try Blocking.run { [self] in try await probe(path) }
        guard size > 0 else { return try LosslessFile(path: try waitForFile(path).path) }
        let r = reader(for: e.audio, size: size)
        let f = try RemoteAudioHandle.open(reader: r, fileExtension: e.type, estimateLength: true)
        if f.info.duration > 0 { r.setBitrate(bytesPerSecond: Double(size) / f.info.duration) }
        return f
    }

    private func waitForFile(_ path: String) throws -> URL {
        let box = AsyncBox<URL>(), sem = DispatchSemaphore(value: 0)
        Task.detached { [self] in
            do { box.result = .success(try await fetchFile(path)) } catch { box.result = .failure(error) }
            sem.signal()
        }
        if sem.wait(timeout: .now() + blockingWait) == .timedOut { throw AureonError.message("This episode is still downloading. Play it again in a moment.") }
        return try box.result!.get()
    }

    /// Gets the next episode in the queue ready while the current one plays.
    func warm(_ path: String) {
        DispatchQueue.global(qos: .utility).async { [self] in
            guard let e = shelf.episode(path), downloader.cachedFile(for: e.audio) == nil else { return }
            guard let size = try? Blocking.run({ [self] in try await probe(path) }) else { return }
            if size > 0 { reader(for: e.audio, size: size).warm(head: 2, tail: 1) } else { keep(path) }
        }
    }

    // MARK: downloading

    /// The whole file, reporting progress as it comes.
    @discardableResult
    func fetchFile(_ path: String) async throws -> URL {
        let e = try episode(path)
        let report = onProgress
        let expected = Double(max(e.size ?? 30_000_000, 1))
        defer { report?(path, nil) }
        return try await downloader.download(e.audio) { bytes, total in
            report?(path, total > 0 ? Double(bytes) / Double(total) : min(0.95, Double(bytes) / expected))
        }
    }

    /// Saves a copy of the episode that started playing: one at a time, and only once the stream is comfortably ahead.
    func keep(_ path: String) {
        let start: Bool = locked {
            unwanted.remove(path)
            if saving != nil { if saving != path { waiting = path }; return false }
            saving = path
            return true
        }
        guard start else { return }
        Task.detached(priority: .utility) { [self] in
            await settle(path)
            if let e = shelf.episode(path), downloader.cachedFile(for: e.audio) == nil, !locked({ unwanted.contains(path) }) {
                if (try? await fetchFile(path)) != nil { onSaved?() }
            }
            let next: String? = locked { saving = nil; let n = waiting; waiting = nil; return n }
            if let next { keep(next) }
        }
    }

    private func settle(_ path: String) async {
        guard let e = shelf.episode(path), downloader.cachedFile(for: e.audio) == nil else { return }
        for _ in 0..<60 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if let r = cachedReader(e.audio), r.isAheadFilled { return }
        }
    }

    /// Stops any download of the episode and deletes the file.
    func removeDownload(_ path: String) {
        locked { unwanted.insert(path); if waiting == path { waiting = nil } }
        if let e = shelf.episode(path) { downloader.remove(e.audio) }
        onProgress?(path, nil)
    }

    /// Deletes old copies nobody asked to keep. `keep`: liked, in a playlist or queued.
    func trim(keeping keep: Set<String>) {
        let kept = Set(keep.compactMap { PodcastPath.key(of: $0) })
        let spare = shelf.allEpisodes
            .filter { !$0.explicit && !kept.contains($0.key) && downloader.cachedFile(for: $0.audio) != nil }
            .sorted { $0.touched > $1.touched }
        for e in spare.dropFirst(keptDownloads) { downloader.remove(e.audio) }
    }
}
