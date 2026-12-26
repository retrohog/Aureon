import Foundation
#if canImport(Darwin)
import Darwin
#endif

// The Soulseek client: one long-lived server link, peer links opened on demand, searches, downloads that resume, and uploads of what the user chose to
// share. All state lives on one serial queue; the network loop only hands bytes over. Nothing here runs on, or calls into, the audio engine.

public struct SlskConfig {
    public var host = "server.slsknet.org"
    public var port: UInt16 = 2242
    public var username = ""
    public var password = ""
    public var listenPort: UInt16 = 0
    /// Ask the home router to forward the listening port, so others can reach us directly.
    public var mapPort = false
    public var downloadsDir: URL
    public var incompleteDir: URL
    /// A download that waits, or runs below this many bytes per second, for `slowAfter` seconds asks other people for the same file.
    public var slowSpeed = 400_000.0
    public var slowAfter: TimeInterval = 10
    /// The server bans people who search too often, so searches for other sources keep this distance.
    public var searchGap: TimeInterval = 20
    /// How often a place in someone's queue is asked for again.
    public var queueCheck: TimeInterval = 120
    public var maxContacting = 8
    public var uploadSlots = 3
    public var sharing = false
    /// Bytes per second for uploads; 0 is no limit.
    public var uploadLimit = 0
    public var retryBase: TimeInterval = 5
    public var reconnectBase: TimeInterval = 2
    public var maxAttempts = 8
    /// The longest wait between two tries of the same download.
    public var retryCap: TimeInterval = 120
    public var peerTimeout: TimeInterval = 10
    /// A search that has had answers ends once no new one came for this long.
    public var searchQuiet: TimeInterval = 10
    /// Called with the finished `.part` file before it is moved into place; false refuses it ("not a readable audio file").
    public var verifyFile: (@Sendable (URL) -> Bool)?
    public init(downloadsDir: URL, incompleteDir: URL) { self.downloadsDir = downloadsDir; self.incompleteDir = incompleteDir }
}

public enum SlskPaths {
    /// `<Artist>/<Album>/file` from the remote path (`Share\Artist\Album\01 Track.flac`); shorter paths use what is there.
    public static func destination(remote: String, in root: URL) -> URL {
        let parts = remote.split(whereSeparator: { $0 == "\\" || $0 == "/" }).map { fit(clean(String($0))) }.filter { !$0.isEmpty }
        let name = parts.last ?? "file"
        let dirs = Array(parts.dropLast())
        let keep = dirs.count >= 2 ? Array(dirs.suffix(2)) : (dirs.isEmpty ? ["Unknown"] : dirs)
        return keep.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }.appendingPathComponent(name)
    }
    public static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: ":", with: "-")
        t = String(t.unicodeScalars.filter { $0.value >= 32 && $0 != "/" && $0 != "\\" })
        t = t.trimmingCharacters(in: .whitespaces)
        while t.hasPrefix(".") { t.removeFirst() }
        return t == ".." ? "" : t
    }
    /// A Mac refuses names over 255 bytes. A longer one loses characters from its end, never the extension; the limit leaves room for the part file's prefix.
    /// Counted the way file paths are stored, with accents as separate marks: é takes three bytes there, not two.
    static func fit(_ name: String, limit: Int = 230) -> String {
        func bytes(_ s: String) -> Int { s.decomposedStringWithCanonicalMapping.utf8.count }
        guard bytes(name) > limit else { return name }
        let ext = (name as NSString).pathExtension
        let tail = ext.isEmpty || ext.utf8.count > 10 ? "" : "." + ext
        var room = limit - bytes(tail), stem = ""
        for c in name.dropLast(tail.count) {
            room -= bytes(String(c))
            if room < 0 { break }
            stem.append(c)
        }
        return stem + tail
    }
    public static func partName(user: String, remote: String) -> String {
        let h = String(SlskMessages.md5Hex(user + "\u{0}" + remote).prefix(12))
        let n = remote.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map { fit(clean(String($0))) } ?? "file"
        return "\(h)-\(n).part"
    }
}

/// Writes received bytes to the `.part` file on its own queue, in large chunks.
final class SlskFileWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "slsk.disk", qos: .utility)
    private var fd: Int32
    private var buffer = Data()
    private let lock = NSLock()
    private var pending = 0
    private(set) var failed = false
    static let chunk = 256 * 1024

    init?(url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        if fd < 0 { return nil }
        _ = fcntl(fd, F_NOCACHE, 1)
    }
    var pendingBytes: Int { lock.lock(); defer { lock.unlock() }; return pending }
    func append(_ d: Data, drained: @escaping @Sendable () -> Void) {
        lock.lock(); pending += d.count; lock.unlock()
        queue.async { [self] in
            buffer.append(d)
            if buffer.count >= Self.chunk { flushBuffer() }
            lock.lock(); pending -= d.count; lock.unlock()
            drained()
        }
    }
    private func flushBuffer() {
        // after a failed write nothing more goes in: the file must stay whole up to where it ends, since a retry carries on from there
        if failed { buffer.removeAll() }
        guard !buffer.isEmpty else { return }
        let ok = buffer.withUnsafeBytes { p -> Bool in
            var off = 0
            while off < p.count { let n = write(fd, p.baseAddress! + off, p.count - off); if n < 0 && errno == EINTR { continue }; if n <= 0 { return false }; off += n }
            return true
        }
        if !ok { failed = true }
        buffer.removeAll(keepingCapacity: true)
    }
    func finish(_ done: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in flushBuffer(); fsync(fd); close(fd); done(!failed) }
    }
}

public final class SlskClient: @unchecked Sendable {
    public var config: SlskConfig
    public let log: SlskLog
    public let store: SlskStore
    public var onSnapshot: ((SlskSnapshot) -> Void)?
    /// A download finished and sits at this URL.
    public var onDownloaded: ((SlskTransferInfo, URL) -> Void)?

    private let q = DispatchQueue(label: "slsk.client", qos: .utility)
    private let decodeQueue = DispatchQueue(label: "slsk.decode", qos: .utility)
    private let loop: SlskLoop
    private var timer: DispatchSourceTimer?

    // state, only touched on q
    private var state = SlskLinkState.offline
    private var server: SlskLink?
    private var opening = false
    private var attempt = 0                                     // counts connection attempts, so one that was given up cannot come back
    private var serverParser = SlskFrameParser()
    private var wantOnline = false
    private var backoff: TimeInterval = 2
    private var listenPort: UInt16 = 0
    private var nextToken: UInt32 = UInt32.random(in: 1000..<1_000_000)
    private var dirty = false
    private var lastPing = Date()

    // peers
    private final class Peer {
        let link: SlskLink
        var user: String?
        var type: String?
        var buf = Data()
        var parser = SlskFrameParser()
        var ready = false
        var host = "", port: UInt16 = 0
        var fileToken: UInt32?          // F link: the transfer it carries
        var dl: Download?
        var received: UInt64 = 0
        var expected: UInt64 = 0
        var writer: SlskFileWriter?
        init(_ l: SlskLink) { link = l }
    }
    private var peers: [Int: Peer] = [:]
    private var peerByUser: [String: Peer] = [:]
    private var pendingConnect: [UInt32: String] = [:]          // reverse-connection tokens → user
    private var waiters: [String: [(Peer?, String?) -> Void]] = [:]
    /// The attempt under way to reach a person: its ConnectToPeer token and which of the two routes are known to be dead.
    private var dialing: [String: (token: UInt32, noDirect: Bool, noRelay: Bool)] = [:]
#if canImport(dnssd)
    private var portMap: SlskPortMap?
#endif
    private var mapRound = 0                                    // a report from a dropped mapping is ignored
    private var addressQueries: Set<String> = []
    private var addressWaiters: [String: [((String, UInt16)?) -> Void]] = [:]

    // searches
    private var searchToken: UInt32 = 0
    private var searchUntil = Date.distantPast
    private var searchID = 0
    private var lastAnswer: Date?
    private var findUntil = Date.distantPast                    // answers to searches for other sources are still read
    private var wasSearching = false
    private var responses: [SlskSearchResponse] = []
    private var rowCount = 0
    private var resultsVersion = 0
    static let rowCap = 5000

    // transfers
    struct Source { let user: String, path: String, speed: Double, free: Bool, queue: Int }
    final class Download {
        var info: SlskTransferInfo
        var token: UInt32?
        var dest: URL
        var part: URL
        var link: SlskLink?
        var retryAt: Date?
        var contacting = false
        var found: [Source] = []                                // others with the same file, kept when the results of a search are gone
        var asked: [Source] = [] { didSet { info.asking = asked.count } }
        var tried: Set<String> = []                             // sent it too slowly or refused
        var stuckSince: Date?
        var searchedAt: Date?
        var checkedAt = Date(), placedAt = Date.distantPast
        var windowBytes: UInt64 = 0
        init(info: SlskTransferInfo, dest: URL, part: URL) { self.info = info; self.dest = dest; self.part = part }
    }
    final class Upload {
        var info: SlskTransferInfo
        let local: String
        var link: SlskLink?
        var token: UInt32 = 0
        var windowBytes: UInt64 = 0
        init(info: SlskTransferInfo, local: String) { self.info = info; self.local = local }
    }
    private var downloads: [Download] = []
    private var finding: [UInt32: Download] = [:]               // searches for other sources, by token
    private var asks: [UInt32: [SlskSearchResponse]] = [:]      // searches made for a caller of `ask`, by token
    private var lastFind = Date.distantPast
    private var uploads: [Upload] = []
    private var nextTransferID = 1
    private var uploadCursor = 0
    private var shares: [SlskShareFile] = []
    private var shareByPath: [String: SlskShareFile] = [:]
    private var shareList: SlskFrame?
    private var rooms: [String: SlskRoomState] = [:]
    private var messages: [String: [String]] = [:]
    private var pausedUntil = Date.distantPast
    private var playbackGuard = false
    private var pumping = false
    private var downSpeed = 0.0, upSpeed = 0.0
    private var browsed: [String: [SlskFileResult]] = [:]
    private var diag = SlskDiagnostics()

    public init(config: SlskConfig, store: SlskStore, log: SlskLog = SlskLog(), loop: SlskLoop = SlskLoop()) {
        self.config = config; self.store = store; self.log = log; self.loop = loop
        loop.start()
    }

    // MARK: guard against the real network in tests

    static func isLoopback(_ h: String) -> Bool { h == "127.0.0.1" || h == "localhost" || h == "::1" }
    static var testing: Bool {
        let e = ProcessInfo.processInfo.environment
        return ProcessInfo.processInfo.arguments.contains("selftest") || e["AUREON_TESTING"] != nil || e["AUREON_SNAPSHOT"] != nil
    }

    // MARK: public control

    public func connect() { q.async { self.wantOnline = true; self.backoff = self.config.reconnectBase; self.openServer() } }
    public func disconnect() { q.async { self.wantOnline = false; self.attempt += 1; self.opening = false; self.server?.close(); self.server = nil; self.addressQueries.removeAll(); self.dropRouterPort(); self.searchUntil = .distantPast; self.setState(.offline) } }
    public func snapshotNow() -> SlskSnapshot { q.sync { self.makeSnapshot() } }

    /// `keep` holds on to the results so far and only adds files not seen yet. `id` comes back in the snapshot.
    public func search(_ query: String, keep: Bool = false, id: Int = 0) {
        q.async {
            let t = self.token()
            self.searchToken = t; self.searchID = id; self.lastAnswer = nil
            self.searchUntil = self.state.isOnline ? Date().addingTimeInterval(45) : .distantPast
            if !keep { self.responses = []; self.rowCount = 0 }
            self.resultsVersion += 1
            self.sendServer(SlskMessages.fileSearch(token: t, query: query), "FileSearch \"\(query)\" token \(t)")
            self.diag.searchesSent += 1
            self.dirty = true
        }
    }

    /// Ends the search: later answers are neither read nor added.
    public func stopSearch(id: Int = 0) {
        q.async { if self.searchID == id { self.searchUntil = .distantPast; self.dirty = true } }
    }

    public func download(user: String, path: String, size: UInt64) {
        q.async { _ = self.add(user: user, path: path, size: size) }
    }

    /// `download` for a caller that follows the transfer: its number, whether it is new, and where the file will land.
    public func fetch(user: String, path: String, size: UInt64) -> (id: Int, fresh: Bool, dest: URL) {
        q.sync { self.add(user: user, path: path, size: size) }
    }

    /// The downloads as they are now, and whether they are held back.
    public func downloadList() -> (downloads: [SlskTransferInfo], paused: Bool, online: Bool) {
        q.sync { (self.downloads.map(\.info), Date() < self.pausedUntil, self.state.isOnline) }
    }

    /// A search of its own: the answers are kept apart from the listener's results.
    public func ask(_ query: String) -> UInt32 {
        q.sync {
            let t = self.token()
            self.asks[t] = []
            self.findUntil = max(self.findUntil, Date().addingTimeInterval(30))
            self.sendServer(SlskMessages.fileSearch(token: t, query: query), "FileSearch \"\(query)\" token \(t)")
            self.diag.searchesSent += 1; self.dirty = true
            return t
        }
    }

    public func answers(_ token: UInt32) -> [SlskSearchResponse] { q.sync { self.asks.removeValue(forKey: token) ?? [] } }

    private func add(user: String, path: String, size: UInt64) -> (id: Int, fresh: Bool, dest: URL) {
            if let old = self.downloads.first(where: { $0.info.user == user && $0.info.path == path && $0.info.state != .finished }) {
                if case .needsAttention = old.info.state { self.restart(old) }
                return (old.info.id, false, old.dest)
            }
            let dest = SlskPaths.destination(remote: path, in: self.config.downloadsDir)
            let part = self.config.incompleteDir.appendingPathComponent(SlskPaths.partName(user: user, remote: path))
            let have = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? UInt64) ?? 0
            let info = SlskTransferInfo(id: self.nextTransferID, kind: .download, user: user, path: path, size: size, done: min(have, size), state: .waiting, speed: 0, attempts: 0)
            self.nextTransferID += 1
            let d = Download(info: info, dest: dest, part: part)
            d.found = self.sources(of: info, in: self.responses)
            self.downloads.append(d)
            self.persist(info, dest: dest)
            self.pump()
            return (info.id, true, dest)
    }

    public func cancel(id: Int) {
        q.async {
            if let d = self.downloads.first(where: { $0.info.id == id }) {
                d.link?.close(); d.link = nil; d.token = nil; d.asked = []; d.info.state = .needsAttention("Cancelled"); self.persist(d.info, dest: d.dest); self.pump()
            }
            if let u = self.uploads.first(where: { $0.info.id == id }) { u.info.state = .needsAttention("Cancelled"); u.link?.close(); u.link = nil; self.scheduleUploads() }
            self.dirty = true
        }
    }
    public func retry(id: Int) { q.async { if let d = self.downloads.first(where: { $0.info.id == id }) { self.restart(d) } } }
    /// Asks again for one download, or for all that wait or failed, and looks for others with the same files without the usual delays.
    public func refreshDownloads(id: Int? = nil) {
        q.async {
            for d in self.downloads where id == nil || d.info.id == id {
                if id == nil, d.info.state == .needsAttention("Cancelled") { continue }
                d.tried = []; d.searchedAt = nil
                switch d.info.state {
                case .needsAttention, .retrying: self.restart(d)
                case .queued: d.checkedAt = .distantPast
                default: break
                }
                self.lookElsewhere(d)
            }
        }
    }
    private func restart(_ d: Download) { d.tried = []; d.info.attempts = 0; d.info.state = .waiting; d.retryAt = nil; persist(d.info, dest: d.dest); pump() }
    /// Cancels every download that has not finished (waiting, queued, connecting, moving, retrying or failed): the links close, the unfinished files in the
    /// incomplete folder are deleted and the entries are removed. Finished downloads and uploads are left alone.
    public func cancelAllDownloads() { q.async { self.discard { $0.info.state != .finished } } }
    /// Cancels one download and takes it off the list.
    public func drop(id: Int) { q.async { self.discard { $0.info.id == id && $0.info.state != .finished } } }

    private func discard(_ which: (Download) -> Bool) {
            let doomed = self.downloads.filter(which)
            self.downloads.removeAll(where: which)
            for d in doomed {
                d.link?.close(); d.link = nil; d.token = nil; d.info.state = .needsAttention("Cancelled")
                for p in self.peers.values where p.dl === d { p.writer?.finish { _ in }; p.writer = nil; p.dl = nil; p.link.close() }
                self.store.remove(id: d.info.id)
            }
            // the writers close their files first, then the partial files go
            let parts = doomed.map(\.part)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) { for u in parts { try? FileManager.default.removeItem(at: u) } }
            self.log.add("·", "Cancelled \(doomed.count) download\(doomed.count == 1 ? "" : "s")")
            self.dirty = true; self.pump()
    }
    public func clearFinished() { q.async { for d in self.downloads where d.info.state == .finished { self.store.remove(id: d.info.id) }; self.downloads.removeAll { $0.info.state == .finished }; self.uploads.removeAll { $0.info.state == .finished }; self.dirty = true } }

    public func setShares(_ files: [SlskShareFile]) {
        q.async {
            self.shares = files; self.shareList = nil
            self.shareByPath = Dictionary(files.map { ($0.virtualPath, $0) }, uniquingKeysWith: { a, _ in a })
            let c = SlskShares.counts(files)
            if self.config.sharing { self.sendServer(SlskMessages.sharedFoldersFiles(folders: c.folders, files: c.files), "SharedFoldersFiles \(c.folders) folders, \(c.files) files") }
        }
    }
    public func setSharing(_ on: Bool) { q.async { self.config.sharing = on; if !on { self.uploads.removeAll { !$0.info.state.isActive || $0.info.state == .waiting } }; self.dirty = true } }

    /// Playback protection: pause transfers for a while (a stall, a network cast, a live DJ deck).
    public func pauseTransfers(for seconds: TimeInterval) { q.async { self.pausedUntil = max(self.pausedUntil, Date().addingTimeInterval(seconds)); self.applyPause() } }
    /// Hi-res playback from the network: uploads drop to one slot while true.
    public func setPlaybackGuard(_ on: Bool) { q.async { self.playbackGuard = on; if !on { self.scheduleUploads() } } }
    public func pauseAll(_ on: Bool) { q.async { self.pausedUntil = on ? .distantFuture : .distantPast; self.applyPause() } }

    public func sendPrivateMessage(to user: String, _ text: String) { q.async { self.sendServer(SlskMessages.privateMessage(user: user, text: text), "PrivateMessage to \(user)"); self.messages[user, default: []].append("me: \(text)"); self.dirty = true } }
    public func joinRoom(_ r: String) { q.async { self.sendServer(SlskMessages.joinRoom(r), "JoinRoom \(r)") } }
    public func leaveRoom(_ r: String) { q.async { self.sendServer(SlskMessages.leaveRoom(r), "LeaveRoom \(r)"); self.rooms[r] = nil; self.dirty = true } }
    public func say(_ r: String, _ text: String) { q.async { self.sendServer(SlskMessages.sayInRoom(r, text), "SayInRoom \(r)") } }
    /// Asks a user for the list of what they share; the answer appears in the snapshot's `browsed`.
    public func browse(user: String) {
        q.async {
            self.browsed[user] = nil
            self.ensurePeer(user) { p, why in
                guard let p else { self.log.add("·", why ?? "Can't connect"); return }
                p.link.send(SlskFrame(code: SlskCode.sharedFileListRequest, payload: Data())); self.log.add("→", "SharedFileListRequest to \(user)")
            }
        }
    }
    public func runWishlist() { q.async { for w in self.store.wishes() { self.sendServer(SlskMessages.wishlistSearch(token: self.token(), query: w), "WishlistSearch \"\(w)\"") } } }

    // MARK: server link

    private func token() -> UInt32 { nextToken &+= 1; return nextToken }
    private func setState(_ s: SlskLinkState) { state = s; dirty = true; log.add("·", "State: \(s)") }

    private func openServer() {
        guard wantOnline, server == nil, !opening else { return }
        if Self.testing && !Self.isLoopback(config.host) {
            setState(.failed("Blocked: tests never connect to the real network")); wantOnline = false; return
        }
        setState(.connecting)
        let host = config.host, port = config.port
        opening = true; attempt += 1
        let mine = attempt
        // name resolution may block, so it happens off the queue. Every handler checks that its link is still the one in use: an old link that closes late
        // must not take the new one with it.
        DispatchQueue.global(qos: .utility).async {
            let l = self.loop.connect(host: host, port: port, label: "server") { l in
                l.keepOpen = true
                l.onConnect = { [weak self] in self?.q.async { if self?.server === l { self?.serverConnected() } } }
                l.onData = { [weak self] d in self?.q.async { if self?.server === l { self?.serverData(d) } } }
                l.onClose = { [weak self] why in self?.q.async { if self?.server === l { self?.serverClosed(why ?? "closed") } } }
                self.q.async {
                    guard self.attempt == mine, self.wantOnline else { l.close(); return }
                    self.opening = false; self.server = l; self.serverParser = SlskFrameParser()
                }
            }
            if l == nil { self.q.async { if self.attempt == mine { self.opening = false; self.serverClosed("could not reach \(host)") } } }
        }
    }

    private func serverConnected() {
        setState(.loggingIn)
        if listenPort == 0 {
            // handlers are set on the network thread, before the first bytes can be read, so nothing a peer sends first is lost
            let onLink: (SlskLink) -> Void = { [weak self] l in
                guard let self else { return }
                _ = self.makePeer(l, user: nil, type: nil)
                self.q.async { self.diag.incomingLinks += 1; self.log.add("←", "Incoming link"); self.dirty = true }
            }
            let local = Self.isLoopback(config.host)
            // a fixed port keeps the router's forwarding steady; when it is taken, any free one will do
            listenPort = loop.listen(port: config.listenPort, loopbackOnly: local, onAccept: onLink)
                ?? (config.listenPort != 0 ? loop.listen(port: 0, loopbackOnly: local, onAccept: onLink) : nil) ?? 0
            diag.listening = listenPort != 0; diag.listenPort = listenPort
            if listenPort == 0 { log.add("·", "Could not open a listening port: others can only reach us through the server") }
        }
        mapRouterPort()                                         // answers later; login does not wait for it
        log.add("→", "Login as \(config.username) (password hidden)")
        server?.send(SlskMessages.login(user: config.username, password: config.password))
    }

    /// The port others should use to reach us.
    private var announcedPort: UInt16 { diag.mappedPort != 0 ? diag.mappedPort : listenPort }

    private func mapRouterPort() {
#if canImport(dnssd)
        guard config.mapPort, portMap == nil, listenPort != 0, !Self.isLoopback(config.host) else { return }
        mapRound += 1
        let round = mapRound
        log.add("·", "Asking the router to forward port \(listenPort)")
        portMap = SlskPortMap(port: listenPort) { [weak self] external in self?.q.async { self?.routerPort(external, round: round) } }
#endif
    }

    private func routerPort(_ external: UInt16, round: Int) {
        guard round == mapRound, external != diag.mappedPort else { return }
        diag.mappedPort = external; dirty = true
        log.add("·", external != 0 ? "The router forwards port \(external)" : "The router forwards no port")
        sendServer(SlskMessages.setListenPort(announcedPort), "SetListenPort \(announcedPort)")
    }

    private func dropRouterPort() {
        mapRound += 1
#if canImport(dnssd)
        portMap?.stop(); portMap = nil
#endif
        diag.mappedPort = 0
    }

    private func serverClosed(_ why: String) {
        server = nil; addressQueries.removeAll()                // the answers will not come any more
        searchUntil = .distantPast
        guard wantOnline else { return }
        setState(.failed(why))
        let delay = backoff; backoff = min(60, backoff * 2)
        log.add("·", "Reconnecting in \(Int(delay)) s")
        q.asyncAfter(deadline: .now() + delay) { self.openServer() }
    }

    private func sendServer(_ f: SlskFrame, _ note: String) {
        guard let s = server, state.isOnline else { return }
        log.add("→", note); s.send(f)
    }

    private func serverData(_ d: Data) {
        for f in serverParser.feed(d) { serverFrame(f) }
        if serverParser.failed { server?.close() }
    }

    private func serverFrame(_ f: SlskFrame) {
        switch f.code {
        case SlskCode.login:
            guard let r = SlskLoginResult.parse(f) else { return }
            if r.success {
                backoff = config.reconnectBase; setState(.online(r.greeting)); log.add("←", "Login accepted")
                server?.send(SlskMessages.setListenPort(announcedPort)); server?.send(SlskMessages.setStatus(2))
                let c = config.sharing ? SlskShares.counts(shares) : (0, 0)
                server?.send(SlskMessages.sharedFoldersFiles(folders: c.0, files: c.1)); server?.send(SlskMessages.haveNoParent(true))
                log.add("→", "SetListenPort \(announcedPort), SetStatus online, SharedFoldersFiles, HaveNoParent")
                // our places in other people's queues may have gone with the old connection, so those files are asked for again
                for d in downloads { if case .queued = d.info.state { d.info.attempts = 0; d.info.state = .waiting } }
                pump()
            } else { wantOnline = false; setState(.failed(r.reason)); log.add("←", "Login refused: \(r.reason)"); server?.close() }
        case SlskCode.getPeerAddress:
            guard let a = SlskPeerAddress.parse(f) else { return }
            log.add("←", "PeerAddress \(a.user) \(a.host):\(a.port)")
            addressQueries.remove(a.user)
            if let ws = addressWaiters[a.user] { addressWaiters[a.user] = nil; for w in ws { w(a.host != "0.0.0.0" && a.port != 0 ? (a.host, a.port) : nil) } }
            guard waiters[a.user] != nil else { return }
            if a.host != "0.0.0.0", a.port != 0 { openPeer(user: a.user, host: a.host, port: a.port) }
            else if let t = dialing[a.user]?.token { noDirectRoute(a.user, t) }
        case SlskCode.cantConnectToPeer:
            var r = SlskReader(f.payload)
            guard let t = r.u32(), let u = pendingConnect[t], dialing[u]?.token == t else { return }
            log.add("←", "CantConnectToPeer \(u)")
            dialing[u]?.noRelay = true
            if dialing[u]?.noDirect == true { giveUp(u, t) }
        case SlskCode.connectToPeer:
            guard let c = SlskConnectToPeer.parse(f) else { return }
            log.add("←", "ConnectToPeer \(c.user) \(c.type) \(c.host):\(c.port)")
            diag.relayRequests += 1; dirty = true
            if store.isBanned(c.user) { return }
            // they cannot reach us: we open the link and pierce their firewall
            let wanted = c.type == "F" || (c.type == "P" && busyUsers().contains(c.user))
            DispatchQueue.global(qos: .utility).async {
                _ = self.loop.connect(host: c.host, port: c.port, label: "\(c.type) \(c.user)") { l in
                    let p = self.makePeer(l, user: c.user, type: c.type, host: c.host, port: c.port, ready: true)
                    l.isProtected = wanted
                    l.onConnect = { [weak self, unowned l] in
                        l.send(SlskMessages.pierceFirewall(token: c.token))
                        self?.q.async { self?.diag.relayConnected += 1; self?.dirty = true; if c.type == "P" { self?.peerReady(p) } }
                    }
                }
            }
        case SlskCode.privateMessage:
            var r = SlskReader(f.payload)
            if let id = r.u32(), r.u32() != nil, let u = r.string(), let m = r.string() { messages[u, default: []].append("\(u): \(m)"); server?.send(SlskMessages.ackPrivateMessage(id: id)); log.add("←", "PrivateMessage from \(u)"); dirty = true }
        case SlskCode.sayInRoom:
            var r = SlskReader(f.payload)
            if let room = r.string(), let u = r.string(), let m = r.string() { rooms[room, default: SlskRoomState(name: room, lines: [], users: 0)].lines.append("\(u): \(m)"); if rooms[room]!.lines.count > 200 { rooms[room]!.lines.removeFirst() }; dirty = true }
        case SlskCode.joinRoom:
            var r = SlskReader(f.payload)
            if let room = r.string() { let n = r.u32() ?? 0; rooms[room, default: SlskRoomState(name: room, lines: [], users: 0)].users = Int(n); log.add("←", "JoinRoom \(room) (\(n) users)"); dirty = true }
        case SlskCode.ping: break
        default: log.add("←", "server code \(f.code) (\(f.payload.count) bytes)")
        }
    }

    // MARK: peers

    /// Registers a peer link and hooks its callbacks right away (callable from any thread): later bytes are handed to the client queue in order, and the
    /// registration is queued ahead of them.
    private func makePeer(_ l: SlskLink, user: String?, type: String?, host: String = "", port: UInt16 = 0, ready: Bool = false) -> Peer {
        let p = Peer(l); p.user = user; p.type = type; p.host = host; p.port = port; p.ready = ready
        let id = l.id
        q.async { self.peers[id] = p }
        l.onData = { [weak self] d in self?.q.async { if let p = self?.peers[id] { self?.peerData(p, d) } } }
        l.onClose = { [weak self] why in self?.q.async { if let p = self?.peers[id] { self?.peerClosed(p, why) } } }
        return p
    }

    private func peerClosed(_ p: Peer, _ why: String?) {
        peers[p.link.id] = nil
        if let u = p.user, peerByUser[u] === p { peerByUser[u] = nil }
        if let d = p.dl, d.link === p.link { transferLinkLost(d) }
        if let w = p.writer { w.finish { _ in } }
    }

    private func peerReady(_ p: Peer) {
        p.ready = true
        guard let u = p.user else { return }
        peerByUser[u] = p
        if dialing.removeValue(forKey: u) != nil { addressQueries.remove(u) }
        let ws = waiters[u] ?? []; waiters[u] = nil
        for w in ws { w(p, nil) }
        // the person is here now: their songs need not sit out a retry wait
        for d in downloads where d.info.user == u { if case .retrying = d.info.state { d.info.state = .waiting; d.retryAt = nil } }
        pump()
    }

    /// People with a transfer wanted or under way, or being reached right now.
    private func busyUsers() -> Set<String> {
        var users = Set(waiters.keys)
        for d in downloads where d.info.state.isActive { users.insert(d.info.user); users.formUnion(d.asked.map(\.user)) }
        for u in uploads where u.info.state.isActive { users.insert(u.info.user) }
        return users
    }

    /// Links to those people are not closed to make room for others.
    private func shield() {
        let busy = busyUsers()
        for p in peers.values where p.type == "P" { p.link.isProtected = p.user.map { busy.contains($0) } ?? false }
    }

    /// Gives `done` a ready "P" link to `user`: an existing one, or a new one raced from both sides.
    private func ensurePeer(_ user: String, _ done: @escaping (Peer?, String?) -> Void) {
        if let p = peerByUser[user], p.ready, p.link.isOpen { done(p, nil); return }
        let first = waiters[user] == nil
        waiters[user, default: []].append(done)
        guard first else { return }
        if !addressQueries.contains(user) { addressQueries.insert(user); sendServer(SlskMessages.getPeerAddress(user), "GetPeerAddress \(user)") }
        let t = token(); pendingConnect[t] = user
        dialing[user] = (token: t, noDirect: false, noRelay: false)
        sendServer(SlskMessages.connectToPeer(token: t, user: user, type: "P"), "ConnectToPeer \(user) P token \(t)")
        q.asyncAfter(deadline: .now() + config.peerTimeout) {
            self.pendingConnect[t] = nil
            self.giveUp(user, t)
        }
    }

    /// Ends the attempt that carries `token`; a later attempt for the same person is left alone.
    private func giveUp(_ user: String, _ token: UInt32) {
        guard dialing[user]?.token == token else { return }
        dialing[user] = nil; pendingConnect[token] = nil; addressQueries.remove(user)      // unanswered: ask again next time
        let ws = waiters[user] ?? []; waiters[user] = nil
        for w in ws { w(nil, "Can't connect to \(user)") }
    }

    /// We cannot connect to them. The attempt fails at once only when the server has said they cannot connect to us either.
    private func noDirectRoute(_ user: String, _ token: UInt32) {
        guard dialing[user]?.token == token else { return }
        dialing[user]?.noDirect = true
        if dialing[user]?.noRelay == true { giveUp(user, token) }
    }

    private func openPeer(user: String, host: String, port: UInt16) {
        let token = dialing[user]?.token ?? 0
        DispatchQueue.global(qos: .utility).async {
            let link = self.loop.connect(host: host, port: port, label: "P \(user)", timeout: self.config.peerTimeout) { l in
                let p = self.makePeer(l, user: user, type: "P", host: host, port: port)
                l.isProtected = true
                var connected = false                           // only touched on the network thread
                let closed = l.onClose
                l.onClose = { [weak self] why in
                    closed?(why)
                    if !connected { self?.q.async { self?.noDirectRoute(user, token) } }
                }
                l.onConnect = { [weak self, unowned l] in
                    connected = true
                    l.send(SlskMessages.peerInit(user: self?.config.username ?? "", type: "P", token: 0))
                    self?.q.async { self?.log.add("→", "PeerInit P to \(user)"); self?.peerReady(p) }
                }
            }
            if link == nil { self.q.async { self.noDirectRoute(user, token) } }
        }
    }

    private func peerData(_ p: Peer, _ d: Data) {
        if p.type == "F" { fileData(p, d); return }
        if p.type == nil {
            // the opening message: length, one-byte code, fields
            p.buf.append(d)
            guard p.buf.count >= 5 else { return }
            let len = Int(p.buf.u32(at: 0))
            guard len >= 1, len < 4096 else { p.link.close(); return }
            guard p.buf.count >= 4 + len else { return }
            var r = SlskReader(Data(p.buf[(p.buf.startIndex + 4)..<(p.buf.startIndex + 4 + len)]))
            let rest = Data(p.buf.dropFirst(4 + len)); p.buf = Data()
            switch r.u8() {
            case SlskCode.pierceFirewall:
                guard let t = r.u32() else { p.link.close(); return }
                if let u = pendingConnect[t] { pendingConnect[t] = nil; p.user = u; p.type = "P"; log.add("←", "PierceFirewall from \(u)"); peerReady(p) }
                else { p.type = "F"; p.user = nil; p.link.isProtected = true; log.add("←", "PierceFirewall for a file link") }
            case SlskCode.peerInit:
                guard let u = r.string(), let t = r.string(), r.u32() != nil else { p.link.close(); return }
                p.user = u; p.type = t; log.add("←", "PeerInit \(t) from \(u)")
                if t == "P" { peerReady(p) } else if t == "F" { p.link.isProtected = true }
            default: p.link.close(); return
            }
            if !rest.isEmpty { peerData(p, rest) }
            return
        }
        for f in p.parser.feed(d) { peerFrame(p, f) }
        if p.parser.failed { p.link.close() }
    }

    private func peerFrame(_ p: Peer, _ f: SlskFrame) {
        let user = p.user ?? "?"
        switch f.code {
        case SlskCode.fileSearchResponse:
            // unpacking an answer nobody waits for would cost time for nothing
            guard Date() < searchUntil || Date() < findUntil else { return }
            let token = searchToken
            decodeQueue.async {
                guard let r = SlskSearchResponse.parse(f) else {
                    self.q.async { self.diag.responsesUnreadable += 1; self.log.add("·", "A search result from \(user) could not be read (\(f.payload.count) bytes)"); self.dirty = true }
                    return
                }
                self.q.async { self.diag.responsesRead += 1; self.take(r, current: token) }
            }
        case SlskCode.placeInQueue:
            var r = SlskReader(f.payload)
            if let path = r.string(), let place = r.u32(), let d = downloads.first(where: { $0.info.user == user && $0.info.path == path }), case .queued = d.info.state {
                d.placedAt = Date(); d.info.state = .queued(place: Int(place)); log.add("←", "PlaceInQueue \(place) for \(path)"); dirty = true
            }
        case SlskCode.uploadDenied:
            var r = SlskReader(f.payload)
            if let path = r.string(), let why = r.string() {
                log.add("←", "UploadDenied \(why)")
                if let d = downloads.first(where: { $0.info.user == user && $0.info.path == path && $0.info.state.isActive }) { fail(d, why, final: why == "File not shared." || why == "Banned", theirs: true) }
                else { refused(user, path) }
            }
        case SlskCode.uploadFailed:
            var r = SlskReader(f.payload)
            if let path = r.string() {
                log.add("←", "UploadFailed")
                if let d = downloads.first(where: { $0.info.user == user && $0.info.path == path && $0.info.state.isActive }) { fail(d, "The other side failed the upload", final: false, theirs: true) }
                else { refused(user, path) }
            }
        case SlskCode.transferRequest:
            guard let t = SlskTransferRequest.parse(f) else { return }
            log.add("←", "TransferRequest dir \(t.direction) \(t.path)")
            if t.direction == 1, let d = downloads.first(where: { $0.info.user == user && $0.info.path == t.path && $0.info.state.isActive }) ?? takeOver(user, t.path) {
                d.token = t.token
                if let s = t.size { d.info.size = s }
                if Date() < pausedUntil { p.link.send(SlskMessages.transferResponse(token: t.token, allowed: false, reason: "Queued")); return }
                d.info.state = .connecting; d.contacting = false
                p.link.send(SlskMessages.transferResponse(token: t.token, allowed: true)); log.add("→", "TransferResponse allowed"); dirty = true
                // the file link should open now; without it the download would hold its slot for good
                q.asyncAfter(deadline: .now() + config.peerTimeout * 3) { if d.token == t.token, d.info.state == .connecting { self.fail(d, "The other side did not open the file link", final: false, quick: true) } }
            } else {
                p.link.send(SlskMessages.transferResponse(token: t.token, allowed: false, reason: "Cancelled"))
            }
        case SlskCode.transferResponse:
            guard let r = SlskTransferResponse.parse(f) else { return }
            if let u = uploads.first(where: { $0.token == r.token }) {
                if r.allowed { startUpload(u, via: p) } else { u.info.state = .needsAttention(r.reason ?? "Refused"); dirty = true; scheduleUploads() }
            }
        case SlskCode.queueUpload:
            var r = SlskReader(f.payload)
            guard let path = r.string() else { return }
            log.add("←", "QueueUpload \(path) from \(user)")
            queueUpload(from: user, path: path, via: p)
        case SlskCode.placeInQueueRequest:
            var r = SlskReader(f.payload)
            if let path = r.string(), let i = uploads.filter({ $0.info.state == .waiting }).firstIndex(where: { $0.info.user == user && $0.info.path == path }) { p.link.send(SlskMessages.placeInQueue(path: path, place: UInt32(i + 1))) }
        case SlskCode.sharedFileListResponse:
            decodeQueue.async {
                guard let list = SlskShares.parseList(f) else { return }
                self.q.async { self.browsed[user] = Array(list.prefix(Self.rowCap * 4)); self.log.add("←", "Share list of \(user): \(list.count) files"); self.dirty = true }
            }
        case SlskCode.sharedFileListRequest:
            log.add("←", "SharedFileListRequest from \(user)")
            if config.sharing {
                if shareList == nil { shareList = SlskShares.listResponse(shares) }
                p.link.send(shareList!)
            } else { p.link.send(SlskShares.listResponse([])) }
        default: log.add("←", "peer code \(f.code) from \(user)")
        }
    }

    // MARK: search results

    private func take(_ r: SlskSearchResponse, current: UInt32) {
        if asks[r.token] != nil { if !store.isBanned(r.user) { asks[r.token]?.append(r) }; return }
        if let d = finding[r.token] { d.found += sources(of: d.info, in: [r]); return }
        guard r.token == searchToken, Date() < searchUntil, !store.isBanned(r.user) else { return }
        lastAnswer = Date(); resultsVersion += 1; dirty = true
        // the same people answer again when a search is repeated
        var have = Set(responses.lazy.filter { $0.user == r.user }.flatMap(\.files).map(\.path))
        var r = r
        r.files = Array(r.files.filter { have.insert($0.path).inserted }.prefix(max(0, Self.rowCap - rowCount)))
        guard !r.files.isEmpty else { return }
        rowCount += r.files.count; responses.append(r)
    }

    // MARK: downloads

    private func persist(_ i: SlskTransferInfo, dest: URL) {
        let st: String
        switch i.state { case .finished: st = "finished"; case .needsAttention: st = "attention"; default: st = "waiting" }
        var reason = ""; if case .needsAttention(let r) = i.state { reason = r }
        store.save(SlskStore.Saved(id: i.id, kind: i.kind.rawValue, user: i.user, path: i.path, size: i.size, done: i.done, state: st, reason: reason, dest: dest.path))
    }

    /// Restores the queue saved by an earlier run; unfinished downloads wait to start again from their `.part` files.
    public func restoreQueue() {
        q.async {
            for s in self.store.load() where s.kind == "download" && s.state != "finished" {
                let part = self.config.incompleteDir.appendingPathComponent(SlskPaths.partName(user: s.user, remote: s.path))
                let have = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? UInt64) ?? 0
                let st: SlskTransferState = s.state == "attention" ? .needsAttention(s.reason) : .waiting
                let info = SlskTransferInfo(id: s.id, kind: .download, user: s.user, path: s.path, size: s.size, done: min(have, s.size), state: st, speed: 0, attempts: 0)
                self.nextTransferID = max(self.nextTransferID, s.id + 1)
                self.downloads.append(Download(info: info, dest: URL(fileURLWithPath: s.dest), part: part))
            }
            self.dirty = true; self.pump()
        }
    }

    /// Asks for every waiting download. The people sending decide when each one starts, so a slow sender never keeps the rest from being asked for.
    private func pump() {
        // begin() can finish at once over an open link and come back here: the loop below is already on it
        guard !pumping else { return }
        shield()
        guard state.isOnline, Date() >= pausedUntil else { dirty = true; return }
        pumping = true; defer { pumping = false }
        var calling = Set(downloads.filter { $0.contacting && $0.info.state == .connecting }.map(\.info.user))
        for d in downloads {
            if case .retrying = d.info.state { if let at = d.retryAt, Date() < at { continue } }
            else if d.info.state != .waiting { continue }
            let user = d.info.user
            // someone already linked or being reached takes all their songs along
            guard calling.contains(user) || waiters[user] != nil || peerByUser[user]?.link.isOpen == true || calling.count < config.maxContacting else { continue }
            begin(d)
            if d.contacting { calling.insert(user) }
        }
        dirty = true
    }

    private func begin(_ d: Download) {
        d.info.state = .connecting; d.contacting = true; d.info.attempts += 1; dirty = true
        let user = d.info.user
        ensurePeer(user) { [self] p, why in
            // cancelled, or their offer for the file arrived first: nothing left to ask
            let stillWanted = d.contacting && d.info.state == .connecting
            d.contacting = false
            guard stillWanted else { return }
            guard let p else { fail(d, why ?? "Can't connect", final: false, quick: true); return }
            p.link.send(SlskMessages.queueUpload(d.info.path)); log.add("→", "QueueUpload \(d.info.path)")
            d.info.state = .queued(place: nil); d.checkedAt = Date(); dirty = true
            pump()                                              // there is room to reach the next person
            q.asyncAfter(deadline: .now() + 3) { if case .queued = d.info.state, p.link.isOpen { p.link.send(SlskMessages.placeInQueueRequest(d.info.path)) } }
        }
    }

    /// `quick` marks a mere connection problem: the first two tries after one come sooner. `theirs` marks a problem someone else with the file may not have.
    private func fail(_ d: Download, _ why: String, final: Bool, quick: Bool = false, theirs: Bool = false) {
        d.link?.close(); d.link = nil; d.token = nil; d.contacting = false
        if final || d.info.attempts >= config.maxAttempts {
            if quick || theirs, let next = d.asked.first ?? sources(for: d).first {
                d.tried.insert(d.info.user)
                change(d, to: next); d.info.state = .waiting
            } else { d.info.state = .needsAttention(why) }
        }
        else {
            d.info.state = .retrying(why)
            // in units of retryBase: quick ones 0.4, 1, 2, 4... (2 s, 5 s, 10 s...), others 1, 2, 4...
            let step: Double
            if quick && d.info.attempts <= 1 { step = 0.4 }
            else { step = pow(2, Double(d.info.attempts - (quick ? 2 : 1))) }
            let delay = min(config.retryCap, config.retryBase * step); d.retryAt = Date().addingTimeInterval(delay)
            q.asyncAfter(deadline: .now() + delay) { if case .retrying = d.info.state { self.pump() } }
        }
        persist(d.info, dest: d.dest); dirty = true; pump()
    }

    // MARK: other people with the same file

    /// "01 - Artist - Song.flac" and "1. song.flac" both give "song" at the end.
    static func plainName(_ name: String) -> String {
        let letters = (name as NSString).deletingPathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        return String(letters.drop { $0.isNumber })
    }

    /// The same number of bytes and the same title: the same file in practice, however it was renamed.
    private func sources(of i: SlskTransferInfo, in answers: [SlskSearchResponse]) -> [Source] {
        let name = i.name.lowercased(), plain = Self.plainName(i.name), ext = (name as NSString).pathExtension
        func same(_ f: SlskFileResult) -> Bool {
            guard f.size == i.size else { return false }
            let other = f.name.lowercased()
            if other == name { return true }
            let p = Self.plainName(other)
            return !p.isEmpty && !plain.isEmpty && (other as NSString).pathExtension == ext && (p.hasSuffix(plain) || plain.hasSuffix(p))
        }
        return answers.compactMap { r in
            guard r.user != i.user, r.user != config.username, let f = r.files.first(where: same) else { return nil }
            return Source(user: r.user, path: f.path, speed: Double(r.speed), free: r.freeSlot, queue: Int(r.queueLength))
        }
    }

    /// Who can still be asked, the most promising first.
    private func sources(for d: Download) -> [Source] {
        var out: [String: Source] = [:]
        for s in d.found + sources(of: d.info, in: responses) { out[s.user] = s }
        let moving = d.info.state == .transferring
        return out.values.filter { s in
            s.user != d.info.user && !d.tried.contains(s.user) && !d.asked.contains { $0.user == s.user } && !store.isBanned(s.user) && (!moving || s.free && isWorthMoving(d, to: s))
        }.sorted { a, b in
            if a.free != b.free { return a.free }
            if !a.free, a.queue != b.queue { return a.queue < b.queue }
            return a.speed != b.speed ? a.speed > b.speed : a.user < b.user
        }
    }

    /// Starting over with someone else pays when it should take less than half the time that is left here.
    private func isWorthMoving(_ d: Download, to s: Source) -> Bool {
        let left = Double(d.info.size - min(d.info.done, d.info.size))
        return d.info.speed < config.slowSpeed && Double(d.info.size) / s.speed * 2 < left / max(d.info.speed, 1)
    }

    private func isStuck(_ d: Download) -> Bool {
        switch d.info.state {
        case .queued, .retrying: true
        case .transferring: d.info.speed < config.slowSpeed
        default: false
        }
    }

    private func watch(_ d: Download) {
        guard state.isOnline, Date() >= pausedUntil else { d.stuckSince = nil; return }
        checkQueue(d)
        guard isStuck(d) else {
            // between two tries the clock runs on
            if d.info.state != .connecting, d.info.state != .waiting { d.stuckSince = nil }
            return
        }
        guard let since = d.stuckSince else { d.stuckSince = Date(); return }
        guard Date().timeIntervalSince(since) > config.slowAfter else { return }
        d.stuckSince = Date()
        lookElsewhere(d)
    }

    /// Whether there is room to reach one more person.
    private func canReach(_ user: String) -> Bool { peerByUser[user]?.link.isOpen == true || waiters[user] != nil || waiters.count < config.maxContacting }

    /// A program that was restarted forgets its queue without a word, so a download without a sign of life is asked for again.
    private func checkQueue(_ d: Download) {
        guard case .queued = d.info.state, Date().timeIntervalSince(d.checkedAt) > config.queueCheck, canReach(d.info.user) else { return }
        d.checkedAt = Date()
        let user = d.info.user
        ensurePeer(user) { [self] p, why in
            guard case .queued = d.info.state, d.info.user == user else { return }
            guard let p else { fail(d, why ?? "Can't connect", final: false, quick: true); return }
            let asked = Date()
            p.link.send(SlskMessages.placeInQueueRequest(d.info.path))
            q.asyncAfter(deadline: .now() + 10) {
                guard case .queued = d.info.state, d.info.user == user, d.placedAt < asked, p.link.isOpen else { return }
                p.link.send(SlskMessages.queueUpload(d.info.path)); self.log.add("→", "QueueUpload \(d.info.path)")
            }
        }
    }

    /// Asks two more people. The download stays where it is until one of them starts sending, so nothing is lost if they never do.
    private func lookElsewhere(_ d: Download) {
        guard state.isOnline, Date() >= pausedUntil, isStuck(d) else { return }
        let next = sources(for: d).prefix(max(0, min(2, 6 - d.asked.count)))
        if next.isEmpty { findSources(d); return }
        for s in next where canReach(s.user) {
            d.asked.append(s); dirty = true
            ensurePeer(s.user) { [self] p, _ in
                guard d.asked.contains(where: { $0.user == s.user }) else { return }
                guard let p else { d.asked.removeAll { $0.user == s.user }; d.tried.insert(s.user); dirty = true; return }
                p.link.send(SlskMessages.queueUpload(s.path)); log.add("→", "Asking \(s.user) for \(d.info.name) too")
            }
        }
    }

    /// Searches the network for the file by its name. The answers never show among the listener's own results.
    private func findSources(_ d: Download) {
        guard d.asked.count < 6, Date().timeIntervalSince(lastFind) > config.searchGap, Date().timeIntervalSince(d.searchedAt ?? .distantPast) > 600 else { return }
        let words = Self.searchWords(d.info.path)
        guard !words.isEmpty else { return }
        lastFind = Date(); d.searchedAt = Date(); findUntil = max(findUntil, Date().addingTimeInterval(60))
        let t = token(); finding[t] = d
        sendServer(SlskMessages.fileSearch(token: t, query: words), "Looking for others with \(d.info.name), token \(t)")
        for wait in [4.0, 15] { q.asyncAfter(deadline: .now() + min(wait, config.slowAfter)) { self.lookElsewhere(d) } }
        q.asyncAfter(deadline: .now() + 45) { self.finding[t] = nil }
    }

    /// The words of a file's name; its folder helps when the name says too little ("01 Intro").
    static func searchWords(_ path: String) -> String {
        let parts = path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).map(String.init)
        func words(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init) }
        var name = words(((parts.last ?? "") as NSString).deletingPathExtension)
        while let first = name.first, name.count > 1, first.count <= 3, first.allSatisfy(\.isNumber) { name.removeFirst() }
        if name.count < 3, parts.count > 1 { name += words(parts[parts.count - 2]) }
        return name.prefix(8).joined(separator: " ")
    }

    /// Someone asked besides the sender said no.
    private func refused(_ user: String, _ path: String) {
        for d in downloads where d.asked.contains(where: { $0.user == user && $0.path == path }) {
            d.asked.removeAll { $0.user == user }; d.tried.insert(user); dirty = true
        }
    }

    /// The first of the people asked to offer the file gets to send it.
    private func takeOver(_ user: String, _ path: String) -> Download? {
        guard let d = downloads.first(where: { $0.asked.contains { $0.user == user && $0.path == path } }), let s = d.asked.first(where: { $0.user == user }) else { return nil }
        d.asked.removeAll { $0.user == user }
        guard d.info.state.isActive, d.info.state != .connecting || d.contacting, d.info.state != .transferring || isWorthMoving(d, to: s) else { return nil }
        if d.info.state == .transferring { d.tried.insert(d.info.user) }
        else { d.found.append(Source(user: d.info.user, path: d.info.path, speed: 0, free: false, queue: .max)) }
        change(d, to: s)
        return d
    }

    /// The new file starts from the beginning:
    /// two files of one name and size can still differ.
    private func change(_ d: Download, to s: Source) {
        log.add("·", "\(d.info.name) moves from \(d.info.user) to \(s.user)")
        d.asked.removeAll { $0.user == s.user }
        let old = d.part, link = d.link
        d.link = nil; d.stuckSince = nil; d.retryAt = nil
        if let p = peers.values.first(where: { $0.dl === d }), let w = p.writer {
            p.writer = nil; p.dl = nil
            w.finish { _ in try? FileManager.default.removeItem(at: old) }
        } else { try? FileManager.default.removeItem(at: old) }
        link?.close()
        d.info.user = s.user; d.info.path = s.path; d.info.done = 0; d.info.speed = 0; d.info.attempts = 0
        d.part = config.incompleteDir.appendingPathComponent(SlskPaths.partName(user: s.user, remote: s.path))
        persist(d.info, dest: d.dest)
    }

    private func transferLinkLost(_ d: Download) {
        guard d.info.state == .transferring || d.info.state == .connecting else { return }
        if d.info.done >= d.info.size, d.info.size > 0 { return }
        fail(d, "Connection lost", final: false, quick: true)
    }

    private func fileData(_ p: Peer, _ d: Data) {
        // first four bytes: the transfer token; then we answer with the offset and the data follows
        var data = d
        if p.dl == nil {
            p.buf.append(data); data = Data()
            guard p.buf.count >= 4 else { return }
            let t = p.buf.u32(at: 0)
            guard let dl = downloads.first(where: { $0.token == t && $0.info.state == .connecting }) else { log.add("·", "File link for an unknown transfer"); p.link.close(); return }
            data = Data(p.buf.dropFirst(4)); p.buf = Data()
            let have = (try? FileManager.default.attributesOfItem(atPath: dl.part.path)[.size] as? UInt64) ?? 0
            let offset = min(have, dl.info.size)
            guard let w = SlskFileWriter(url: dl.part) else { fail(dl, "Can't write to the incomplete folder", final: true); p.link.close(); return }
            p.dl = dl; p.writer = w; p.fileToken = t; p.received = 0; p.expected = dl.info.size - offset
            dl.link = p.link; dl.info.done = offset; dl.info.state = .transferring
            // whoever offers it later is turned down, but can be asked again should this one turn out slow
            dl.found += dl.asked; dl.asked = []; dl.stuckSince = nil
            var o = SlskWriter(); o.u64(offset); p.link.send(o.data); log.add("→", "File offset \(offset)")
            applyPause(); dirty = true
        }
        guard let dl = p.dl, dl.link === p.link, !data.isEmpty || p.expected == 0 else { return }
        let take = min(UInt64(data.count), p.expected - p.received)
        if take > 0 {
            let part = take == UInt64(data.count) ? data : data.prefix(Int(take))
            p.received += take; dl.info.done += take; dl.windowBytes += take
            let link = p.link
            p.writer?.append(Data(part)) { [weak self] in self?.q.async { if let w = p.writer, w.pendingBytes < 1_000_000, Date() >= (self?.pausedUntil ?? .distantPast) { link.readPaused = false } } }
            if p.writer!.pendingBytes > 4_000_000 { link.readPaused = true }
        }
        if p.received >= p.expected { completeDownload(dl, p) }
    }

    private func completeDownload(_ dl: Download, _ p: Peer) {
        guard let w = p.writer else { return }
        p.writer = nil; p.dl = nil
        let part = dl.part, want = dl.info.size, verify = config.verifyFile
        // checking the file decodes it, which takes a while: that happens here on the disk queue, so the other transfers go on
        w.finish { ok in
            let size = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? UInt64) ?? 0
            let readable = ok && size == want ? verify?(part) ?? true : true
            self.q.async {
            p.link.close()
            guard dl.info.state == .transferring else { return }        // cancelled meanwhile
            guard ok else { self.fail(dl, "Disk error", final: true); return }
            guard size == want else {
                try? FileManager.default.removeItem(at: dl.part)
                dl.info.done = 0; self.fail(dl, "Size does not match (\(size) of \(dl.info.size) bytes)", final: false); return
            }
            if !readable { try? FileManager.default.removeItem(at: dl.part); self.fail(dl, "Not a readable audio file", final: true, theirs: true); return }
            // the finished file appears in the downloads folder in one step
            var dest = dl.dest; var n = 2
            try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let stem = dest.deletingPathExtension().lastPathComponent, ext = dest.pathExtension
            while FileManager.default.fileExists(atPath: dest.path) { dest = dl.dest.deletingLastPathComponent().appendingPathComponent("\(stem) (\(n))" + (ext.isEmpty ? "" : ".\(ext)")); n += 1 }
            if rename(dl.part.path, dest.path) != 0 { self.fail(dl, "Could not move the file into place", final: true); return }
            dl.dest = dest; dl.info.state = .finished; dl.info.done = dl.info.size; dl.link = nil
            self.store.addHistory(kind: "download", user: dl.info.user, path: dl.info.path, size: dl.info.size)
            self.persist(dl.info, dest: dest); self.log.add("·", "Finished \(dl.info.name)")
            self.onDownloaded?(dl.info, dest); self.dirty = true; self.pump()
        } }
    }

    private func applyPause() {
        let paused = Date() < pausedUntil
        for p in peers.values where p.dl != nil { p.link.readPaused = paused }
        dirty = true
        if paused && pausedUntil != .distantFuture { q.asyncAfter(deadline: .now() + max(0.05, pausedUntil.timeIntervalSinceNow + 0.05)) { self.applyPause(); self.pump() } }
        else if !paused { pump(); scheduleUploads() }
    }

    // MARK: uploads

    private func queueUpload(from user: String, path: String, via p: Peer) {
        guard config.sharing else { p.link.send(SlskMessages.uploadDenied(path: path, reason: "File not shared.")); return }
        if store.isBanned(user) { p.link.send(SlskMessages.uploadDenied(path: path, reason: "Banned")); return }
        guard let f = shareByPath[path], FileManager.default.fileExists(atPath: f.localPath) else { p.link.send(SlskMessages.uploadDenied(path: path, reason: "File not shared.")); return }
        if uploads.contains(where: { $0.info.user == user && $0.info.path == path && $0.info.state.isActive }) { return }
        let info = SlskTransferInfo(id: nextTransferID, kind: .upload, user: user, path: path, size: f.size, done: 0, state: .waiting, speed: 0, attempts: 0)
        nextTransferID += 1; uploads.append(Upload(info: info, local: f.localPath)); dirty = true
        scheduleUploads()
    }

    /// Takes the next waiting upload in round-robin order over users, while a slot is free.
    private func scheduleUploads() {
        shield()
        let slots = playbackGuard ? 1 : config.uploadSlots
        guard Date() >= pausedUntil else { return }
        while uploads.filter({ $0.info.state == .connecting || $0.info.state == .transferring }).count < slots {
            let waiting = uploads.filter { $0.info.state == .waiting }
            guard !waiting.isEmpty else { return }
            let users = Array(Set(waiting.map(\.info.user))).sorted()
            uploadCursor = (uploadCursor + 1) % users.count
            let u = waiting.first { $0.info.user == users[uploadCursor] }!
            u.info.state = .connecting; u.token = token(); dirty = true
            q.asyncAfter(deadline: .now() + config.peerTimeout * 3) { self.uploadFailed(u, "No answer from \(u.info.user)", from: .connecting) }      // frees the slot
            ensurePeer(u.info.user) { [self] p, _ in
                guard u.info.state == .connecting else { return }
                guard let p else { uploadFailed(u, "Can't connect to \(u.info.user)", from: .connecting); return }
                p.link.send(SlskMessages.transferRequest(direction: 1, token: u.token, path: u.info.path, size: u.info.size)); log.add("→", "TransferRequest upload \(u.info.path)")
            }
        }
    }

    /// Ends an upload that is still in the state it is expected to be in, and gives its slot to the next one.
    private func uploadFailed(_ u: Upload, _ why: String, from expected: SlskTransferState) {
        guard u.info.state == expected else { return }
        u.info.state = .needsAttention(why); u.link?.close(); u.link = nil; dirty = true; scheduleUploads()
    }

    private func startUpload(_ u: Upload, via p: Peer) {
        guard u.info.state == .connecting else { return }
        if p.host.isEmpty || p.port == 0 {
            // the peer reached us first: ask the server where it listens
            addressWaiters[u.info.user, default: []].append { [self] a in
                guard let a else { uploadFailed(u, "No address for \(u.info.user)", from: .connecting); return }
                openUploadLink(u, host: a.0, port: a.1)
            }
            sendServer(SlskMessages.getPeerAddress(u.info.user), "GetPeerAddress \(u.info.user)")
            return
        }
        openUploadLink(u, host: p.host, port: p.port)
    }

    private func openUploadLink(_ u: Upload, host: String, port: UInt16) {
        guard u.info.state == .connecting else { return }
        let user = u.info.user, token = u.token, me = config.username
        DispatchQueue.global(qos: .utility).async {
            let l = self.loop.connect(host: host, port: port, label: "F \(user)") { l in
                let fp = Peer(l), id = l.id; fp.type = "F"; fp.user = user; fp.fileToken = token
                l.isProtected = true
                self.q.async { self.peers[id] = fp; u.link = l }
                var offsetBuf = Data(), started = false
                l.onData = { [unowned l] d in
                    guard !started else { return }
                    offsetBuf.append(d)
                    guard offsetBuf.count >= 8 else { return }
                    var r = SlskReader(offsetBuf); let off = r.u64() ?? 0; started = true
                    self.q.async { [l] in self.sendFile(u, over: l, from: off) }
                }
                // once the file is moving, sendFile notices a lost link itself: it knows whether the last byte had gone out
                l.onClose = { [weak self] _ in self?.q.async { self?.peers[id] = nil; if u.token == token { self?.uploadFailed(u, "Connection lost", from: .connecting) } } }
                l.onConnect = { [unowned l] in l.send(SlskMessages.peerInit(user: me, type: "F", token: 0)); var w = SlskWriter(); w.u32(token); l.send(w.data) }
            }
            if l == nil { self.q.async { self.uploadFailed(u, "Can't connect to \(user)", from: .connecting) } }
        }
    }

    private func sendFile(_ u: Upload, over l: SlskLink, from offset: UInt64) {
        guard u.info.state == .connecting, u.link === l else { l.close(); return }
        u.info.state = .transferring; u.info.done = offset; dirty = true
        let limit = config.uploadLimit, size = u.info.size
        DispatchQueue(label: "slsk.upload", qos: .utility).async {
            guard let h = FileHandle(forReadingAtPath: u.local) else { self.q.async { self.uploadFailed(u, "File missing", from: .transferring) }; return }
            defer { try? h.close() }
            try? h.seek(toOffset: offset)
            var sent = offset
            var why = "The file is shorter than it was"
            while sent < size {
                let chunk = (try? h.read(upToCount: Int(min(64 * 1024, size - sent)))) ?? Data()
                if chunk.isEmpty { break }
                while l.queuedBytes > 1_000_000, l.isOpen { Thread.sleep(forTimeInterval: 0.01) }
                guard l.send(chunk) else { why = "Connection lost"; break }
                sent += UInt64(chunk.count)
                self.q.async { u.info.done = sent; u.windowBytes += UInt64(chunk.count) }
                if limit > 0 { Thread.sleep(forTimeInterval: Double(chunk.count) / Double(limit)) }
            }
            while l.queuedBytes > 0, l.isOpen { Thread.sleep(forTimeInterval: 0.01) }
            let whole = sent >= size && l.queuedBytes == 0
            if sent >= size { why = "Connection lost" }
            self.q.async {
                guard whole else { self.uploadFailed(u, why, from: .transferring); return }
                guard u.info.state == .transferring else { return }
                u.info.state = .finished; u.info.done = size; u.link = nil
                self.store.addHistory(kind: "upload", user: u.info.user, path: u.info.path, size: u.info.size)
                self.dirty = true; self.scheduleUploads()
            }
            l.closeWhenFlushed()
        }
    }

    // MARK: snapshots

    /// Starts the 4 Hz publisher; call once after setting `onSnapshot`.
    public func startPublishing() {
        q.async {
            guard self.timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: self.q)
            t.schedule(deadline: .now() + 0.25, repeating: 0.25)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume(); self.timer = t
        }
    }

    private func tick() {
        // speeds over the last interval
        var down = 0.0, up = 0.0
        for d in downloads { let s = Double(d.windowBytes) / 0.25; d.info.speed = d.info.speed * 0.5 + s * 0.5; d.windowBytes = 0; if d.info.state == .transferring { down += d.info.speed } else { d.info.speed = 0 } }
        for u in uploads { let s = Double(u.windowBytes) / 0.25; u.info.speed = u.info.speed * 0.5 + s * 0.5; u.windowBytes = 0; if u.info.state == .transferring { up += u.info.speed } else { u.info.speed = 0 } }
        for d in downloads { watch(d) }
        if down != downSpeed || up != upSpeed { dirty = true }
        downSpeed = down; upSpeed = up
        if state.isOnline, Date().timeIntervalSince(lastPing) > 300 { lastPing = Date(); server?.send(SlskMessages.ping) }
        if let a = lastAnswer, Date() < searchUntil, Date().timeIntervalSince(a) > config.searchQuiet { searchUntil = .distantPast }
        let searching = Date() < searchUntil
        if searching != wasSearching { wasSearching = searching; dirty = true }
        if dirty { dirty = false; onSnapshot?(makeSnapshot()) }
    }

    private func makeSnapshot() -> SlskSnapshot {
        var s = SlskSnapshot()
        s.state = state; s.listenPort = listenPort
        s.downloads = downloads.map(\.info); s.uploads = uploads.map(\.info)
        s.downSpeed = downSpeed; s.upSpeed = upSpeed
        s.results = responses; s.resultCount = rowCount; s.resultsVersion = resultsVersion; s.searching = Date() < searchUntil; s.searchID = searchID
        s.rooms = rooms.values.sorted { $0.name < $1.name }; s.messages = messages; s.browsed = browsed
        diag.peerLinks = peers.count; s.diag = diag
        s.protectionPause = Date() < pausedUntil && pausedUntil != .distantFuture
        return s
    }

    /// For tests and shutdown.
    public func shutdown() {
        q.sync { self.wantOnline = false; self.attempt += 1; self.timer?.cancel(); self.timer = nil; self.server?.close(); self.dropRouterPort(); for p in self.peers.values { p.link.close() } }
        loop.stopListening(); loop.stop()
    }
    public var listeningPort: UInt16 { q.sync { listenPort } }
}
