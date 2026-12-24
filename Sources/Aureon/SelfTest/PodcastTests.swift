import Foundation
import Network

/// A podcast host on this machine: the feed's address redirects to a final one that can expire, which answers byte ranges or ignores them.
final class PodcastHost: @unchecked Sendable {
    private let listener: NWListener
    private let q = DispatchQueue(label: "podcast.host")
    private let lock = NSLock()
    private let body: Data
    private let ranges: Bool
    private(set) var port: UInt16 = 0
    private var _epoch = 0, _sent = 0
    private var _requests: [String] = []

    var epoch: Int { get { locked { _epoch } } set { locked { _epoch = newValue } } }
    var sent: Int { locked { _sent } }
    var requests: [String] { locked { _requests } }
    var address: String { "http://127.0.0.1:\(port)/ep.wav?from=feed.mp3" }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    init(body: Data, ranges: Bool = true) throws {
        self.body = body; self.ranges = ranges
        listener = try NWListener(using: NWParameters(tls: nil, tcp: NWProtocolTCP.Options()), on: .any)
        let sem = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [self] s in if case .ready = s { port = listener.port?.rawValue ?? 0; sem.signal() } }
        listener.newConnectionHandler = { [self] c in
            c.start(queue: q)
            c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [self] d, _, _, _ in answer(c, String(decoding: d ?? Data(), as: UTF8.self)) }
        }
        listener.start(queue: q)
        _ = sem.wait(timeout: .now() + 5)
    }

    func stop() { listener.cancel() }

    private func answer(_ c: NWConnection, _ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let path = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        locked { _requests.append(path) }
        if path.hasPrefix("/ep.wav") { send(c, "302 Found", ["Location: /final/\(epoch).wav"], Data()); return }
        guard path == "/final/\(epoch).wav" else { send(c, "403 Forbidden", [], Data()); return }
        let asked = lines.first { $0.lowercased().hasPrefix("range: bytes=") }?.split(separator: "=").last?.split(separator: "-").compactMap { Int($0) }
        if ranges, let r = asked, r.count == 2, r[0] < body.count {
            let end = min(r[1], body.count - 1)
            send(c, "206 Partial Content", ["Content-Range: bytes \(r[0])-\(end)/\(body.count)"], body.subdata(in: r[0]..<(end + 1)))
        } else { send(c, "200 OK", [], body) }
    }

    private func send(_ c: NWConnection, _ status: String, _ headers: [String], _ data: Data) {
        locked { _sent += data.count }
        let head = (["HTTP/1.1 \(status)", "Content-Type: audio/wav", "Content-Length: \(data.count)", "Connection: close"] + headers).joined(separator: "\r\n") + "\r\n\r\n"
        c.send(content: Data(head.utf8) + data, completion: .contentProcessed { _ in c.cancel() })
    }
}

struct PodcastTests {
    private let dir = tempDir("podcasts")
    private let show = PodcastShow(id: "77", name: "The Long Walk", artist: "A. Host", artwork: nil, feedURL: "http://feeds.invalid/walk", genre: nil)

    private func episode(_ guid: String, _ title: String, address: String = "http://media.invalid/a.mp3", duration: Double = 1800) -> PodcastEpisode {
        PodcastEpisode(id: guid, title: title, summary: "", date: nil, duration: duration, audioURL: address, bytes: nil, image: nil)
    }

    private func registry(_ name: String) -> PodcastRegistry {
        let folder = dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: folder)
        let r = PodcastRegistry(shelf: PodcastShelf(file: nil), downloader: PodcastDownloader(directory: folder))
        r.playbackConfig.chunkSize = 32 << 10
        r.playbackConfig.minAhead = 2; r.playbackConfig.maxAhead = 3; r.playbackConfig.defaultAhead = 2
        r.blockingWait = 10
        return r
    }

    private func tone() -> Data { (try? Data(contentsOf: sineWAV(dir.appendingPathComponent("tone.wav"), rate: 44_100, bits: 16, freq: 440, amp: 0.5, seconds: 6))) ?? Data() }

    private func firstFrames(_ s: FrameSource, _ n: Int = 4096) -> [Int32] {
        let buf = UnsafeMutablePointer<Int32>.allocate(capacity: n * s.info.channels); defer { buf.deallocate() }
        let got = s.read(into: buf, frames: n)
        return Array(UnsafeBufferPointer(start: buf, count: got * s.info.channels))
    }

    func pathsRoundTrip() {
        let key = PodcastPath.key(showID: "77", episodeID: "guid-1")
        let path = PodcastPath.make(key: key, type: "m4a")
        expect(PodcastPath.isPodcast(path) && PodcastPath.key(of: path) == key && RemoteMedia.isRemote(path), path)
        expect((path as NSString).pathExtension == "m4a")
        expect(PodcastPath.key(of: "/music/a.mp3") == nil)
        expect(PodcastPath.type(mime: "audio/x-m4a", address: "http://x/play?file=a.mp3") == "m4a", "the query says nothing about the type")
        expect(PodcastPath.type(mime: nil, address: "http://x/a.AAC?token=1") == "aac" && PodcastPath.type(mime: nil, address: "http://x/play") == "mp3")
        expect(!WaveformBuilder.supports(path: path), "no waveform that would download the episode")
    }

    func shelfSavesLoadsAndForgets() {
        let file = dir.appendingPathComponent("shelf.json"); try? FileManager.default.removeItem(at: file)
        let shelf = PodcastShelf(file: file)
        let kept = shelf.remember(episode("1", "Kept"), of: show), dropped = shelf.remember(episode("2", "Dropped"), of: show)
        shelf.follow(show)
        shelf.note(kept, position: 200, duration: 1800)
        shelf.flush()
        let again = PodcastShelf(file: file)
        expect(again.isFollowing("77") && again.episode(kept)?.title == "Kept" && again.resumePoint(kept) == 200)
        expect(again.track(dropped)?.title == "Dropped" && again.track(dropped)?.artistLine == "The Long Walk")
        again.prune(keeping: [], recent: 0)
        expect(again.episode(dropped) == nil && again.episode(kept) != nil, "a half heard episode stays, one nothing refers to goes")
        let odd = #"{"shows":[{"id":5}],"episodes":[{"key":"abc","audio":"http://x/a.mp3","position":"soon"},{"title":"no key"},7],"extra":1}"#
        try? Data(odd.utf8).write(to: file)
        let tolerant = PodcastShelf(file: file)
        expect(tolerant.allEpisodes.map(\.key) == ["abc"] && tolerant.allEpisodes.first?.position == 0 && tolerant.followed.isEmpty, "bad entries are skipped")
    }

    func resumeRules() {
        expect(PodcastShelf.resumeRule(position: 12, duration: 1800) == (0, false), "the first half minute starts over")
        expect(PodcastShelf.resumeRule(position: 600, duration: 1800) == (600, false))
        expect(PodcastShelf.resumeRule(position: 1760, duration: 1800) == (0, true), "the last minute counts as played")
        expect(PodcastShelf.resumeRule(position: 5, duration: 40) == (0, false))
        let shelf = PodcastShelf(file: nil)
        let p = shelf.remember(episode("1", "One"), of: show)
        shelf.note(p, position: 900, duration: 1800)
        expect(shelf.resumePoint(p) == 900 && shelf.episode(p)?.played == false)
        shelf.note(p, position: 1790, duration: 1800)
        expect(shelf.resumePoint(p) == 0 && shelf.episode(p)?.played == true)
    }

    func playsFromRangesAndFollowsRedirects() {
        let body = tone()
        guard let host = try? PodcastHost(body: body) else { expect(false, "no local server"); return }
        defer { host.stop() }
        let r = registry("ranges")
        let path = r.shelf.remember(episode("1", "Streamed", address: host.address), of: show)
        expect(path.hasSuffix(".wav"), "type from the address's path: \(path)")
        guard let f = try? r.openFile(path), let local = try? LosslessFile(path: dir.appendingPathComponent("tone.wav").path) else { expect(false, "did not open"); return }
        expect(firstFrames(f) == firstFrames(local), "the same samples as the file")
        expect(host.sent < body.count / 2, "only the start was fetched: \(host.sent) of \(body.count)")
        expect(host.requests.filter { $0.hasPrefix("/ep.wav") }.count == 1, "the redirect is followed once and remembered: \(host.requests)")
        // the copy is saved alongside, and the next open uses it
        r.keep(path)
        let end = Date().addingTimeInterval(2.5)
        while r.localFile(path) == nil && Date() < end { usleep(20_000) }
        expect(r.localFile(path).flatMap { try? Data(contentsOf: $0) } == body, "saved whole")
        let asked = host.requests.count
        expect((try? r.openFile(path)) != nil && host.requests.count == asked && !r.isStreaming(path), "no network once it is here")
        r.removeDownload(path)
        expect(r.localFile(path) == nil)
    }

    func expiredAddressIsResolvedAgain() {
        guard let host = try? PodcastHost(body: Data(repeating: 7, count: 4000)) else { expect(false, "no local server"); return }
        defer { host.stop() }
        let link = PodcastLink(address: host.address)
        let first = try? runAsync(timeout: 5) { try await link.get(offset: 0, length: 16) }.get()
        expect(first?.status == 206 && first?.data.count == 16 && PodcastLink.total(first?.headers ?? [:]) == 4000)
        host.epoch = 1
        let second = try? runAsync(timeout: 5) { try await link.get(offset: 16, length: 16) }.get()
        expect(second?.status == 206 && second?.data.count == 16, "\(host.requests)")
        expect(host.requests.suffix(3).map { String($0.prefix(8)) } == ["/final/0", "/ep.wav?", "/final/1"], "\(host.requests)")
    }

    func ignoredRangeFallsBackToDownloading() {
        let body = tone()
        guard let host = try? PodcastHost(body: body, ranges: false) else { expect(false, "no local server"); return }
        defer { host.stop() }
        let r = registry("whole")
        let path = r.shelf.remember(episode("1", "Whole", address: host.address), of: show)
        expect((try? runAsync(timeout: 5) { try await r.probe(path) }.get()) == 0, "a 200 is not a range")
        expect((try? r.openFile(path)) != nil, "downloads, then plays")
        expect(r.localFile(path).flatMap { try? Data(contentsOf: $0) } == body)
    }

    func queueKeepsOrderAndNames() {
        let shelf = PodcastShelf(file: nil)
        let a = shelf.remember(episode("1", "First talk"), of: show), b = shelf.remember(episode("2", "Second talk"), of: show)
        let player = Player()
        player.append([a, "/music/Song.flac"])
        player.append([b])
        let items = player.queue.map { QueueItem(id: $0.id, url: URL(fileURLWithPath: $0.path), title: "Song", remotePath: PodcastPath.isPodcast($0.path) ? $0.path : nil).dressed(shelf) }
        expect(items.map(\.title) == ["First talk", "Song", "Second talk"], "\(items.map(\.title))")
        expect(items[0].artist == "The Long Walk" && items[0].locked && items[0].path == a && !items[1].locked)
    }

    func likesAndPlaylistsHoldEpisodesOutsideTheLibrary() {
        let shelf = PodcastShelf(file: nil)
        let a = shelf.remember(episode("1", "First talk"), of: show), b = shelf.remember(episode("2", "Second talk"), of: show)
        guard let lib = try? LibraryStore() else { expect(false, "no store"); return }
        lib.outside = { shelf.track($0) }
        var tags = TrackMetadata(); tags.title = "Song"; tags.album = "Album"; tags.credits = [Credit(role: .artist, name: "Band")]
        lib.upsert([(FileFacts(path: "/music/Song.flac", duration: 200), tags)])
        expect(lib.setLiked(paths: [a], liked: true) == 1 && lib.likedPaths() == [a] && lib.likedTracks().map(\.title) == ["First talk"])
        guard let list = lib.createPlaylist(name: "Mix", paths: [a, "/music/Song.flac", b, "podcast://unknown.mp3"]) else { expect(false, "no playlist"); return }
        expect(list.trackCount == 3 && lib.playlistTracks(id: list.id).map(\.title) == ["First talk", "Song", "Second talk"], "\(list)")
        expect(lib.addToPlaylist(id: list.id, paths: [a]) == 0, "not twice")
        lib.movePlaylistEntries(id: list.id, from: IndexSet(integer: 2), to: 0)
        lib.removeFromPlaylist(id: list.id, paths: [a])
        expect(lib.playlistTracks(id: list.id).map(\.title) == ["Second talk", "Song"])
        expect(lib.allTracks().map(\.title) == ["Song"] && lib.search("talk").tracks.isEmpty, "episodes are not library songs")
        expect(lib.tracks(paths: [b])[b]?.title == "Second talk" && lib.outsidePaths() == [a, b])
        lib.setLiked(paths: [a], liked: false)
        expect(lib.likedPaths().isEmpty && lib.likedTracks().isEmpty)
    }

    func oldDownloadsAreTrimmed() {
        let r = registry("trim")
        r.keptDownloads = 1
        var paths: [String] = []
        for i in 1...4 {
            let address = "http://media.invalid/\(i).mp3"
            paths.append(r.shelf.remember(episode("\(i)", "E\(i)", address: address), of: show))
            try? Data([1]).write(to: r.downloader.directory.appendingPathComponent(PodcastDownloader.key(address) + ".mp3"))
            usleep(5_000)
            r.shelf.touch(paths[i - 1])
        }
        r.shelf.setExplicit(paths[0], true)
        usleep(5_000)
        for p in paths.dropFirst() { r.shelf.touch(p); usleep(5_000) }
        r.trim(keeping: [paths[1]])
        expect(paths.map { r.localFile($0) != nil } == [true, true, false, true], "kept: asked for, referred to, newest")
    }

    @MainActor func followedShowsComeFirst() {
        expect(PodcastModel.Section(rawValue: "Top shows") == .top, "old saved places still open")
        let r = registry("model")
        let directory = PodcastDirectory(cache: MetadataCache(directory: dir.appendingPathComponent("feeds")))
        expect(PodcastModel(directory: directory, registry: r).section == .top)
        r.shelf.follow(show)
        let m = PodcastModel(directory: directory, registry: r)
        expect(m.section == .yours)
        m.restore("Saved episodes|English|0|")
        expect(m.section == .saved)
    }
}

func podcastTests() -> [(String, TestFn)] {
    let t = PodcastTests()
    return [("podcast.paths", t.pathsRoundTrip), ("podcast.shelf", t.shelfSavesLoadsAndForgets), ("podcast.resume", t.resumeRules),
            ("podcast.stream", t.playsFromRangesAndFollowsRedirects), ("podcast.expired", t.expiredAddressIsResolvedAgain),
            ("podcast.fallback", t.ignoredRangeFallsBackToDownloading), ("podcast.queue", t.queueKeepsOrderAndNames),
            ("podcast.collections", t.likesAndPlaylistsHoldEpisodesOutsideTheLibrary), ("podcast.trim", t.oldDownloadsAreTrimmed),
            ("podcast.sections", { MainActor.assumeIsolated { t.followedShowsComeFirst() } })]
}
