import Foundation
import Combine

// Direct streaming to one network DAC: the device is handed the file itself (or a FLAC copy at the file's own rate and depth) and does
// its own playing. Aureon only tells it what to fetch and follows along. Nothing in Aureon's processing touches the samples.

enum DirectFormat {
    struct Plan: Equatable {
        var mime: String
        var ext: String
        var convert: Bool          // send a FLAC copy instead of the file
    }

    static let types: [String: [String]] = [
        "flac": ["audio/flac", "audio/x-flac"], "wav": ["audio/wav", "audio/x-wav", "audio/wave"], "aiff": ["audio/aiff", "audio/x-aiff"], "aif": ["audio/aiff", "audio/x-aiff"],
        "m4a": ["audio/mp4", "audio/x-m4a", "audio/m4a"], "mp3": ["audio/mpeg", "audio/mp3"], "dsf": ["audio/x-dsf", "audio/dsf", "audio/x-dsd", "audio/dsd"],
        "dff": ["audio/x-dff", "audio/dff", "audio/x-dsd", "audio/dsd"],
    ]

    /// The content types in a GetProtocolInfo "Sink" list that are fetched over HTTP.
    static func accepted(sink: String) -> [String] {
        sink.prefix(64 << 10).split(separator: ",").prefix(400).compactMap { entry in
            let f = entry.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
            guard f.count == 4, f[0].lowercased() == "http-get" else { return nil }
            return f[2].split(separator: ";").first.map { $0.lowercased() }
        }
    }

    /// The device's own spelling of a type it takes, or nil.
    private static func match(_ ext: String, _ accepted: [String]) -> String? {
        let mine = types[ext] ?? []
        if let m = mine.first(where: accepted.contains) { return m }
        return accepted.contains("audio/*") || accepted.contains("*") ? mine.first : nil
    }

    /// nil when this file cannot reach the device unchanged.
    static func plan(ext: String, lossless: Bool, bits: Int, channels: Int, accepted: [String]) -> Plan? {
        let original = match(ext, accepted).map { Plan(mime: $0, ext: ext, convert: false) }
        let canCopy = lossless && bits <= 24 && (1...8).contains(channels) && ext != "dsf" && ext != "dff"
        let copy = canCopy ? match("flac", accepted).map { Plan(mime: $0, ext: "flac", convert: true) } : nil
        // a lossless .m4a is often refused by devices that claim audio/mp4 and mean AAC
        if ext == "m4a" && lossless { return copy ?? original }
        return original ?? copy
    }

    /// Writes the total sample count into a FLAC stream header, so the device knows the length.
    static func header(_ h: Data, totalSamples: Int64) -> Data {
        var b = [UInt8](h)
        guard b.count >= 26, totalSamples > 0, totalSamples < 1 << 36 else { return h }
        b[21] = (b[21] & 0xF0) | UInt8((totalSamples >> 32) & 0x0F)
        for i in 0..<4 { b[22 + i] = UInt8((totalSamples >> Int64(8 * (3 - i))) & 0xFF) }
        return Data(b)
    }

    /// Writes a FLAC copy at the file's own rate and depth.
    static func writeFLAC(from path: String, to out: URL) throws {
        let src = try openLossless(path: path)
        let info = src.info
        let bits = info.sourceBits <= 16 ? 16 : 24
        guard (1...8).contains(info.channels), info.sourceBits <= 24 else { throw AureonError.message("this file cannot be copied to FLAC without loss") }
        let encoder = LiveFLACEncoder(sampleRate: Int(info.sampleRate), channels: info.channels, bitsPerSample: bits)
        FileManager.default.createFile(atPath: out.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let h = try FileHandle(forWritingTo: out)
        defer { try? h.close() }
        try h.write(contentsOf: header(encoder.streamHeader, totalSamples: info.totalFrames))
        let buf = UnsafeMutablePointer<Int32>.allocate(capacity: 4096 * info.channels)
        defer { buf.deallocate() }
        while true {
            try Task.checkCancellation()
            let n = src.read(into: buf, frames: 4096)
            if n <= 0 { break }
            for f in encoder.encode(buf, frames: n) { try h.write(contentsOf: f) }
        }
        if let last = encoder.flush() { try h.write(contentsOf: last) }
    }

    /// The part of a file a Range header asks for. nil: nothing of it exists (answer 416).
    static func range(_ header: String?, size: Int64) -> (start: Int64, end: Int64, partial: Bool)? {
        let whole = (Int64(0), size - 1, false)
        guard let header, header.hasPrefix("bytes="), !header.contains(",") else { return whole }
        let parts = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return whole }
        if parts[0].isEmpty {
            guard let n = Int64(parts[1]), n >= 0 else { return whole }
            return n == 0 || size == 0 ? nil : (max(0, size - n), size - 1, true)
        }
        guard let a = Int64(parts[0]), a >= 0 else { return whole }
        if a >= size { return nil }
        let b = Int64(parts[1]) ?? size - 1
        return b < a ? whole : (a, min(b, size - 1), true)
    }

    enum Step: Equatable { case stay, advanced, playNext, finished }

    /// What the device's report means for our place in the queue.
    static func step(state: String, uri: String, next: String?, started: Bool, nearEnd: Bool) -> Step {
        if let next, uri == next { return .advanced }
        guard started, state == "STOPPED" || state == "NO_MEDIA_PRESENT" else { return .stay }
        return nearEnd && next != nil ? .playNext : .finished
    }
}

struct DirectTarget: Identifiable, Equatable, Sendable {
    var device: UPnPDevice
    var connectionManager: URL?
    var id: String { device.id }
}

@MainActor
final class DirectStream: ObservableObject {
    @Published private(set) var targets: [DirectTarget] = []
    @Published private(set) var scanning = false
    @Published private(set) var active: DirectTarget?
    @Published private(set) var starting = false
    /// Says which way is in use, or why not.
    @Published private(set) var way: String?
    @Published private(set) var title = ""
    @Published private(set) var playing = false
    @Published private(set) var position = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var volume: Double?

    weak var model: PlayerModel?

    private struct Offer { var itemID: UUID; var token: String; var url: String; var file: URL; var mime: String; var temporary: Bool; var title: String; var way: String }
    private struct Refused: Error { var reason: String }
    private var current: Offer?, next: Offer?
    private var accepted: [String] = []
    private var server: LANServer?
    private var host = ""
    private var poller: Task<Void, Never>?
    private var started = false
    private var session = 0
    private var seeker: CoalescingSender<String>?
    private var volumeSender: CoalescingSender<Int>?
    private var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("aureon-direct", isDirectory: true) }

    // MARK: finding devices

    func scan() {
        guard !scanning else { return }
        scanning = true
        let own = "uuid:" + (model?.network.renderer.uuid ?? "")
        Task {
            targets = await Self.find().filter { $0.id != own }
            scanning = false
            if targets.isEmpty { way = "No UPnP / DLNA players answered on this network." }
        }
    }

    private nonisolated static func find() async -> [DirectTarget] {
        let urls = await Task.detached { SSDP.search(timeout: 2.5) }.value
        var out: [DirectTarget] = []
        for u in urls.prefix(40) {
            guard LANGuard.isPrivate(u.host ?? "") else { continue }
            var req = URLRequest(url: u); req.timeoutInterval = 4
            guard let answer = try? await S3HTTP.shared.send(req), answer.1 == 200, RendererXML.safe(answer.0, maxBytes: 256 << 10, maxTags: 5000),
                  let dev = UPnPDevice.parse(xml: answer.0, location: u), !dev.isSonos, !out.contains(where: { $0.id == dev.id }) else { continue }
            let services = XMLTree.parse(answer.0)?.all("service") ?? []
            let cm = services.first { $0.child("serviceType")?.trimmed.contains("ConnectionManager") == true }
            let control = cm?.child("controlURL")?.trimmed ?? ""
            out.append(DirectTarget(device: dev, connectionManager: control.isEmpty ? nil : URL(string: control, relativeTo: u)?.absoluteURL))
        }
        return out.sorted { $0.device.name.localizedCaseInsensitiveCompare($1.device.name) == .orderedAscending }
    }

    // MARK: device calls

    private func av(_ t: DirectTarget, _ action: String, _ args: [(String, String)] = []) async throws -> [String: String] {
        try await SOAP.call(S3HTTP.shared, url: t.device.avTransport, service: UPnPDevice.avTransportType, action: action, [("InstanceID", "0")] + args)
    }

    private func setURI(_ t: DirectTarget, _ o: Offer, next isNext: Bool) async throws {
        let meta = SOAP.didl(title: o.title, url: o.url, contentType: o.mime)
        if isNext { _ = try await av(t, "SetNextAVTransportURI", [("NextURI", o.url), ("NextURIMetaData", meta)]) }
        else { _ = try await av(t, "SetAVTransportURI", [("CurrentURI", o.url), ("CurrentURIMetaData", meta)]) }
    }

    // MARK: session

    func play(on target: DirectTarget) {
        guard !starting, let m = model, let item = m.focusItem else { way = "Add music to the queue first."; return }
        stop()
        starting = true; way = "Asking \(target.device.name) what it can play…"
        let mine = session
        Task {
            defer { if mine == session { starting = false } }
            guard let cm = target.connectionManager,
                  let info = try? await SOAP.call(S3HTTP.shared, url: cm, service: "urn:schemas-upnp-org:service:ConnectionManager:1", action: "GetProtocolInfo"), mine == session else {
                if mine == session { fallBack(target, item: item.id, reason: "\(target.device.name) does not say what it can play.") }
                return
            }
            accepted = DirectFormat.accepted(sink: info["Sink"] ?? "")
            guard let local = LocalNet.address(toward: target.device.host) else { way = "Could not find this Mac's address on that network."; return }
            do {
                let s = LANServer(handler: Self.handler(for: self))
                let port = try s.start()
                server = s; host = "\(local):\(port)"
                let offer = try await prepare(item.id)
                guard mine == session else { discard(offer); return }
                current = offer; active = target
                if m.isActive { m.player.send(.setPaused(true)) }
                try await setURI(target, offer, next: false)
                _ = try await av(target, "Play", [("Speed", "1")])
                title = offer.title; way = offer.way; playing = true
                await readVolume(target)
                watch(target, mine)
                await queueNext(target, mine)
            } catch let r as Refused {
                guard mine == session else { return }
                stop(); fallBack(target, item: item.id, reason: r.reason)
            } catch {
                guard mine == session else { return }
                stop(); fallBack(target, item: item.id, reason: error.localizedDescription)
            }
        }
    }

    /// The other way: the processed sound as one live stream, through the multi-room zone.
    private func fallBack(_ target: DirectTarget, item: UUID, reason: String) {
        guard let m = model else { return }
        let z = m.zone
        guard !z.isActive else { way = "\(reason) A zone is already playing, so nothing was changed."; return }
        way = "\(reason) Using the live stream instead (not bit-perfect: one fixed rate)."
        Task {
            if !z.rooms.contains(where: { $0.id == target.id }) {
                z.scan()
                while z.scanning { try? await Task.sleep(nanoseconds: 200_000_000) }
            }
            guard z.rooms.contains(where: { $0.id == target.id }) else { way = "\(reason) The live stream could not find the device either."; return }
            z.selected = [target.id]
            z.start()
            while z.starting { try? await Task.sleep(nanoseconds: 200_000_000) }
            if z.isActive, !m.isActive, m.items.contains(where: { $0.id == item }) { m.play(item) }
        }
    }

    /// Makes one queued track fetchable under an address nobody can guess.
    private func prepare(_ id: UUID) async throws -> Offer {
        guard let m = model, let item = m.items.first(where: { $0.id == id }) else { throw Refused(reason: "That track left the queue.") }
        let path = PodcastRegistry.shared.localFile(item.path)?.path ?? item.path        // a downloaded episode is a file like any other
        guard !item.isStream, !RemoteMedia.isRemote(path), !Player.isStreamURL(path), FileManager.default.fileExists(atPath: path) else {
            throw Refused(reason: "“\(item.title)” is not a file on this Mac.")
        }
        let ext = (path as NSString).pathExtension.lowercased()
        var lossless = true, bits = 1, channels = 2, rate = ""
        if ext != "dsf" && ext != "dff" {
            guard let src = try? openLossless(path: path) else { throw Refused(reason: "“\(item.title)” could not be read.") }
            let i = src.info
            lossless = i.transparent; bits = i.sourceBits; channels = i.channels
            rate = lossless ? " · \(i.sourceBits)-bit / \(formatRate(i.sampleRate))" : " · \(formatRate(i.sampleRate))"
        }
        guard let plan = DirectFormat.plan(ext: ext, lossless: lossless, bits: bits, channels: channels, accepted: accepted) else {
            throw Refused(reason: "The device does not take “\(item.title)” as it is.")
        }
        var file = URL(fileURLWithPath: path)
        let token = RemoteProtocol.newToken()
        if plan.convert {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let out = folder.appendingPathComponent(token + ".flac")
            try await Task.detached(priority: .userInitiated) { try DirectFormat.writeFLAC(from: path, to: out) }.value
            file = out
        }
        let label = (plan.convert ? "Direct: lossless FLAC copy" : "Direct: the original file") + rate
        return Offer(itemID: id, token: token, url: "http://\(host)/t/\(token).\(plan.ext)", file: file, mime: plan.mime, temporary: plan.convert, title: item.title, way: label)
    }

    private func discard(_ o: Offer?) { if let o, o.temporary { try? FileManager.default.removeItem(at: o.file) } }

    private func following(_ id: UUID) -> UUID? {
        guard let items = model?.items, let i = items.firstIndex(where: { $0.id == id }), items.indices.contains(i + 1) else { return nil }
        return items[i + 1].id
    }

    private func queueNext(_ t: DirectTarget, _ mine: Int) async {
        guard mine == session, let c = current, let id = following(c.itemID), next?.itemID != id else { return }
        discard(next); next = nil
        // a track that cannot be offered is dealt with when its turn comes
        guard let offer = try? await prepare(id) else { return }
        guard mine == session else { discard(offer); return }
        next = offer
        // some devices have no SetNextAVTransportURI: the poll then starts it when this one ends
        try? await setURI(t, offer, next: true)
    }

    private func watch(_ t: DirectTarget, _ mine: Int) {
        started = false
        poller?.cancel()
        poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, mine == self.session else { return }
                await self.poll(t, mine)
            }
        }
    }

    private func poll(_ t: DirectTarget, _ mine: Int) async {
        if model?.status.state == .playing, model?.isActive == true { stop(); way = "Playback moved back to this Mac."; return }
        guard let info = try? await av(t, "GetTransportInfo"), let pos = try? await av(t, "GetPositionInfo"), mine == session, let c = current else { return }
        let state = info["CurrentTransportState"] ?? ""
        let uri = pos["TrackURI"] ?? ""
        let near = duration > 0 && position >= duration - 4
        if state == "PLAYING" { started = true }
        playing = state == "PLAYING" || state == "TRANSITIONING"
        switch DirectFormat.step(state: state, uri: uri, next: next?.url, started: started, nearEnd: near) {
        case .advanced:
            discard(c); current = next; next = nil
            title = current?.title ?? ""; way = current?.way
            await queueNext(t, mine)
        case .playNext: await skip(to: following(c.itemID))
        case .finished:
            let after = following(c.itemID)
            if near, let after { await skip(to: after) } else { stop(); way = near ? "The queue has finished." : "The device stopped." }
        case .stay:
            position = SOAP.parseTime(pos["RelTime"] ?? "")?.seconds ?? position
            duration = SOAP.parseTime(pos["TrackDuration"] ?? "")?.seconds ?? duration
            if let n = next, following(c.itemID) != n.itemID { discard(n); next = nil }      // the queue was edited
            if next == nil { await queueNext(t, mine) }
        }
    }

    private func skip(to id: UUID?) async {
        guard let t = active, let id else { return }
        let mine = session
        started = false; position = 0; duration = 0
        do {
            let offer: Offer
            if let n = next, n.itemID == id { offer = n; next = nil } else { offer = try await prepare(id) }
            guard mine == session else { discard(offer); return }
            discard(current); current = offer
            discard(next); next = nil
            try await setURI(t, offer, next: false)
            _ = try await av(t, "Play", [("Speed", "1")])
            title = offer.title; way = offer.way; playing = true
            await queueNext(t, mine)
        } catch {
            guard mine == session else { return }
            stop(); fallBack(t, item: id, reason: (error as? Refused)?.reason ?? error.localizedDescription)
        }
    }

    // MARK: controls

    func togglePlay() {
        guard let t = active else { return }
        let pause = playing
        playing.toggle()
        started = false
        Task { _ = try? await av(t, pause ? "Pause" : "Play", pause ? [] : [("Speed", "1")]) }
    }

    func nextTrack() { if let c = current { Task { await skip(to: following(c.itemID)) } } }

    func previousTrack() {
        guard let c = current, let items = model?.items, let i = items.firstIndex(where: { $0.id == c.itemID }), i > 0 else { seek(to: 0); return }
        let id = items[i - 1].id
        Task { await skip(to: id) }
    }

    func seek(to seconds: Double) {
        guard let t = active else { return }
        position = seconds
        if seeker == nil { seeker = Self.seekSender(t.device) }
        seeker?.submit(RendererXML.time(seconds))
    }

    private func readVolume(_ t: DirectTarget) async {
        guard let rc = t.device.renderingControl,
              let r = try? await SOAP.call(S3HTTP.shared, url: rc, service: UPnPDevice.renderingType, action: "GetVolume", [("InstanceID", "0"), ("Channel", "Master")]),
              let v = Int(r["CurrentVolume"] ?? "") else { volume = nil; return }
        volume = Double(max(0, min(100, v))) / 100
    }

    func setVolume(_ v: Double) {
        guard let t = active, let rc = t.device.renderingControl else { return }
        let held = max(0, min(Double(model?.volumeLimit ?? 1), v))
        volume = held
        if volumeSender == nil { volumeSender = Self.volumeSender(rc) }
        volumeSender?.submit(Int((held * 100).rounded(.down)))
    }

    private nonisolated static func seekSender(_ device: UPnPDevice) -> CoalescingSender<String> {
        CoalescingSender<String> { target in
            _ = try? await SOAP.call(S3HTTP.shared, url: device.avTransport, service: UPnPDevice.avTransportType, action: "Seek", [("InstanceID", "0"), ("Unit", "REL_TIME"), ("Target", target)])
        }
    }

    private nonisolated static func volumeSender(_ url: URL) -> CoalescingSender<Int> {
        CoalescingSender<Int> { v in
            _ = try? await SOAP.call(S3HTTP.shared, url: url, service: UPnPDevice.renderingType, action: "SetVolume", [("InstanceID", "0"), ("Channel", "Master"), ("DesiredVolume", "\(v)")])
        }
    }

    func stop() {
        session += 1
        poller?.cancel(); poller = nil
        if let t = active { Task { _ = try? await av(t, "Stop") } }
        server?.stop(); server = nil
        current = nil; next = nil; active = nil; starting = false; playing = false
        title = ""; way = nil; position = 0; duration = 0; volume = nil
        seeker = nil; volumeSender = nil
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: serving

    private nonisolated static func handler(for d: DirectStream) -> LANServer.Handler {
        { [weak d] req in await d?.serve(req) ?? .status(503) }
    }

    /// Only the two tracks on offer, by their token. No path is ever taken from the request.
    func serve(_ r: HTTPRequest) -> HTTPReply {
        guard r.method == "GET" || r.method == "HEAD" else { return .status(405) }
        let name = r.path.split(separator: "/").last.map(String.init) ?? ""
        let token = name.split(separator: ".").first.map(String.init) ?? ""
        guard r.path.hasPrefix("/t/"), let offer = [current, next].compactMap({ $0 }).first(where: { LANGuard.same($0.token, token) }),
              model?.items.contains(where: { $0.id == offer.itemID }) == true,
              let size = (try? FileManager.default.attributesOfItem(atPath: offer.file.path))?[.size] as? NSNumber else { return .status(404) }
        let total = size.int64Value
        guard let part = DirectFormat.range(r.headers["range"], size: total) else { return HTTPReply(status: 416, headers: [("Content-Range", "bytes */\(total)")]) }
        var headers = [("Content-Type", offer.mime), ("Accept-Ranges", "bytes"), ("transferMode.dlna.org", "Streaming"), ("contentFeatures.dlna.org", "DLNA.ORG_OP=01")]
        if part.partial { headers.append(("Content-Range", "bytes \(part.start)-\(part.end)/\(total)")) }
        return HTTPReply(status: part.partial ? 206 : 200, headers: headers, file: offer.file, offset: part.start, length: max(0, part.end - part.start + 1))
    }
}
