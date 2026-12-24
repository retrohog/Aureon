import Foundation
import Combine
import Network
import Darwin

// Aureon as a network player (UPnP / DLNA MediaRenderer): other apps on the local network can send music to this Mac.
// A file of known size is fetched to a temporary folder and played like any local file (seekable, gapless, untouched samples);
// an endless stream goes to the same path internet radio uses.

// MARK: - Untrusted XML

enum RendererXML {
    /// Refuses documents that are large, declare entities or have very many elements (deep nesting would exhaust the stack).
    static func safe(_ d: Data, maxBytes: Int = 64 << 10, maxTags: Int = 600) -> Bool {
        guard d.count <= maxBytes else { return false }
        let s = String(decoding: d, as: UTF8.self)
        return !s.contains("<!DOCTYPE") && !s.contains("<!ENTITY") && s.utf8.reduce(0) { $0 + ($1 == UInt8(ascii: "<") ? 1 : 0) } <= maxTags
    }

    /// The action and its arguments from a SOAP request body.
    static func action(_ d: Data) -> (name: String, args: [String: String])? {
        guard safe(d), let body = XMLTree.parse(d)?.find("Body"), let node = body.children.first else { return nil }
        var args: [String: String] = [:]
        for c in node.children { args[c.name] = c.trimmed }
        return (node.name, args)
    }

    static func describe(didl: String) -> (title: String, artist: String, album: String) {
        let d = Data(didl.utf8)
        guard safe(d), let item = XMLTree.parse(d)?.find("item") else { return ("", "", "") }
        func text(_ n: String) -> String { String((item.child(n)?.trimmed ?? "").prefix(300)) }
        let artist = text("artist")
        return (text("title"), artist.isEmpty ? text("creator") : artist, text("album"))
    }

    /// Only http and https, and never this Mac itself.
    static func playable(_ s: String) -> URL? {
        guard s.utf8.count <= 4096, let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = u.host?.lowercased(), !host.isEmpty, host != "localhost", !host.hasPrefix("127."), host != "::1", host != "0.0.0.0" else { return nil }
        return u
    }

    static func time(_ seconds: Double) -> String {
        let s = seconds.isFinite ? max(0, Int(min(seconds, 359_999))) : 0
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    static func fileExtension(contentType: String, path: String) -> String {
        let type = contentType.lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let known = ["audio/flac": "flac", "audio/x-flac": "flac", "audio/wav": "wav", "audio/x-wav": "wav", "audio/wave": "wav", "audio/mpeg": "mp3", "audio/mp3": "mp3",
                     "audio/mp4": "m4a", "audio/x-m4a": "m4a", "audio/m4a": "m4a", "audio/aiff": "aiff", "audio/x-aiff": "aiff", "audio/aac": "aac",
                     "audio/x-dsf": "dsf", "audio/dsf": "dsf", "audio/x-dff": "dff", "audio/dff": "dff"]
        if let e = known[type] { return e }
        let e = (path as NSString).pathExtension.lowercased()
        return ["flac", "wav", "mp3", "m4a", "aiff", "aif", "aac", "dsf", "dff"].contains(e) ? e : "flac"
    }
}

// MARK: - Service descriptions

enum RendererDescription {
    static let deviceType = "urn:schemas-upnp-org:device:MediaRenderer:1"
    static let transport = "urn:schemas-upnp-org:service:AVTransport:1"
    static let rendering = "urn:schemas-upnp-org:service:RenderingControl:1"
    static let connection = "urn:schemas-upnp-org:service:ConnectionManager:1"

    static let sinkProtocols = ["audio/flac", "audio/x-flac", "audio/wav", "audio/x-wav", "audio/mpeg", "audio/mp4", "audio/x-m4a", "audio/aiff", "audio/x-aiff", "audio/aac", "audio/x-dsf"]
        .map { "http-get:*:\($0):*" }.joined(separator: ",")

    static func device(name: String, uuid: String) -> String {
        let services = [("AVTransport", transport, "avt"), ("RenderingControl", rendering, "rc"), ("ConnectionManager", connection, "cm")].map {
            "<service><serviceType>\($0.1)</serviceType><serviceId>urn:upnp-org:serviceId:\($0.0)</serviceId><SCPDURL>/\($0.2).xml</SCPDURL><controlURL>/ctl/\($0.2)</controlURL><eventSubURL>/evt/\($0.2)</eventSubURL></service>"
        }.joined()
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?><root xmlns=\"urn:schemas-upnp-org:device-1-0\"><specVersion><major>1</major><minor>0</minor></specVersion><device>"
            + "<deviceType>\(deviceType)</deviceType><friendlyName>\(xmlEscape(name))</friendlyName><manufacturer>Aureon</manufacturer><modelName>Aureon</modelName>"
            + "<UDN>uuid:\(uuid)</UDN><serviceList>\(services)</serviceList></device></root>"
    }

    /// Each action as "Name in:Variable,in:Variable out:Variable,out:Variable"; an argument's name follows its variable unless written "Name=Variable".
    private static let tables: [String: [String]] = [
        "avt": ["SetAVTransportURI InstanceID,CurrentURI=AVTransportURI,CurrentURIMetaData=AVTransportURIMetaData -", "SetNextAVTransportURI InstanceID,NextURI=NextAVTransportURI,NextURIMetaData=NextAVTransportURIMetaData -",
                "Play InstanceID,Speed=TransportPlaySpeed -", "Pause InstanceID -", "Stop InstanceID -", "Next InstanceID -", "Previous InstanceID -", "Seek InstanceID,Unit=A_ARG_TYPE_SeekMode,Target=A_ARG_TYPE_SeekTarget -",
                "GetTransportInfo InstanceID CurrentTransportState=TransportState,CurrentTransportStatus=TransportStatus,CurrentSpeed=TransportPlaySpeed",
                "GetPositionInfo InstanceID Track=CurrentTrack,TrackDuration=CurrentTrackDuration,TrackMetaData=CurrentTrackMetaData,TrackURI=CurrentTrackURI,RelTime=RelativeTimePosition,AbsTime=AbsoluteTimePosition,RelCount=RelativeCounterPosition,AbsCount=AbsoluteCounterPosition",
                "GetMediaInfo InstanceID NrTracks=NumberOfTracks,MediaDuration=CurrentMediaDuration,CurrentURI=AVTransportURI,CurrentURIMetaData=AVTransportURIMetaData,NextURI=NextAVTransportURI,NextURIMetaData=NextAVTransportURIMetaData,PlayMedium=PlaybackStorageMedium,RecordMedium=RecordStorageMedium,WriteStatus=RecordMediumWriteStatus",
                "GetTransportSettings InstanceID PlayMode=CurrentPlayMode,RecQualityMode=CurrentRecordQualityMode", "GetDeviceCapabilities InstanceID PlayMedia=PossiblePlaybackStorageMedia,RecMedia=PossibleRecordStorageMedia,RecQualityModes=PossibleRecordQualityModes"],
        "rc": ["GetVolume InstanceID,Channel=A_ARG_TYPE_Channel CurrentVolume=Volume", "SetVolume InstanceID,Channel=A_ARG_TYPE_Channel,DesiredVolume=Volume -",
               "GetMute InstanceID,Channel=A_ARG_TYPE_Channel CurrentMute=Mute", "SetMute InstanceID,Channel=A_ARG_TYPE_Channel,DesiredMute=Mute -"],
        "cm": ["GetProtocolInfo - Source=SourceProtocolInfo,Sink=SinkProtocolInfo", "GetCurrentConnectionIDs - ConnectionIDs=CurrentConnectionIDs",
               "GetCurrentConnectionInfo ConnectionID=A_ARG_TYPE_ConnectionID RcsID=A_ARG_TYPE_RcsID,AVTransportID=A_ARG_TYPE_AVTransportID,ProtocolInfo=A_ARG_TYPE_ProtocolInfo,PeerConnectionManager=A_ARG_TYPE_ConnectionManager,PeerConnectionID=A_ARG_TYPE_ConnectionID,Direction=A_ARG_TYPE_Direction,Status=A_ARG_TYPE_ConnectionStatus"],
    ]

    static func scpd(_ service: String) -> String? {
        guard let table = tables[service] else { return nil }
        var variables: [String] = service == "cm" ? [] : ["LastChange"]
        var actions = ""
        for row in table {
            let parts = row.split(separator: " ").map(String.init)
            guard parts.count == 3 else { continue }
            var args = ""
            for (list, direction) in [(parts[1], "in"), (parts[2], "out")] where list != "-" {
                for a in list.split(separator: ",") {
                    let pair = a.split(separator: "=").map(String.init)
                    let name = pair[0], variable = pair.count > 1 ? pair[1] : (pair[0] == "InstanceID" ? "A_ARG_TYPE_InstanceID" : pair[0])
                    if !variables.contains(variable) { variables.append(variable) }
                    args += "<argument><name>\(name)</name><direction>\(direction)</direction><relatedStateVariable>\(variable)</relatedStateVariable></argument>"
                }
            }
            actions += "<action><name>\(parts[0])</name><argumentList>\(args)</argumentList></action>"
        }
        let numbers = ["A_ARG_TYPE_InstanceID": "ui4", "Volume": "ui2", "Mute": "boolean", "CurrentTrack": "ui4", "NumberOfTracks": "ui4",
                       "RelativeCounterPosition": "i4", "AbsoluteCounterPosition": "i4", "A_ARG_TYPE_ConnectionID": "i4", "A_ARG_TYPE_RcsID": "i4", "A_ARG_TYPE_AVTransportID": "i4"]
        let states = variables.map { "<stateVariable sendEvents=\"\($0 == "LastChange" ? "yes" : "no")\"><name>\($0)</name><dataType>\(numbers[$0] ?? "string")</dataType></stateVariable>" }.joined()
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?><scpd xmlns=\"urn:schemas-upnp-org:service-1-0\"><specVersion><major>1</major><minor>0</minor></specVersion><actionList>\(actions)</actionList><serviceStateTable>\(states)</serviceStateTable></scpd>"
    }
}

// MARK: - Discovery

/// Answers searches and announces the player on the local network.
final class SSDPResponder: @unchecked Sendable {
    private let uuid: String
    private let port: UInt16
    private var fd: Int32 = -1
    private let queue = DispatchQueue(label: "aureon.ssdp")
    private var reader: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private let group = "239.255.255.250"

    init(uuid: String, port: UInt16) { self.uuid = uuid; self.port = port }

    /// The search targets this device answers to, for one requested `ST`.
    static func targets(for st: String, uuid: String) -> [String] {
        let all = ["upnp:rootdevice", "uuid:\(uuid)", RendererDescription.deviceType, RendererDescription.transport, RendererDescription.rendering, RendererDescription.connection]
        return st == "ssdp:all" ? all : all.filter { $0 == st }
    }

    static func searchTarget(in message: String) -> String? {
        guard message.hasPrefix("M-SEARCH"), message.contains("ssdp:discover") else { return nil }
        for line in message.split(whereSeparator: \.isNewline) where line.lowercased().hasPrefix("st:") { return line.dropFirst(3).trimmingCharacters(in: .whitespaces) }
        return nil
    }

    private func usn(_ target: String) -> String { target.hasPrefix("uuid:") ? target : "uuid:\(uuid)::\(target)" }

    func start() throws {
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        guard s >= 0 else { throw AureonError.message("could not open the discovery socket") }
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(s, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        var me = sockaddr_in(); me.sin_family = sa_family_t(AF_INET); me.sin_port = UInt16(1900).bigEndian
        let bound = withUnsafePointer(to: &me) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var membership = ip_mreq()
        inet_pton(AF_INET, group, &membership.imr_multiaddr)
        guard bound == 0, setsockopt(s, IPPROTO_IP, IP_ADD_MEMBERSHIP, &membership, socklen_t(MemoryLayout<ip_mreq>.size)) == 0 else {
            close(s); throw AureonError.message("could not listen for network searches")
        }
        fd = s
        let r = DispatchSource.makeReadSource(fileDescriptor: s, queue: queue)
        r.setEventHandler { [weak self] in self?.receive() }
        r.setCancelHandler { close(s) }
        r.resume(); reader = r
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.2, repeating: 300)
        t.setEventHandler { [weak self] in self?.announce(alive: true) }
        t.resume(); timer = t
    }

    func stop() {
        timer?.cancel(); timer = nil
        queue.sync { if fd >= 0 { announce(alive: false) }; fd = -1 }
        reader?.cancel(); reader = nil
    }

    private func send(_ text: String, to address: inout sockaddr_in) {
        let bytes = Array(text.utf8), socketID = fd
        _ = withUnsafePointer(to: &address) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(socketID, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    }

    private func receive() {
        guard fd >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 2048)
        var from = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let socketID = fd
        let n = withUnsafeMutablePointer(to: &from) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(socketID, &buf, buf.count, 0, $0, &len) } }
        guard n > 0, let st = Self.searchTarget(in: String(decoding: buf[0..<n], as: UTF8.self)) else { return }
        var a = from.sin_addr, text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &a, &text, socklen_t(INET_ADDRSTRLEN))
        let sender = String(cString: text)
        guard LANGuard.isPrivate(sender), let local = LocalNet.address(toward: sender) else { return }
        for target in Self.targets(for: st, uuid: uuid) {
            send("HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nEXT:\r\nLOCATION: http://\(local):\(port)/description.xml\r\nSERVER: macOS UPnP/1.0 Aureon\r\nST: \(target)\r\nUSN: \(usn(target))\r\n\r\n", to: &from)
        }
    }

    private func announce(alive: Bool) {
        guard fd >= 0, let local = LocalNet.address(toward: group) else { return }
        var dest = sockaddr_in(); dest.sin_family = sa_family_t(AF_INET); dest.sin_port = UInt16(1900).bigEndian
        inet_pton(AF_INET, group, &dest.sin_addr)
        for target in Self.targets(for: "ssdp:all", uuid: uuid) {
            var m = "NOTIFY * HTTP/1.1\r\nHOST: \(group):1900\r\nNT: \(target)\r\nNTS: ssdp:\(alive ? "alive" : "byebye")\r\nUSN: \(usn(target))\r\n"
            if alive { m += "CACHE-CONTROL: max-age=1800\r\nLOCATION: http://\(local):\(port)/description.xml\r\nSERVER: macOS UPnP/1.0 Aureon\r\n" }
            send(m + "\r\n", to: &dest)
        }
    }
}

// MARK: - Fetching what was sent

/// Fetches one address: a file of known size goes to disk; anything endless is reported as a stream.
final class IncomingFetch: @unchecked Sendable {
    enum Outcome: Sendable { case file(URL), stream, failed(String) }
    static let maxBytes: Int64 = 2 << 30

    private let streamer: HTTPStreamer
    private let url: URL
    private let folder: URL
    private let done: @Sendable (Outcome) -> Void
    private let lock = NSLock()
    private var handle: FileHandle?
    private var file: URL?
    private var expected: Int64 = 0
    private var got: Int64 = 0
    private var finished = false
    private var watchdog: DispatchSourceTimer?
    private var lastSeen: Int64 = -1

    init(url: URL, folder: URL, done: @escaping @Sendable (Outcome) -> Void) {
        self.url = url; self.folder = folder; self.done = done
        streamer = HTTPStreamer(url: url)
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now() + 30, repeating: 30)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock(); let stalled = self.got == self.lastSeen; self.lastSeen = self.got; self.lock.unlock()
            if stalled { self.finish(.failed("The sender stopped answering.")) }
        }
        t.resume(); watchdog = t
        streamer.start(onResponse: { [weak self] r in self?.response(r) },
                       onBody: { [weak self] d in self?.body(d) },
                       onClose: { [self] _ in closed() })       // holds the fetch until the connection ends
    }

    func cancel() { finish(nil) }

    private func response(_ r: HTTPStreamer.Response) {
        guard (200..<300).contains(r.status) else { finish(.failed("The sender answered HTTP \(r.status).")); return }
        let endless = r.headers.keys.contains { $0.hasPrefix("icy-") }
        guard !endless, let length = r.headers["content-length"].flatMap({ Int64($0) }), length > 0 else { finish(.stream); return }
        guard length <= Self.maxBytes else { finish(.failed("That file is too large.")); return }
        let ext = RendererXML.fileExtension(contentType: r.headers["content-type"] ?? "", path: url.path)
        let target = folder.appendingPathComponent(UUID().uuidString + "." + ext)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let h = try? FileHandle(forWritingTo: target)
        lock.lock(); expected = length; file = target; handle = h; lock.unlock()
        if h == nil { finish(.failed("Could not write the temporary file.")) }
    }

    private func body(_ d: Data) {
        lock.lock()
        var failed = false, complete = false
        if !finished, let h = handle {
            let take = d.prefix(Int(min(Int64(d.count), expected - got)))
            do { try h.write(contentsOf: take); got += Int64(take.count) } catch { failed = true }
            complete = got >= expected
        }
        lock.unlock()
        if failed { finish(.failed("Could not write the temporary file.")) }
        else if complete, let f = file { finish(.file(f)) }
    }

    private func closed() { finish(.failed("The transfer ended early.")) }

    private func finish(_ outcome: Outcome?) {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        try? handle?.close(); handle = nil
        let partial = file
        lock.unlock()
        watchdog?.cancel()
        streamer.cancel()
        if case .file? = outcome {} else if let partial { try? FileManager.default.removeItem(at: partial) }
        if let outcome { done(outcome) }
    }
}

// MARK: - The player

@MainActor
final class MediaRenderer: ObservableObject {
    @Published var on: Bool { didSet { if on != oldValue { UserDefaults.standard.set(on, forKey: "aureon.renderer.on"); apply() } } }
    @Published private(set) var message: String?
    @Published private(set) var running = false
    let name = "Aureon (\(Host.current().localizedName ?? "Mac"))"

    weak var model: PlayerModel?

    /// One address another app gave us, and what has become of it.
    private struct Media {
        var uri = "", metadata = ""
        var url: URL?
        var source: IncomingFetch.Outcome?
        var fetch: IncomingFetch?
        var itemID: UUID?
        var duration = 0.0
    }
    private var current = Media(), next = Media()
    private var wantsPlay = false
    private var server: LANServer?
    private var ssdp: SSDPResponder?
    private var watcher: Task<Void, Never>?
    private var subscribers: [String: (url: URL, service: String, expires: Date, seq: Int)] = [:]
    private var lastState = ""

    private var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("aureon-incoming", isDirectory: true) }

    var uuid: String {
        if let u = UserDefaults.standard.string(forKey: "aureon.renderer.uuid"), UUID(uuidString: u) != nil { return u }
        let u = UUID().uuidString.lowercased()
        UserDefaults.standard.set(u, forKey: "aureon.renderer.uuid")
        return u
    }

    init() { on = UserDefaults.standard.bool(forKey: "aureon.renderer.on") }

    func apply() {
        shutdown()
        message = nil
        guard on, model != nil else { return }
        let s = LANServer(handler: Self.handler(for: self))
        do {
            let port = try s.start()
            let d = SSDPResponder(uuid: uuid, port: port)
            try d.start()
            server = s; ssdp = d; running = true
        } catch {
            let why = "The network player could not start: \(error.localizedDescription)"
            s.stop(); on = false; message = why      // switching off clears the message, so it is set afterwards
            return
        }
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.watch()
            }
        }
    }

    func shutdown() {
        watcher?.cancel(); watcher = nil
        ssdp?.stop(); ssdp = nil
        server?.stop(); server = nil
        current.fetch?.cancel(); next.fetch?.cancel()
        current = Media(); next = Media(); wantsPlay = false; subscribers = [:]; running = false
        try? FileManager.default.removeItem(at: folder)
    }

    private nonisolated static func handler(for r: MediaRenderer) -> LANServer.Handler {
        { [weak r] req in await r?.handle(req) ?? .status(503) }
    }

    // MARK: requests

    func handle(_ r: HTTPRequest) -> HTTPReply {
        guard let port = server?.port, LANGuard.hostAllowed(r.headers["host"], port: port), r.headers["origin"] == nil else { return .status(403) }
        let xml = "text/xml; charset=\"utf-8\""
        switch r.method {
        case "GET", "HEAD":
            if r.path == "/description.xml" { return .data(Data(RendererDescription.device(name: name, uuid: uuid).utf8), type: xml) }
            if r.path.hasSuffix(".xml"), let s = RendererDescription.scpd(String(r.path.dropFirst().dropLast(4))) { return .data(Data(s.utf8), type: xml) }
            return .status(404)
        case "SUBSCRIBE": return subscribe(r)
        case "UNSUBSCRIBE": subscribers[r.headers["sid"] ?? ""] = nil; return .status(200)
        case "POST":
            guard let a = RendererXML.action(r.body) else { return .status(400) }
            let service: String
            let result: [(String, String)]?
            switch r.path {
            case "/ctl/avt": service = RendererDescription.transport; result = transport(a.name, a.args)
            case "/ctl/rc": service = RendererDescription.rendering; result = rendering(a.name, a.args)
            case "/ctl/cm": service = RendererDescription.connection; result = connections(a.name)
            default: return .status(404)
            }
            guard let result else { return fault(401, "Invalid Action or arguments") }
            return .data(SOAP.envelope(service: service, action: a.name + "Response", args: result), type: xml)
        default: return .status(405)
        }
    }

    private func fault(_ code: Int, _ text: String) -> HTTPReply {
        let body = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><s:Fault>"
            + "<faultcode>s:Client</faultcode><faultstring>UPnPError</faultstring><detail><UPnPError xmlns=\"urn:schemas-upnp-org:control-1-0\"><errorCode>\(code)</errorCode><errorDescription>\(xmlEscape(text))</errorDescription></UPnPError></detail></s:Fault></s:Body></s:Envelope>"
        return .data(Data(body.utf8), type: "text/xml; charset=\"utf-8\"", status: 500)
    }

    private var isOurs: Bool { model.map { $0.isActive && current.itemID != nil && $0.status.trackID == current.itemID } ?? false }

    private var transportState: String {
        if wantsPlay && current.itemID == nil { return "TRANSITIONING" }
        if current.uri.isEmpty { return "NO_MEDIA_PRESENT" }
        guard isOurs, let m = model else { return "STOPPED" }
        switch m.status.state {
        case .playing: return "PLAYING"
        case .paused: return "PAUSED_PLAYBACK"
        case .idle, .loading: return "TRANSITIONING"
        }
    }

    private func transport(_ action: String, _ args: [String: String]) -> [(String, String)]? {
        guard let m = model else { return nil }
        let position = isOurs ? m.status.position : 0
        if isOurs, m.status.duration > 0 { current.duration = m.status.duration }
        let duration = RendererXML.time(current.duration)
        switch action {
        case "SetAVTransportURI":
            let uri = args["CurrentURI"] ?? ""
            let url = RendererXML.playable(uri)
            guard url != nil || uri.isEmpty else { return nil }
            let playing = transportState == "PLAYING" || transportState == "TRANSITIONING"
            if isOurs { m.player.stop() }
            current.fetch?.cancel(); next.fetch?.cancel()
            current = Media(uri: uri, metadata: args["CurrentURIMetaData"] ?? "", url: url); next = Media()
            wantsPlay = playing && url != nil
            if url != nil { fetch(isNext: false) }
        case "SetNextAVTransportURI":
            let uri = args["NextURI"] ?? ""
            let url = RendererXML.playable(uri)
            guard url != nil || uri.isEmpty else { return nil }
            next.fetch?.cancel()
            if let id = next.itemID { m.remove(ids: [id]) }
            next = Media(uri: uri, metadata: args["NextURIMetaData"] ?? "", url: url)
            if url != nil { fetch(isNext: true) }
        case "Play":
            guard current.url != nil else { return nil }
            if isOurs { m.player.send(.setPaused(false)) }
            else {
                wantsPlay = true
                if let id = current.itemID, m.items.contains(where: { $0.id == id }) { wantsPlay = false; m.play(id) }
                else if current.source != nil { startCurrent() }
                else if current.fetch == nil { fetch(isNext: false) }
            }
        case "Pause": wantsPlay = false; if isOurs { m.player.send(.setPaused(true)) }
        case "Stop": wantsPlay = false; if isOurs { m.player.stop() }
        case "Seek":
            guard ["REL_TIME", "ABS_TIME"].contains(args["Unit"] ?? ""), let t = SOAP.parseTime(args["Target"] ?? "") else { return nil }
            if isOurs { m.player.send(.seekTo(t.seconds)) }
        case "Next": if isOurs { m.player.send(.next) }
        case "Previous": if isOurs { m.player.send(.seekTo(0)) }
        case "GetTransportInfo": return [("CurrentTransportState", transportState), ("CurrentTransportStatus", "OK"), ("CurrentSpeed", "1")]
        case "GetPositionInfo":
            let at = RendererXML.time(position)
            return [("Track", current.uri.isEmpty ? "0" : "1"), ("TrackDuration", duration), ("TrackMetaData", current.metadata), ("TrackURI", current.uri),
                    ("RelTime", at), ("AbsTime", at), ("RelCount", "2147483647"), ("AbsCount", "2147483647")]
        case "GetMediaInfo":
            return [("NrTracks", current.uri.isEmpty ? "0" : "1"), ("MediaDuration", duration), ("CurrentURI", current.uri), ("CurrentURIMetaData", current.metadata),
                    ("NextURI", next.uri), ("NextURIMetaData", next.metadata), ("PlayMedium", "NETWORK"), ("RecordMedium", "NOT_IMPLEMENTED"), ("WriteStatus", "NOT_IMPLEMENTED")]
        case "GetTransportSettings": return [("PlayMode", "NORMAL"), ("RecQualityMode", "NOT_IMPLEMENTED")]
        case "GetDeviceCapabilities": return [("PlayMedia", "NETWORK"), ("RecMedia", "NOT_IMPLEMENTED"), ("RecQualityModes", "NOT_IMPLEMENTED")]
        default: return nil
        }
        return []
    }

    private func rendering(_ action: String, _ args: [String: String]) -> [(String, String)]? {
        guard let m = model else { return nil }
        switch action {
        case "GetVolume": return [("CurrentVolume", "\(Int((Double(m.volume) * 100).rounded()))")]
        case "SetVolume":
            guard let v = Int(args["DesiredVolume"] ?? "") else { return nil }
            m.setVolume(Float(max(0, min(100, v))) / 100)       // held to the volume limit there
            return []
        case "GetMute": return [("CurrentMute", m.hasVolume && m.volume == 0 ? "1" : "0")]
        case "SetMute":
            let want = ["1", "true", "yes"].contains((args["DesiredMute"] ?? "").lowercased())
            if m.hasVolume, want != (m.volume == 0) { m.toggleMute() }
            return []
        default: return nil
        }
    }

    private func connections(_ action: String) -> [(String, String)]? {
        switch action {
        case "GetProtocolInfo": return [("Source", ""), ("Sink", RendererDescription.sinkProtocols)]
        case "GetCurrentConnectionIDs": return [("ConnectionIDs", "0")]
        case "GetCurrentConnectionInfo":
            return [("RcsID", "0"), ("AVTransportID", "0"), ("ProtocolInfo", ""), ("PeerConnectionManager", ""), ("PeerConnectionID", "-1"), ("Direction", "Input"), ("Status", "OK")]
        default: return nil
        }
    }

    // MARK: loading and playing

    private func fetch(isNext: Bool) {
        guard let url = isNext ? next.url : current.url else { return }
        let f = IncomingFetch(url: url, folder: folder, done: Self.arrival(self, url: url))
        if isNext { next.fetch = f } else { current.fetch = f }
        f.start()
    }

    private nonisolated static func arrival(_ r: MediaRenderer, url: URL) -> @Sendable (IncomingFetch.Outcome) -> Void {
        { [weak r] outcome in Task { @MainActor in r?.arrived(outcome, from: url) } }
    }

    private func arrived(_ outcome: IncomingFetch.Outcome, from url: URL) {
        if case .failed(let why) = outcome {
            message = why
            if current.url == url { current.fetch = nil; wantsPlay = false } else if next.url == url { next = Media() }
            return
        }
        message = nil
        if current.url == url, current.source == nil {
            current.source = outcome; current.fetch = nil
            if wantsPlay { startCurrent() }
        } else if next.url == url, next.source == nil {
            next.source = outcome; next.fetch = nil
            queueNext()
        } else if case .file(let f) = outcome { try? FileManager.default.removeItem(at: f) }
    }

    private func startCurrent() {
        guard let m = model, let url = current.url, let source = current.source else { return }
        wantsPlay = false
        let info = RendererXML.describe(didl: current.metadata)
        let local: URL?
        if case .file(let f) = source { local = f } else { local = nil }
        current.itemID = m.playIncoming(url: url, file: local, title: info.title, artist: info.artist, album: info.album)
        next.itemID = nil
        queueNext()
    }

    /// Puts the next track after the current one, so the change is gapless.
    private func queueNext() {
        guard let m = model, next.itemID == nil, current.itemID != nil, let url = next.url, case .file(let f)? = next.source else { return }
        let info = RendererXML.describe(didl: next.metadata)
        next.itemID = m.queueIncoming(url: url, file: f, title: info.title, artist: info.artist, album: info.album)
    }

    /// Follows the engine: moves on to the next track, and tells subscribers when the state changes.
    private func watch() {
        guard let m = model else { return }
        if let id = next.itemID, m.status.trackID == id {
            current = next; next = Media()
        } else if next.itemID == nil, next.source != nil, next.url != nil, current.itemID != nil, !m.isActive, m.status.finished, m.status.trackID == current.itemID, lastState == "PLAYING" {
            // the next address is an endless stream, or arrived too late to be queued
            current = next; next = Media(); wantsPlay = true
            startCurrent()
        }
        let state = transportState
        guard state != lastState else { return }
        lastState = state
        let now = Date()
        subscribers = subscribers.filter { $0.value.expires > now }
        for sid in subscribers.keys where subscribers[sid]?.service == "avt" { notify(sid) }
    }

    // MARK: events

    private func subscribe(_ r: HTTPRequest) -> HTTPReply {
        let service = String(r.path.dropFirst("/evt/".count))
        guard r.path.hasPrefix("/evt/"), ["avt", "rc", "cm"].contains(service) else { return .status(404) }
        let expires = Date().addingTimeInterval(1800)
        let sid: String
        if let old = r.headers["sid"] {
            guard subscribers[old] != nil else { return .status(412) }
            sid = old; subscribers[sid]?.expires = expires
        } else {
            // events go only to the device that asked for them
            let callback = (r.headers["callback"] ?? "").split(whereSeparator: { $0 == "<" || $0 == ">" }).first.map(String.init) ?? ""
            guard let u = URL(string: callback), u.scheme == "http", u.host == r.remote, LANGuard.isPrivate(r.remote) else { return .status(412) }
            subscribers = subscribers.filter { $0.value.expires > Date() }
            guard subscribers.count < 12 else { return .status(503) }
            sid = "uuid:" + UUID().uuidString.lowercased()
            subscribers[sid] = (u, service, expires, 0)
            Task { [weak self] in try? await Task.sleep(nanoseconds: 100_000_000); self?.notify(sid) }
        }
        return HTTPReply(headers: [("SID", sid), ("TIMEOUT", "Second-1800")])
    }

    private func notify(_ sid: String) {
        guard let s = subscribers[sid] else { return }
        subscribers[sid]?.seq = s.seq + 1
        var properties: [(String, String)]
        switch s.service {
        case "avt":
            properties = [("LastChange", "<Event xmlns=\"urn:schemas-upnp-org:metadata-1-0/AVT/\"><InstanceID val=\"0\"><TransportState val=\"\(transportState)\"/>"
                + "<AVTransportURI val=\"\(xmlEscape(current.uri))\"/><CurrentTrackURI val=\"\(xmlEscape(current.uri))\"/></InstanceID></Event>")]
        case "rc":
            let v = Int((Double(model?.volume ?? 0) * 100).rounded())
            properties = [("LastChange", "<Event xmlns=\"urn:schemas-upnp-org:metadata-1-0/RCS/\"><InstanceID val=\"0\"><Volume channel=\"Master\" val=\"\(v)\"/></InstanceID></Event>")]
        default: properties = [("SinkProtocolInfo", RendererDescription.sinkProtocols), ("SourceProtocolInfo", ""), ("CurrentConnectionIDs", "0")]
        }
        let body = "<?xml version=\"1.0\"?><e:propertyset xmlns:e=\"urn:schemas-upnp-org:event-1-0\">"
            + properties.map { "<e:property><\($0.0)>\(xmlEscape($0.1))</\($0.0)></e:property>" }.joined() + "</e:propertyset>"
        Self.deliver(body, to: s.url, sid: sid, seq: s.seq)
    }

    private nonisolated static func deliver(_ body: String, to url: URL, sid: String, seq: Int) {
        guard let host = url.host, let port = NWEndpoint.Port(rawValue: UInt16(clamping: url.port ?? 80)) else { return }
        let path = url.path.isEmpty ? "/" : url.path + (url.query.map { "?" + $0 } ?? "")
        let message = "NOTIFY \(path) HTTP/1.1\r\nHOST: \(host):\(port.rawValue)\r\nCONTENT-TYPE: text/xml; charset=\"utf-8\"\r\nNT: upnp:event\r\nNTS: upnp:propchange\r\nSID: \(sid)\r\nSEQ: \(seq)\r\nCONTENT-LENGTH: \(body.utf8.count)\r\nCONNECTION: close\r\n\r\n\(body)"
        let c = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let queue = DispatchQueue.global(qos: .utility)
        c.stateUpdateHandler = { st in
            switch st {
            case .ready: c.send(content: Data(message.utf8), completion: .contentProcessed { _ in c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { _, _, _, _ in c.cancel() } })
            case .failed, .waiting: c.cancel()
            default: break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 5) { c.cancel() }
    }
}

// MARK: - Queueing what arrived

extension PlayerModel {
    private func incomingItem(_ id: UUID, url: URL, file: URL?, title: String, artist: String, album: String) -> QueueItem {
        var item = QueueItem(id: id, url: file ?? url, title: title.isEmpty ? url.deletingPathExtension().lastPathComponent : title)
        item.artist = artist; item.album = album
        if file == nil { item.remotePath = url.absoluteString; item.isStream = true; item.artSource = .none }
        item.locked = !title.isEmpty || file == nil
        return item
    }

    /// Music sent from another app replaces the queue and starts. `file` is nil for an endless stream, which plays the way radio does.
    func playIncoming(url: URL, file: URL?, title: String, artist: String, album: String) -> UUID? {
        clear()
        let entries = player.append([file?.path ?? url.absoluteString])
        guard let e = entries.first else { return nil }
        items = [incomingItem(e.id, url: url, file: file, title: title, artist: artist, album: album)]
        play(e.id)
        return e.id
    }

    func queueIncoming(url: URL, file: URL, title: String, artist: String, album: String) -> UUID? {
        guard let e = player.append([file.path]).first else { return nil }
        items.append(incomingItem(e.id, url: url, file: file, title: title, artist: artist, album: album))
        return e.id
    }
}
