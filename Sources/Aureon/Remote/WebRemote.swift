import Foundation
import Combine
import Network
import CryptoKit

// The phone remote: a small HTTP server for the local network, one page, and a handful of calls behind a paired token.
// The same server (`LANServer`) also carries the network player and direct streaming. Only private-network clients are answered.

struct HTTPRequest: Sendable {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]        // names in lower case
    var body: Data
    var remote = ""                      // the client's address

    enum Parsed { case incomplete, bad, ok(HTTPRequest) }
    static let maxHead = 16 << 10

    static func parse(_ data: Data, maxBody: Int = 64 << 10) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > maxHead ? .bad : .incomplete }
        guard end.lowerBound - data.startIndex <= maxHead else { return .bad }
        var lines = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ").map(String.init)
        guard first.count == 3, first[2].hasPrefix("HTTP/1."), first[1].hasPrefix("/") else { return .bad }
        var headers: [String: String] = [:]
        for l in lines {
            guard let i = l.firstIndex(of: ":") else { return .bad }
            let k = l[..<i].lowercased()
            if headers[k] != nil, k == "host" || k == "content-length" { return .bad }
            headers[k] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else { return .bad }
        var length = 0
        if let s = headers["content-length"] {
            guard let n = Int(s), n >= 0, n <= maxBody else { return .bad }
            length = n
        }
        guard data.endIndex - end.upperBound >= length else { return .incomplete }
        let target = first[1]
        var path = target, query: [String: String] = [:]
        if let q = target.firstIndex(of: "?") {
            path = String(target[..<q])
            for pair in target[target.index(after: q)...].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" }
                query[kv[0]] = kv.count > 1 ? kv[1] : ""
            }
        }
        return .ok(HTTPRequest(method: first[0], path: path, query: query, headers: headers, body: Data(data[end.upperBound..<(end.upperBound + length)])))
    }
}

struct HTTPReply: Sendable {
    var status = 200
    var headers: [(String, String)] = []
    var body = Data()
    /// A file to send in place of `body`: `offset` and `length` in bytes.
    var file: URL? = nil
    var offset: Int64 = 0
    var length: Int64 = 0

    static func status(_ s: Int) -> HTTPReply { HTTPReply(status: s) }
    static func data(_ d: Data, type: String, status: Int = 200) -> HTTPReply { HTTPReply(status: status, headers: [("Content-Type", type)], body: d) }
    static func json(_ o: [String: Any], status: Int = 200) -> HTTPReply {
        .data((try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8), type: "application/json", status: status)
    }

    var head: Data {
        let reason = [200: "OK", 206: "Partial Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
                      412: "Precondition Failed", 416: "Range Not Satisfiable", 429: "Too Many Requests", 500: "Internal Server Error", 503: "Service Unavailable"][status] ?? "OK"
        var h = "HTTP/1.1 \(status) \(reason)\r\n"
        for (k, v) in headers { h += "\(k): \(v)\r\n" }
        h += "Content-Length: \(file == nil ? Int64(body.count) : length)\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        return Data(h.utf8)
    }
}

/// Which addresses and names are accepted from the network.
enum LANGuard {
    static func isPrivate(_ address: String) -> Bool {
        var a = address.lowercased()
        if let p = a.firstIndex(of: "%") { a = String(a[..<p]) }
        if a.hasPrefix("::ffff:") { a = String(a.dropFirst(7)) }
        if a.contains(":") { return a == "::1" || ["fe8", "fe9", "fea", "feb", "fc", "fd"].contains { a.hasPrefix($0) } }
        let parts = a.split(separator: ".", omittingEmptySubsequences: false)
        let n = parts.compactMap { UInt8($0) }
        guard parts.count == 4, n.count == 4 else { return false }
        let (first, second) = (n[0], n[1])
        if first == 10 || first == 127 { return true }
        if first == 192 && second == 168 { return true }
        if first == 169 && second == 254 { return true }
        return first == 172 && (16...31).contains(second)
    }

    /// The Host header must name this Mac by a private address or a .local name: a public domain pointed at it (DNS rebinding) is refused.
    static func hostAllowed(_ host: String?, port: UInt16) -> Bool {
        guard var h = host?.lowercased(), h.hasSuffix(":\(port)") else { return false }
        h = String(h.dropLast(":\(port)".count))
        if h.hasPrefix("["), h.hasSuffix("]") { return isPrivate(String(h.dropFirst().dropLast())) }
        return h == "localhost" || h.hasSuffix(".local") || (!h.contains(":") && isPrivate(h))
    }

    /// A browser that sends an Origin must be on our own page.
    static func originAllowed(_ origin: String?, host: String?) -> Bool {
        guard let origin else { return true }
        return origin.lowercased() == "http://" + (host ?? "").lowercased()
    }

    /// Comparison that takes the same time wherever the texts differ.
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(SHA256.hash(data: Data(a.utf8))), y = Array(SHA256.hash(data: Data(b.utf8)))
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}

/// One request per connection, bounded sizes, private-network clients only.
final class LANServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPReply
    private let handler: Handler
    private let queue = DispatchQueue(label: "aureon.lanserver")
    private var listener: NWListener?
    private let lock = NSLock()
    private var open = 0
    private(set) var port: UInt16 = 0

    private final class Pending: @unchecked Sendable { var data = Data(); var complete = false }

    init(handler: @escaping Handler) { self.handler = handler }

    /// Listens on `preferred`, or on any free port when that one is taken.
    @discardableResult
    func start(preferred: UInt16 = 0) throws -> UInt16 {
        if preferred != 0, let p = try? listen(preferred) { return p }
        return try listen(0)
    }

    private func listen(_ wanted: UInt16) throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: wanted) ?? .any)
        let ready = DispatchSemaphore(value: 0)
        final class Failure: @unchecked Sendable { var error: Error? }
        let failure = Failure()
        l.stateUpdateHandler = { s in
            switch s { case .ready: ready.signal(); case .failed(let e): failure.error = e; ready.signal(); default: break }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, failure.error == nil, let p = l.port?.rawValue else {
            l.cancel(); throw failure.error ?? AureonError.message("the server did not start")
        }
        listener = l; port = p
        return p
    }

    func stop() { listener?.cancel(); listener = nil }

    static func address(of endpoint: NWEndpoint) -> String {
        guard case .hostPort(let h, _) = endpoint else { return "" }
        let s = "\(h)"
        return s.firstIndex(of: "%").map { String(s[..<$0]) } ?? s
    }

    private func accept(_ c: NWConnection) {
        let remote = Self.address(of: c.endpoint)
        lock.lock(); let room = open < 48; if room { open += 1 }; lock.unlock()
        guard room, LANGuard.isPrivate(remote) else {
            if room { lock.lock(); open -= 1; lock.unlock() }
            c.cancel(); return
        }
        c.stateUpdateHandler = { [weak self] st in
            switch st {
            case .cancelled:
                if let self { self.lock.lock(); self.open -= 1; self.lock.unlock() }
                c.stateUpdateHandler = nil
            case .failed: c.cancel()
            default: break
            }
        }
        c.start(queue: queue)
        let pending = Pending()
        queue.asyncAfter(deadline: .now() + 15) { [weak c] in if !pending.complete { c?.cancel() } }
        read(c, pending, remote: remote)
    }

    private func read(_ c: NWConnection, _ pending: Pending, remote: String) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, err in
            guard let self else { c.cancel(); return }
            if let data { pending.data.append(data) }
            switch HTTPRequest.parse(pending.data) {
            case .bad: pending.complete = true; self.send(c, .status(400), headOnly: false)
            case .ok(var req):
                pending.complete = true
                req.remote = remote
                let request = req, handler = self.handler
                Task { let reply = await handler(request); self.send(c, reply, headOnly: request.method == "HEAD") }
            case .incomplete:
                if err != nil || done { c.cancel(); return }
                self.read(c, pending, remote: remote)
            }
        }
    }

    private func send(_ c: NWConnection, _ r: HTTPReply, headOnly: Bool) {
        let handle = headOnly ? nil : r.file.flatMap { try? FileHandle(forReadingFrom: $0) }
        if !headOnly, r.file != nil, handle == nil { send(c, .status(404), headOnly: false); return }
        var first = r.head
        if !headOnly, r.file == nil { first += r.body }
        guard let handle else {
            c.send(content: first, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
            return
        }
        try? handle.seek(toOffset: UInt64(max(0, r.offset)))
        c.send(content: first, completion: .contentProcessed { [weak self] e in
            if e == nil, let self { self.pump(c, handle, left: r.length) } else { try? handle.close(); c.cancel() }
        })
    }

    private func pump(_ c: NWConnection, _ handle: FileHandle, left: Int64) {
        let chunk = left > 0 ? (try? handle.read(upToCount: Int(min(left, 256 << 10)))) ?? nil : nil
        guard let chunk, !chunk.isEmpty else {
            try? handle.close()
            c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
            return
        }
        c.send(content: chunk, completion: .contentProcessed { [weak self] e in
            if e == nil, let self { self.pump(c, handle, left: left - Int64(chunk.count)) } else { try? handle.close(); c.cancel() }
        })
    }
}

// MARK: - Pairing

/// The one-time code shown on the Mac. Wrong guesses are limited per client, and too many of them withdraw the code.
struct PairingGate {
    enum Outcome: Equatable { case ok, wrong, limited }
    static let lifetime: TimeInterval = 120
    private(set) var code: String?
    private var expires = Date.distantPast
    private var failures: [String: [Date]] = [:]
    private var wrongForCode = 0

    static func newCode() -> String { String(format: "%08d", Int.random(in: 0..<100_000_000)) }

    mutating func open(code: String = PairingGate.newCode(), now: Date = Date()) { self.code = code; expires = now.addingTimeInterval(Self.lifetime); wrongForCode = 0 }
    mutating func close() { code = nil }

    mutating func attempt(_ guess: String, from client: String, now: Date = Date()) -> Outcome {
        let recent = (failures[client] ?? []).filter { now.timeIntervalSince($0) < 60 }
        failures[client] = recent
        if recent.count >= 5 { return .limited }
        if let c = code, now < expires, LANGuard.same(guess, c) { code = nil; return .ok }
        failures[client] = recent + [now]
        wrongForCode += 1
        if wrongForCode >= 20 { code = nil }
        return .wrong
    }
}

struct PairedPhone: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var tokenHash: String
}

/// Paired phones, kept in a private file. Only a hash of each token is stored.
final class PhoneRegistry {
    private let url: URL
    private(set) var phones: [PairedPhone]

    init(url: URL) {
        self.url = url
        phones = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([PairedPhone].self, from: $0) } ?? []
    }

    static func hash(_ token: String) -> String { SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// Returns the new phone's token.
    func add(name: String) -> String {
        let token = RemoteProtocol.newToken()
        let clean = String(name.filter { !$0.isNewline }.prefix(40))
        phones.append(PairedPhone(id: UUID().uuidString, name: clean.isEmpty ? "Phone" : clean, tokenHash: Self.hash(token)))
        if phones.count > 20 { phones.removeFirst(phones.count - 20) }
        save()
        return token
    }

    func knows(_ token: String) -> Bool {
        let h = Self.hash(token)
        var found = false
        for p in phones where LANGuard.same(p.tokenHash, h) { found = true }
        return found
    }

    func forget(_ id: String) { phones.removeAll { $0.id == id }; save() }

    private func save() {
        guard let d = try? JSONEncoder().encode(phones) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: d, attributes: [.posixPermissions: 0o600])
    }
}

// MARK: - The remote itself

@MainActor
final class WebRemote: ObservableObject {
    static let preferredPort: UInt16 = 8791

    @Published var on: Bool { didSet { if on != oldValue { UserDefaults.standard.set(on, forKey: "aureon.webremote.on"); apply() } } }
    @Published private(set) var address = ""
    @Published private(set) var code: String?
    @Published private(set) var phones: [PairedPhone] = []
    @Published private(set) var message: String?

    weak var model: PlayerModel?
    private var server: LANServer?
    private var gate = PairingGate()
    private var registry: PhoneRegistry?
    private var expiry: Task<Void, Never>?

    init() { on = UserDefaults.standard.bool(forKey: "aureon.webremote.on") }

    func apply() {
        server?.stop(); server = nil; address = ""; message = nil
        cancelPairing()
        guard on, model != nil else { return }
        let reg = PhoneRegistry(url: supportDirectory().appendingPathComponent("web-remote-phones.json"))
        registry = reg; phones = reg.phones
        let s = LANServer(handler: Self.handler(for: self))
        do {
            let port = try s.start(preferred: Self.preferredPort)
            server = s
            if let ip = LocalNet.address(toward: "239.255.255.250") { address = "http://\(ip):\(port)/" }
            else { message = "Listening on port \(port), but this Mac has no network address yet." }
        } catch {
            let why = "The remote could not start: \(error.localizedDescription)"
            on = false; message = why      // switching off clears the message, so it is set afterwards
        }
    }

    private nonisolated static func handler(for remote: WebRemote) -> LANServer.Handler {
        { [weak remote] req in await remote?.handle(req) ?? .status(503) }
    }

    func startPairing() {
        gate.open()
        code = gate.code
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(PairingGate.lifetime * 1e9))
            if !Task.isCancelled { self?.cancelPairing() }
        }
    }

    func cancelPairing() { gate.close(); code = nil; expiry?.cancel() }

    func forget(_ id: String) { registry?.forget(id); phones = registry?.phones ?? [] }

    /// What the QR code holds. The code rides after "#", which a browser never sends over the network by itself.
    var pairingLink: String { code.map { "\(address)#code=\($0)" } ?? address }

    func handle(_ r: HTTPRequest) async -> HTTPReply {
        guard let port = server?.port, LANGuard.hostAllowed(r.headers["host"], port: port), LANGuard.originAllowed(r.headers["origin"], host: r.headers["host"]) else { return .status(403) }
        if r.method == "GET", r.path == "/" { return WebRemotePage.reply }
        guard r.path.hasPrefix("/api/") else { return .status(404) }
        // a header another site cannot add without permission we never give
        guard r.headers["x-aureon"] == "1" else { return .status(403) }
        var reply: HTTPReply
        if r.method == "POST", r.path == "/api/pair" { reply = pair(r) }
        else {
            guard let auth = r.headers["authorization"], auth.hasPrefix("Bearer "), registry?.knows(String(auth.dropFirst(7))) == true else { return .status(401) }
            switch (r.method, r.path) {
            case ("GET", "/api/state"): reply = state()
            case ("GET", "/api/search"): reply = search(r.query["q"] ?? "")
            case ("GET", "/api/cover"): reply = await cover(r.query["id"] ?? "")
            case ("POST", "/api/cmd"): reply = command(r)
            default: reply = .status(404)
            }
        }
        reply.headers.append(("Cache-Control", "no-store"))
        return reply
    }

    private static func object(_ r: HTTPRequest) -> [String: Any]? {
        guard r.headers["content-type"]?.hasPrefix("application/json") == true else { return nil }
        return (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any]
    }

    private func pair(_ r: HTTPRequest) -> HTTPReply {
        guard let o = Self.object(r), let guess = o["code"] as? String, let reg = registry else { return .status(400) }
        let outcome = gate.attempt(guess, from: r.remote)
        code = gate.code
        switch outcome {
        case .limited: return .status(429)
        case .wrong: return .status(401)
        case .ok:
            let token = reg.add(name: o["name"] as? String ?? "Phone")
            phones = reg.phones; expiry?.cancel()
            return .json(["token": token])
        }
    }

    private func state() -> HTTPReply {
        guard let m = model else { return .status(503) }
        let cur = m.focusItem
        let at = cur.flatMap { c in m.items.firstIndex { $0.id == c.id } } ?? 0
        let range = max(0, at - 10)..<min(m.items.count, at + 60)
        let queue: [[String: Any]] = m.items[range].map { ["id": $0.id.uuidString, "title": $0.title, "artist": $0.artist, "current": $0.id == cur?.id] }
        let playing = m.isActive && (m.status.state == .playing || m.status.state == .loading)
        let position: Double = m.isActive ? m.status.position : 0
        let duration: Double = m.isActive && cur?.isStream != true ? m.status.duration : 0
        var out: [String: Any] = ["playing": playing, "position": position, "duration": duration, "queue": queue]
        out["id"] = cur?.id.uuidString ?? ""
        out["title"] = cur?.title ?? ""; out["artist"] = cur?.artist ?? ""; out["album"] = cur?.album ?? ""
        out["hasVolume"] = m.hasVolume; out["volume"] = Double(m.volume); out["limit"] = Double(m.volumeLimit)
        return .json(out)
    }

    private func search(_ q: String) -> HTTPReply {
        let text = String(q.prefix(100))
        guard !text.isEmpty, let store = model?.library.store else { return .json(["tracks": [[String: Any]]()]) }
        let found: [[String: Any]] = store.search(text, limit: 40).tracks.map { ["id": $0.id, "title": $0.title, "artist": $0.artistLine, "album": $0.releaseTitle ?? ""] }
        return .json(["tracks": found])
    }

    /// Only the cover of a track that is in the queue.
    private func cover(_ id: String) async -> HTTPReply {
        guard let u = UUID(uuidString: id), let item = model?.items.first(where: { $0.id == u }), !item.isStream,
              let data = await Artwork.thumbnail(path: item.path, maxPixel: 600) else { return .status(404) }
        return .data(data, type: "image/jpeg")
    }

    private func command(_ r: HTTPRequest) -> HTTPReply {
        guard let m = model, let o = Self.object(r), let cmd = o["cmd"] as? String else { return .status(400) }
        let value = (o["value"] as? NSNumber)?.doubleValue
        let id = o["id"] as? String ?? ""
        switch cmd {
        case "toggle": m.togglePlay()
        case "next": m.player.send(.next)
        case "previous": m.player.send(.previous)
        case "seek":
            guard let v = value, v.isFinite, v >= 0 else { return .status(400) }
            m.player.send(.seekTo(v))
        case "volume":
            guard let v = value, v.isFinite else { return .status(400) }
            m.setVolume(Float(max(0, min(1, v))))        // held to the volume limit there
        case "jump":
            guard let u = UUID(uuidString: id), m.items.contains(where: { $0.id == u }) else { return .status(404) }
            m.play(u)
        case "play", "queue":
            guard let t = m.library.store?.track(id: id) else { return .status(404) }
            m.addTracks([t], play: cmd == "play")
        default: return .status(400)
        }
        return .json(["ok": true])
    }
}
