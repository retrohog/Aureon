import Foundation
import SwiftUI
import AppKit
import SlskCore

// Soulseek, with no internet: a fake server and fake peers on the loopback interface. The client itself refuses any other host while tests run.

private func wait(_ t: Double = 10, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(t)
    while Date() < end { if cond() { return true }; Thread.sleep(forTimeInterval: 0.01) }
    return cond()
}

private final class SBox<T>: @unchecked Sendable {
    private let l = NSLock(); private var v: T
    init(_ v: T) { self.v = v }
    var value: T { get { l.lock(); defer { l.unlock() }; return v } set { l.lock(); v = newValue; l.unlock() } }
    func mutate(_ f: (inout T) -> Void) { l.lock(); f(&v); l.unlock() }
}

private final class FakeServer: @unchecked Sendable {
    let loop = SlskLoop()
    var port: UInt16 = 0
    let passwords: SBox<[String: String]> = SBox(["me": "secret"])
    let addresses: SBox<[String: (String, UInt16)]> = SBox([:])
    let codes: SBox<[UInt32]> = SBox([])
    let clientPort = SBox<UInt16>(0)
    let logins = SBox(0)
    let links = SBox<[SlskLink]>([])
    let onSearch = SBox<((UInt32, String) -> Void)?>(nil)
    /// Answers every ConnectToPeer as if the other person could not reach the client.
    let cantConnect = SBox(false)

    init() {
        loop.start()
        port = loop.listen(port: 0, loopbackOnly: true) { [self] l in
            var parser = SlskFrameParser()
            links.mutate { $0.append(l) }
            l.onData = { d in for f in parser.feed(d) { self.handle(f, l) } }
        } ?? 0
    }
    func dropAll() { for l in links.value { l.close() }; links.value = [] }
    func stop() { dropAll(); loop.stop() }

    private func handle(_ f: SlskFrame, _ l: SlskLink) {
        codes.mutate { $0.append(f.code) }
        var r = SlskReader(f.payload)
        switch f.code {
        case SlskCode.login:
            let u = r.string() ?? "", p = r.string() ?? ""; _ = r.u32(); let h = r.string() ?? ""
            logins.mutate { $0 += 1 }
            var w = SlskWriter()
            if passwords.value[u] == p, h == SlskMessages.md5Hex(u + p) { w.bool(true); w.string("Welcome"); w.u32(0x7f000001); w.string(SlskMessages.md5Hex(p)); w.bool(false) }
            else { w.bool(false); w.string("INVALIDPASS") }
            l.send(SlskFrame(code: SlskCode.login, payload: w.data))
        case SlskCode.setListenPort: clientPort.value = UInt16(r.u32() ?? 0)
        case SlskCode.getPeerAddress:
            let u = r.string() ?? ""
            if let a = addresses.value[u] { l.send(SlskPeerAddress.encode(user: u, host: a.0, port: a.1)) }
            else { l.send(SlskPeerAddress.encode(user: u, host: "0.0.0.0", port: 0)) }
        case SlskCode.fileSearch: onSearch.value?(r.u32() ?? 0, r.string() ?? "")
        case SlskCode.connectToPeer:
            if cantConnect.value, let t = r.u32() { var w = SlskWriter(); w.u32(t); l.send(SlskFrame(code: SlskCode.cantConnectToPeer, payload: w.data)) }
        default: break
        }
    }
}

/// A peer that has files: answers QueueUpload, sends TransferRequest, opens the file link to the client and sends the bytes.
private final class FakeUploader: @unchecked Sendable {
    enum Mode { case normal, abortAfter(Int), short(Int), hold(Int) }
    /// How the file link gets to the client: the peer opens it itself, sends its first bytes in separate pieces, or has the server ask the client to open it.
    enum Link { case direct, splitStart, relayed }
    let link = SBox<Link>(.direct)
    let relay = SBox<((UInt16, UInt32) -> Void)?>(nil)
    let loop = SlskLoop()
    var port: UInt16 = 0
    let name: String
    let data: Data
    let announcedSize: UInt64
    let mode: SBox<Mode>
    let serverPort: SBox<UInt16>
    let offsets = SBox<[UInt64]>([])
    let queued = SBox<[String]>([])
    let gate = DispatchSemaphore(value: 0)
    let clientPort: () -> UInt16
    let denies: SBox<String?> = SBox(nil)
    let queueOnly = SBox(false)

    init(name: String, data: Data, announced: UInt64? = nil, mode: Mode = .normal, clientPort: @escaping () -> UInt16) {
        self.name = name; self.data = data; announcedSize = announced ?? UInt64(data.count); self.mode = SBox(mode); serverPort = SBox(0); self.clientPort = clientPort
        loop.start()
        port = loop.listen(port: 0, loopbackOnly: true) { [self] l in
            var buf = Data(), inited = false; var parser = SlskFrameParser()
            l.onData = { d in
                if !inited {
                    buf.append(d); guard buf.count >= 4, buf.count >= 4 + Int(buf.u32(at: 0)) else { return }
                    let n = 4 + Int(buf.u32(at: 0)); let rest = Data(buf.dropFirst(n)); inited = true; buf = Data()
                    for f in parser.feed(rest) { self.handle(f, l) }; return
                }
                for f in parser.feed(d) { self.handle(f, l) }
            }
        } ?? 0
    }
    func stop() { loop.stop() }

    private func handle(_ f: SlskFrame, _ l: SlskLink) {
        if f.code == SlskCode.queueUpload {
            var r = SlskReader(f.payload); let path = r.string() ?? ""
            queued.mutate { $0.append(path) }
            if let why = denies.value { l.send(SlskMessages.uploadDenied(path: path, reason: why)); return }
            l.send(SlskMessages.placeInQueue(path: path, place: 14))
            if queueOnly.value { return }
            Thread.sleep(forTimeInterval: 0.05)
            l.send(SlskMessages.transferRequest(direction: 1, token: 77, path: path, size: announcedSize))
        } else if f.code == SlskCode.transferResponse, let r = SlskTransferResponse.parse(f), r.allowed {
            DispatchQueue.global().async { self.sendFile(token: r.token) }
        }
    }

    private func sendFile(token: UInt32) {
        let offset = SBox<UInt64?>(nil); let buf = SBox(Data())
        let linkBox = SBox<SlskLink?>(nil)
        func onOffsetData(_ d: Data) { buf.mutate { $0.append(d) }; if buf.value.count >= 8, offset.value == nil { var r = SlskReader(buf.value); offset.value = r.u64() } }
        switch link.value {
        case .relayed:
            // the client is asked by the server to connect to us; we answer its PierceFirewall and then start the file link
            guard let port = loop.listen(port: 0, loopbackOnly: true, onAccept: { l in
                linkBox.value = l
                var first = Data(); var pierced = false
                l.onData = { d in
                    if !pierced { first.append(d); guard first.count >= 9 else { return }; pierced = true; var w = SlskWriter(); w.u32(token); l.send(w.data); onOffsetData(Data(first.dropFirst(9))); return }
                    onOffsetData(d)
                }
            }) else { return }
            relay.value?(port, 5150)
            guard wait(5, { linkBox.value != nil }) else { return }
        case .direct, .splitStart:
            guard let f = loop.connect(host: "127.0.0.1", port: clientPort(), label: "F") else { return }
            linkBox.value = f
            f.onData = { d in onOffsetData(d) }
            let split = link.value == .splitStart
            f.onConnect = {
                f.send(SlskMessages.peerInit(user: self.name, type: "F", token: 0))
                if split { Thread.sleep(forTimeInterval: 0.25) }
                var w = SlskWriter(); w.u32(token); f.send(w.data)
            }
        }
        guard let f = { () -> SlskLink? in _ = wait(5, { linkBox.value != nil }); return linkBox.value }() else { return }
        guard wait(5, { offset.value != nil }), let off = offset.value else { return }
        offsets.mutate { $0.append(off) }
        let body = data.dropFirst(Int(off))
        switch mode.value {
        case .normal: f.send(Data(body))
        case .abortAfter(let n):
            f.send(Data(body.prefix(n))); Thread.sleep(forTimeInterval: 0.2); f.close()
            mode.value = .normal                                    // the retry gets everything
        case .short(let n): f.send(Data(body.prefix(n))); Thread.sleep(forTimeInterval: 0.2); f.close()
        case .hold(let n): f.send(Data(body.prefix(n))); gate.wait(); f.send(Data(body.dropFirst(n)))
        }
    }
}

private func bytes(_ n: Int, seed: UInt8 = 7) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }) }

/// Like `wait`, but lets the model's work on the main thread run.
private func pump(_ t: Double = 10, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(t)
    while Date() < end { if cond() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    return cond()
}

private func songFiles(_ names: Range<Int>, ext: String = "flac") -> [SlskFileResult] {
    names.map { SlskFileResult(path: "S\\A\\B\\\($0).\(ext)", size: 1000, ext: ext, bitrate: nil, duration: nil, sampleRate: 44100, bitDepth: 16, vbr: false) }
}

private struct Rig {
    let dir: URL, server: FakeServer, client: SlskClient, downloads: URL, incomplete: URL
    var store: SlskStore { client.store }
    init(retryBase: Double = 0.05, maxAttempts: Int = 5) {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("slsk-\(UUID().uuidString)")
        downloads = dir.appendingPathComponent("Downloads"); incomplete = dir.appendingPathComponent(".incomplete")
        try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        server = FakeServer()
        var c = SlskConfig(downloadsDir: downloads, incompleteDir: incomplete)
        c.host = "127.0.0.1"; c.port = server.port; c.username = "me"; c.password = "secret"; c.retryBase = retryBase; c.maxAttempts = maxAttempts; c.reconnectBase = 0.1; c.peerTimeout = 3
        client = SlskClient(config: c, store: SlskStore(url: nil), log: SlskLog(), loop: SlskLoop())
        client.startPublishing()
    }
    func online() -> Bool { client.connect(); return wait { client.snapshotNow().state.isOnline } }
    func close() { client.shutdown(); server.stop(); try? FileManager.default.removeItem(at: dir) }
}

struct SoulseekTests {
    func wireFormat() {
        var w = SlskWriter(); w.u32(1); w.string("héllo"); w.u64(1 << 40); w.bool(true)
        var r = SlskReader(w.data)
        expect(r.u32() == 1 && r.string() == "héllo" && r.u64() == 1 << 40 && r.bool() == true && r.isAtEnd, "integers and strings round-trip, little endian")
        expect(SlskReader(Data([5, 0, 0])).remaining == 3)
        var short = SlskReader(Data([9, 0, 0, 0, 65])); expect(short.string() == nil, "a string longer than the data is refused")
        let a = SlskMessages.login(user: "me", password: "secret").encoded() + SlskMessages.ping.encoded() + SlskMessages.fileSearch(token: 5, query: "miles davis").encoded()
        for chunk in [1, 3, 7, 1000] {
            var p = SlskFrameParser(); var got: [SlskFrame] = []; var i = 0
            while i < a.count { got += p.feed(a.subdata(in: i..<min(a.count, i + chunk))); i += chunk }
            expect(got.map(\.code) == [1, 32, 26] && p.pending == 0, "frames survive chunks of \(chunk) bytes")
        }
        var big = SlskFrameParser(); var hdr = SlskWriter(); hdr.u32(0x7fff_ffff); hdr.u32(1); _ = big.feed(hdr.data); expect(big.failed, "an absurd frame length ends the stream")
        let login = SlskMessages.login(user: "me", password: "secret")
        var lr = SlskReader(login.payload); _ = lr.string(); _ = lr.string(); _ = lr.u32()
        expect(lr.string() == SlskMessages.md5Hex("mesecret"), "the login carries md5(username + password)")
        expect(SlskMessages.md5Hex("a") == "0cc175b9c0f1b6a831c399e269772661", "md5 matches the known value")
        let z = bytes(5000); expect(SlskZlib.inflate(SlskZlib.deflate(z)) == z, "zlib round-trip")
        var bad = SlskZlib.deflate(z); bad[bad.count - 1] ^= 0xff; expect(SlskZlib.inflate(bad) == nil, "a damaged checksum is refused")
        expect(SlskZlib.inflate(Data([1, 2, 3])) == nil, "garbage is refused")
        let res = SlskSearchResponse(user: "alice", token: 9, files: [SlskFileResult(path: "S\\Artist\\Album\\01 A.flac", size: 30_000_000, ext: "flac", bitrate: 900, duration: 200, sampleRate: 96000, bitDepth: 24, vbr: false)], freeSlot: true, speed: 1_000_000, queueLength: 3)
        expect(SlskSearchResponse.parse(SlskSearchResponse.encode(res)) == res, "a search response with attributes round-trips")
        // streams made by a real zlib (three compression levels), as other clients send them
        func hex(_ h: String) -> Data { Data(stride(from: 0, to: h.count, by: 2).map { UInt8(h[h.index(h.startIndex, offsetBy: $0)...h.index(h.startIndex, offsetBy: $0 + 1)], radix: 16)! }) }
        for h in ["78016365606048ccc94c4ee5043298809891074804c738c638c518eaa5e52426b75f13028a3030b00031880f5204020e8c40c540fa041033720309882623bddc0263981e66a030908b55cb8d6b0c0c207910000054bc12b6",
                  "789c6365606048ccc94c4ee5043298809891074804c738c638c518eaa5e52426b75f13620001162006f1991820c08111a818489f0069e2866b32d2cb2d3086e96106622017ab961bd720f220000054bc12b6",
                  "78da6365606048ccc94c4ee5043298809891074804c738c638c518eaa5e52426b75f13620001162006f1991820c08111a818489f0069e2866b32d2cb2d3086e96106622017ab961bd720f220000054bc12b6"] {
            let r = SlskSearchResponse.parse(SlskFrame(code: SlskCode.fileSearchResponse, payload: hex(h)))
            expect(r?.user == "alice" && r?.token == 9 && r?.files.count == 2 && r?.files[0].bitrate == 320 && r?.files[0].duration == 200 && r?.freeSlot == true && r?.speed == 55000 && r?.queueLength == 3, "a result made by the real zlib reads correctly: \(String(describing: r))")
        }
        let pa = SlskPeerAddress.encode(user: "u", host: "10.1.2.3", port: 2234)
        expect(SlskPeerAddress.parse(pa)?.host == "10.1.2.3" && SlskPeerAddress.parse(pa)?.port == 2234, "addresses keep their octet order")
        // the bytes a real server sends for 192.168.1.10 are 0a 01 a8 c0
        var rawAddr = SlskWriter(); rawAddr.string("u"); rawAddr.raw(Data([0x0a, 0x01, 0xa8, 0xc0])); rawAddr.u32(2234)
        expect(SlskPeerAddress.parse(SlskFrame(code: SlskCode.getPeerAddress, payload: rawAddr.data))?.host == "192.168.1.10", "an address read from the real wire bytes is 192.168.1.10")
        var rawConn = SlskWriter(); rawConn.string("u"); rawConn.string("P"); rawConn.raw(Data([0x0a, 0x01, 0xa8, 0xc0])); rawConn.u32(2234); rawConn.u32(7); rawConn.bool(false)
        expect(SlskConnectToPeer.parse(SlskFrame(code: SlskCode.connectToPeer, payload: rawConn.data))?.host == "192.168.1.10", "so is a ConnectToPeer address")
        let tr = SlskMessages.transferRequest(direction: 1, token: 4, path: "x\\y.flac", size: 99)
        expect(SlskTransferRequest.parse(tr) == SlskTransferRequest(direction: 1, token: 4, path: "x\\y.flac", size: 99))
        let d = SlskPaths.destination(remote: "Music\\Miles Davis\\Kind of Blue\\01 So What.flac", in: URL(fileURLWithPath: "/dl"))
        expect(d.path == "/dl/Miles Davis/Kind of Blue/01 So What.flac", "Artist/Album from the remote path: \(d.path)")
        expect(!SlskPaths.destination(remote: "..\\..\\x\\..\\etc\\passwd", in: URL(fileURLWithPath: "/dl")).path.contains(".."), "a path cannot climb out of the downloads folder")
        let shares = SlskShares.build(files: [("/Users/me/Music/Jazz/Album/01.flac", 10), ("/Users/me/Other/x.flac", 5)], folders: ["/Users/me/Music/Jazz"])
        expect(shares.count == 1 && shares[0].virtualPath == "Jazz\\Album\\01.flac" && !shares[0].virtualPath.contains("Users"), "only ticked folders, no local path in the name: \(shares.map(\.virtualPath))")
        expect(SlskShares.parseList(SlskShares.listResponse(shares))?.first?.path == "Jazz\\Album\\01.flac", "the share list round-trips")
    }

    func loginAndReconnect() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online(), "logs in to the fake server")
        expect(wait { rig.server.codes.value.contains(SlskCode.sharedFoldersFiles) && rig.server.codes.value.contains(SlskCode.haveNoParent) && rig.server.codes.value.contains(SlskCode.setStatus) }, "sends listen port, status, share counts and HaveNoParent after login")
        expect(rig.client.snapshotNow().listenPort != 0 && rig.server.clientPort.value == rig.client.snapshotNow().listenPort, "tells the server its listening port")
        rig.server.dropAll()
        expect(wait { rig.server.logins.value >= 2 && rig.client.snapshotNow().state.isOnline }, "logs in again after the server drops the link")
        expect(!rig.client.log.all().contains { $0.text.contains("secret") }, "the password is never in the protocol log")
        let bad = Rig(); defer { bad.close() }
        bad.client.config.password = "wrong"; bad.client.connect()
        expect(wait { if case .failed(let r) = bad.client.snapshotNow().state { return r == "INVALIDPASS" } else { return false } }, "a wrong password is reported, not retried forever")
        let n = bad.server.logins.value; Thread.sleep(forTimeInterval: 0.5); expect(bad.server.logins.value == n, "no retry after a refused login")
    }

    func realNetworkIsBlocked() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("slsk-\(UUID().uuidString)")
        var c = SlskConfig(downloadsDir: dir, incompleteDir: dir); c.username = "x"; c.password = "y"
        let client = SlskClient(config: c, store: SlskStore(url: nil)); defer { client.shutdown() }
        client.connect()
        expect(wait(3) { if case .failed(let r) = client.snapshotNow().state { return r.hasPrefix("Blocked") } else { return false } }, "tests never connect to server.slsknet.org")
    }

    func searchResults() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        let res = SlskSearchResponse(user: "alice", token: 0, files: (0..<40).map { SlskFileResult(path: "S\\A\\B\\\($0).flac", size: 1000, ext: "flac", bitrate: nil, duration: nil, sampleRate: 44100, bitDepth: 16, vbr: false) }, freeSlot: true, speed: 5, queueLength: 0)
        rig.server.onSearch.value = nil
        rig.client.search("kind of blue")
        expect(wait { rig.client.log.all().contains { $0.text.hasPrefix("FileSearch") } })
        let token = UInt32(rig.client.log.all().last { $0.text.hasPrefix("FileSearch") }!.text.split(separator: " ").last!)!
        var mine = res; mine.token = token
        let loop = SlskLoop(); loop.start(); defer { loop.stop() }
        let l = loop.connect(host: "127.0.0.1", port: rig.client.listeningPort, label: "peer")!
        l.onConnect = { l.send(SlskMessages.peerInit(user: "alice", type: "P", token: 0)); l.send(SlskSearchResponse.encode(mine)) }
        expect(wait { rig.client.snapshotNow().resultCount == 40 }, "a zlib-compressed result from a peer who connects to us arrives")
        let snap = rig.client.snapshotNow()
        expect(snap.results.first?.user == "alice" && snap.results.first?.files.count == 40, "results are grouped by user")
        var stale = res; stale.token = token &+ 1
        l.send(SlskSearchResponse.encode(stale)); Thread.sleep(forTimeInterval: 0.3)
        expect(rig.client.snapshotNow().resultCount == 40, "results for an old search are dropped")
        rig.client.store.ban("alice", true); l.send(SlskSearchResponse.encode(mine)); Thread.sleep(forTimeInterval: 0.3)
        expect(rig.client.snapshotNow().resultCount == 40, "a blocked user's results are dropped")
    }

    /// A peer behind a firewall: it asks the server, the server tells us (code 18), we connect out and pierce, and its results arrive on our link.
    func searchResultsViaRelayedConnect() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        rig.client.search("relay test")
        expect(wait { rig.client.log.all().contains { $0.text.hasPrefix("FileSearch") } })
        let token = UInt32(rig.client.log.all().last { $0.text.hasPrefix("FileSearch") }!.text.split(separator: " ").last!)!
        let loop = SlskLoop(); loop.start(); defer { loop.stop() }
        let pierced = SBox<UInt32?>(nil)
        let res = SlskSearchResponse(user: "bob", token: token, files: [SlskFileResult(path: "S\\A\\B\\1.flac", size: 1000, ext: "flac", bitrate: nil, duration: nil, sampleRate: 44100, bitDepth: 16, vbr: false)], freeSlot: true, speed: 5, queueLength: 0)
        let port = loop.listen(port: 0, loopbackOnly: true) { l in
            var buf = Data()
            l.onData = { d in
                buf.append(d)
                guard buf.count >= 9, pierced.value == nil else { return }
                var r = SlskReader(buf); _ = r.u32(); if r.u8() == SlskCode.pierceFirewall { pierced.value = r.u32(); l.send(SlskSearchResponse.encode(res)) }
            }
        }!
        var w = SlskWriter(); w.string("bob"); w.string("P"); w.u32(0x7f000001); w.u32(UInt32(port)); w.u32(4242); w.bool(false)
        rig.server.links.value.first?.send(SlskFrame(code: SlskCode.connectToPeer, payload: w.data))
        expect(wait { pierced.value == 4242 }, "the client connects out and sends PierceFirewall with the server's token")
        expect(wait { rig.client.snapshotNow().resultCount == 1 }, "the result arrives over the link the client opened")
        let d = rig.client.snapshotNow().diag
        expect(d.relayRequests == 1 && d.relayConnected == 1 && d.responsesRead == 1 && d.searchesSent == 1 && d.listening && d.listenPort != 0, "the counters show where the search got to: \(d)")
    }

    /// Many peers answer at once, each sending its first bytes the moment it connects: none may be lost.
    func manyPeersAnswerAtOnce() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        rig.client.search("crowd")
        expect(wait { rig.client.log.all().contains { $0.text.hasPrefix("FileSearch") } })
        let token = UInt32(rig.client.log.all().last { $0.text.hasPrefix("FileSearch") }!.text.split(separator: " ").last!)!
        let loop = SlskLoop(); loop.start(); defer { loop.stop() }
        let port = rig.client.listeningPort
        for i in 0..<40 {
            let res = SlskSearchResponse(user: "peer\(i)", token: token, files: [SlskFileResult(path: "S\\A\\B\\\(i).flac", size: 1000, ext: "flac", bitrate: nil, duration: nil, sampleRate: 44100, bitDepth: 16, vbr: false)], freeSlot: true, speed: 5, queueLength: 0)
            guard let l = loop.connect(host: "127.0.0.1", port: port, label: "p\(i)") else { continue }
            l.onConnect = { l.send(SlskMessages.peerInit(user: "peer\(i)", type: "P", token: 0) + SlskSearchResponse.encode(res).encoded()) }
        }
        expect(wait { rig.client.snapshotNow().resultCount == 40 }, "all 40 answers arrive: \(rig.client.snapshotNow().resultCount)")
        expect(rig.client.snapshotNow().diag.incomingLinks == 40, "40 incoming links counted")
    }

    func downloadResumeAbortAndSize() {
        // 1. a plain download, held half way: nothing is in the library folder until the file is whole
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        let file = bytes(600_000)
        let up = FakeUploader(name: "alice", data: file, mode: .hold(300_000), clientPort: { rig.client.listeningPort }); defer { up.stop() }
        rig.server.addresses.value["alice"] = ("127.0.0.1", up.port)
        let path = "Share\\Miles Davis\\Kind of Blue\\01 So What.flac"
        rig.client.download(user: "alice", path: path, size: UInt64(file.count))
        expect(wait { if case .queued(let p) = rig.client.snapshotNow().downloads.first?.state { return p == 14 } else { return false } } || rig.client.snapshotNow().downloads.first?.state == .transferring, "shows 'Queued, #14' from PlaceInQueue")
        expect(wait { rig.client.snapshotNow().downloads.first?.done ?? 0 >= 300_000 }, "bytes arrive")
        let inLibrary = (try? FileManager.default.subpathsOfDirectory(atPath: rig.downloads.path)) ?? ["?"]
        expect(inLibrary.isEmpty, "nothing is created in the watched downloads folder before the rename: \(inLibrary)")
        expect((try? FileManager.default.contentsOfDirectory(atPath: rig.incomplete.path))?.contains { $0.hasSuffix(".part") } == true, "the part file is in the incomplete folder")
        up.gate.signal()
        expect(wait { rig.client.snapshotNow().downloads.first?.state == .finished }, "finishes")
        let dest = rig.downloads.appendingPathComponent("Miles Davis/Kind of Blue/01 So What.flac")
        expect((try? Data(contentsOf: dest)) == file, "the file is complete and byte-identical at Artist/Album")
        expect(!((try? FileManager.default.contentsOfDirectory(atPath: rig.incomplete.path)) ?? []).contains { $0.hasSuffix(".part") }, "the part file is gone")
        expect(rig.store.historyCount() == 1, "the history keeps it")
        up.stop()

        // 2. resume from an existing part file
        let rig2 = Rig(); defer { rig2.close() }
        expect(rig2.online())
        let up2 = FakeUploader(name: "bob", data: file, clientPort: { rig2.client.listeningPort }); defer { up2.stop() }
        rig2.server.addresses.value["bob"] = ("127.0.0.1", up2.port)
        try? FileManager.default.createDirectory(at: rig2.incomplete, withIntermediateDirectories: true)
        try? file.prefix(250_000).write(to: rig2.incomplete.appendingPathComponent(SlskPaths.partName(user: "bob", remote: path)))
        rig2.client.download(user: "bob", path: path, size: UInt64(file.count))
        expect(wait { rig2.client.snapshotNow().downloads.first?.state == .finished }, "the resumed download finishes")
        expect(up2.offsets.value == [250_000], "asks the peer to start at the part file's size: \(up2.offsets.value)")
        expect((try? Data(contentsOf: rig2.downloads.appendingPathComponent("Miles Davis/Kind of Blue/01 So What.flac"))) == file, "resumed file is identical")

        // 3. aborted mid-file: retried and completed from where it stopped
        let rig3 = Rig(); defer { rig3.close() }
        expect(rig3.online())
        let up3 = FakeUploader(name: "carol", data: file, mode: .abortAfter(200_000), clientPort: { rig3.client.listeningPort }); defer { up3.stop() }
        rig3.server.addresses.value["carol"] = ("127.0.0.1", up3.port)
        rig3.client.download(user: "carol", path: path, size: UInt64(file.count))
        expect(wait(15) { rig3.client.snapshotNow().downloads.first?.state == .finished }, "an aborted transfer is retried and completes")
        expect(up3.offsets.value.count == 2 && up3.offsets.value[1] > 0, "the retry resumes after the bytes that arrived: \(up3.offsets.value)")
        expect((try? Data(contentsOf: rig3.downloads.appendingPathComponent("Miles Davis/Kind of Blue/01 So What.flac"))) == file, "retried file is identical")

        // 4. a peer that sends fewer bytes than it announced: never accepted as a file
        let rig4 = Rig(maxAttempts: 2); defer { rig4.close() }
        expect(rig4.online())
        let up4 = FakeUploader(name: "dave", data: file, mode: .short(100_000), clientPort: { rig4.client.listeningPort }); defer { up4.stop() }
        rig4.server.addresses.value["dave"] = ("127.0.0.1", up4.port)
        up4.mode.value = .short(100_000)
        rig4.client.download(user: "dave", path: path, size: UInt64(file.count))
        expect(wait(15) { if case .needsAttention = rig4.client.snapshotNow().downloads.first?.state { return true } else { return false } }, "a peer that stops short ends as 'needs attention' after the retries")
        expect(!FileManager.default.fileExists(atPath: rig4.downloads.appendingPathComponent("Miles Davis/Kind of Blue/01 So What.flac").path), "a short file is never put in place under its name")

        // 5. denied
        let rig5 = Rig(); defer { rig5.close() }
        expect(rig5.online())
        let up5 = FakeUploader(name: "erin", data: file, clientPort: { rig5.client.listeningPort }); defer { up5.stop() }
        up5.denies.value = "File not shared."
        rig5.server.addresses.value["erin"] = ("127.0.0.1", up5.port)
        rig5.client.download(user: "erin", path: path, size: UInt64(file.count))
        expect(wait { rig5.client.snapshotNow().downloads.first?.state == .needsAttention("File not shared.") }, "UploadDenied shows its reason as 'needs attention'")
    }

    /// A download must also finish when the peer's first bytes arrive in pieces, and when the server has to ask the client to open the file link.
    func downloadsFinishWhenTheLinkArrivesInOtherWays() {
        let file = bytes(400_000)
        let path = "Share\\Artist\\Album\\01 Song.flac"
        for (name, link) in [("split first bytes", FakeUploader.Link.splitStart), ("relayed through the server", .relayed)] {
            let rig = Rig(); defer { rig.close() }
            expect(rig.online())
            let up = FakeUploader(name: "alice", data: file, clientPort: { rig.client.listeningPort }); defer { up.stop() }
            up.link.value = link
            rig.server.addresses.value["alice"] = ("127.0.0.1", up.port)
            up.relay.value = { port, token in
                var w = SlskWriter(); w.string("alice"); w.string("F"); w.u32(0x7f000001); w.u32(UInt32(port)); w.u32(token); w.bool(false)
                rig.server.links.value.first?.send(SlskFrame(code: SlskCode.connectToPeer, payload: w.data))
            }
            rig.client.download(user: "alice", path: path, size: UInt64(file.count))
            expect(wait(12) { rig.client.snapshotNow().downloads.first?.state == .finished }, "\(name): the download finishes (state \(String(describing: rig.client.snapshotNow().downloads.first?.state)))")
            expect((try? Data(contentsOf: rig.downloads.appendingPathComponent("Artist/Album/01 Song.flac"))) == file, "\(name): the file is whole")
        }
    }

    func peerUnreachable() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        rig.client.config.maxAttempts = 1; rig.client.config.peerTimeout = 0.3
        rig.client.download(user: "ghost", path: "S\\A\\B\\1.flac", size: 10)
        expect(wait(10) { if case .needsAttention(let r) = rig.client.snapshotNow().downloads.first?.state { return r.contains("ghost") } else { return false } }, "an unreachable user ends as 'needs attention' with a reason")
    }

    /// Songs waiting in another person's queue do not use up the three slots, so a long queue never blocks the rest.
    func queuedDownloadsDoNotBlockOthers() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        let file = bytes(1000)
        let up = FakeUploader(name: "alice", data: file, mode: .hold(0), clientPort: { rig.client.listeningPort }); defer { up.stop() }
        up.queueOnly.value = true                               // it answers QueueUpload with a place in the queue and nothing more
        rig.server.addresses.value["alice"] = ("127.0.0.1", up.port)
        for i in 0..<8 { rig.client.download(user: "alice", path: "S\\A\\B\\\(i).flac", size: 1000) }
        expect(wait { rig.client.snapshotNow().downloads.filter { if case .queued = $0.state { return true } else { return false } }.count == 8 }, "all eight are queued with the other side, none stuck waiting: \(rig.client.snapshotNow().downloads.map(\.state))")

        func asked() -> Int { rig.client.log.all().filter { $0.text.hasPrefix("QueueUpload") }.count }
        let before = asked()
        rig.server.dropAll()
        expect(wait { rig.server.logins.value >= 2 && asked() >= before + 8 }, "after a new login every queued song is asked for again: \(asked()) of \(before + 8)")
    }

    /// A download that was cancelled can be started again from the search results, and Pause all outlasts the short pauses that protect playback.
    func cancelledDownloadsCanBeAskedForAgain() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        let file = bytes(200_000)
        let up = FakeUploader(name: "alice", data: file, clientPort: { rig.client.listeningPort }); defer { up.stop() }
        rig.server.addresses.value["alice"] = ("127.0.0.1", up.port)
        rig.client.pauseAll(true)
        rig.client.pauseTransfers(for: 0.2)
        rig.client.download(user: "alice", path: "S\\A\\B\\1.flac", size: UInt64(file.count))
        Thread.sleep(forTimeInterval: 0.6)
        expect(rig.client.snapshotNow().downloads.first?.state == .waiting, "still paused when the short pause is over")
        rig.client.cancel(id: rig.client.snapshotNow().downloads.first?.id ?? 0)
        expect(wait { rig.client.snapshotNow().downloads.first?.state == .needsAttention("Cancelled") })
        rig.client.pauseAll(false)
        rig.client.download(user: "alice", path: "S\\A\\B\\1.flac", size: UInt64(file.count))
        expect(wait(10) { rig.client.snapshotNow().downloads.first?.state == .finished }, "downloads after all: \(rig.client.snapshotNow().downloads.map(\.state))")
        expect(rig.client.snapshotNow().downloads.count == 1, "in its old place in the list")
    }

    /// Cancel all: unfinished downloads go (and their partial files), finished ones stay.
    func cancelAllRemovesUnfinishedAndKeepsFinished() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        let file = bytes(300_000)
        let up = FakeUploader(name: "alice", data: file, clientPort: { rig.client.listeningPort }); defer { up.stop() }
        rig.server.addresses.value["alice"] = ("127.0.0.1", up.port)
        rig.client.download(user: "alice", path: "S\\A\\B\\done.flac", size: UInt64(file.count))
        expect(wait(10) { rig.client.snapshotNow().downloads.first?.state == .finished }, "one download finishes first")
        let slow = FakeUploader(name: "bob", data: file, mode: .hold(100_000), clientPort: { rig.client.listeningPort }); defer { slow.stop(); slow.gate.signal() }
        rig.server.addresses.value["bob"] = ("127.0.0.1", slow.port)
        rig.client.download(user: "bob", path: "S\\C\\D\\slow.flac", size: UInt64(file.count))
        rig.client.download(user: "bob", path: "S\\C\\D\\later.flac", size: UInt64(file.count))
        expect(wait { rig.client.snapshotNow().downloads.contains { $0.name == "slow.flac" && $0.done >= 100_000 } }, "a second download is moving")
        let partsBefore = ((try? FileManager.default.contentsOfDirectory(atPath: rig.incomplete.path)) ?? []).filter { $0.hasSuffix(".part") }.count
        expect(partsBefore >= 1, "it has a partial file: \(partsBefore)")
        rig.client.cancelAllDownloads()
        expect(wait { rig.client.snapshotNow().downloads.count == 1 }, "only the finished download is left: \(rig.client.snapshotNow().downloads.map(\.name))")
        expect(rig.client.snapshotNow().downloads.first?.state == .finished, "and it is still finished")
        expect(wait { ((try? FileManager.default.contentsOfDirectory(atPath: rig.incomplete.path)) ?? []).filter { $0.hasSuffix(".part") }.isEmpty }, "the partial files are gone from the incomplete folder")
        expect((try? Data(contentsOf: rig.downloads.appendingPathComponent("A/B/done.flac"))) == file, "the finished file is untouched")
        rig.client.cancelAllDownloads()                         // nothing left to cancel: harmless
        Thread.sleep(forTimeInterval: 0.2)
        expect(rig.client.snapshotNow().downloads.count == 1, "cancelling again changes nothing")
    }

    func uploadsMirrorTheShareList() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        let tmp = rig.dir.appendingPathComponent("Music/Jazz/Album"); try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let file = bytes(400_000); let local = tmp.appendingPathComponent("01.flac"); try? file.write(to: local)
        rig.client.setShares(SlskShares.build(files: [(local.path, UInt64(file.count))], folders: [rig.dir.appendingPathComponent("Music/Jazz").path]))
        let loop = SlskLoop(); loop.start(); defer { loop.stop() }
        let received = SBox(Data()), listenerPort = SBox<UInt16>(0), denied = SBox<String?>(nil), listFrames = SBox(0)
        let lp = loop.listen(port: 0, loopbackOnly: true) { f in
            f.onData = { d in
                // the client's file link: init, then its token, then we answer with the offset and read the bytes
                received.mutate { $0.append(d) }
                if received.value.count == 4 + Int(received.value.u32(at: 0)) + 4 { var o = SlskWriter(); o.u64(0); f.send(o.data) }
            }
        }!
        listenerPort.value = lp
        rig.server.addresses.value["bob"] = ("127.0.0.1", lp)
        // bob connects to the client as a peer and asks for the file
        let p = loop.connect(host: "127.0.0.1", port: rig.client.listeningPort, label: "bob")!
        var parser = SlskFrameParser()
        p.onData = { d in for f in parser.feed(d) {
            if f.code == SlskCode.uploadDenied { var r = SlskReader(f.payload); _ = r.string(); denied.value = r.string() }
            if f.code == SlskCode.transferRequest, let t = SlskTransferRequest.parse(f) { p.send(SlskMessages.transferResponse(token: t.token, allowed: true)) }
            if f.code == SlskCode.sharedFileListResponse { listFrames.mutate { $0 += 1 } }
        } }
        p.onConnect = { p.send(SlskMessages.peerInit(user: "bob", type: "P", token: 0)); p.send(SlskMessages.queueUpload("Jazz\\Album\\01.flac")) }
        expect(wait { denied.value == "File not shared." }, "with sharing off (the default) every request is refused")
        rig.client.setSharing(true)
        p.send(SlskMessages.queueUpload("../../etc/passwd")); expect(wait { denied.value == "File not shared." })
        denied.value = nil
        p.send(SlskMessages.queueUpload("Jazz\\Album\\01.flac"))
        expect(wait(10) { received.value.count >= 4 + 4 && rig.client.snapshotNow().uploads.first?.state == .finished || received.value.count > file.count }, "the shared file is sent to the peer")
        expect(wait { rig.client.snapshotNow().uploads.first?.state == .finished }, "the upload finishes")
        let body = received.value
        expect(body.count > file.count && body.suffix(file.count) == file, "the bytes sent are the file's")
        p.send(SlskFrame(code: SlskCode.sharedFileListRequest, payload: Data()))
        expect(wait { listFrames.value == 1 }, "the share list is answered")
        rig.client.store.ban("bob", true)
        p.send(SlskMessages.queueUpload("Jazz\\Album\\01.flac"))
        expect(wait { denied.value == "Banned" }, "a blocked user is refused")
    }

    func protocolLogIsReadable() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        let lines = rig.client.log.all().map(\.text).joined(separator: "\n")
        expect(lines.contains("Login as me") && lines.contains("SetListenPort") && !lines.contains("secret"), "the log reads like sentences and hides the password")
    }

    func storeKeepsQueueAndLists() {
        let s = SlskStore(url: nil)
        s.save(SlskStore.Saved(id: 1, kind: "download", user: "a", path: "p", size: 5, done: 2, state: "waiting", reason: "", dest: "/d"))
        expect(s.load().count == 1 && s.load()[0].done == 2, "the queue persists")
        s.ban("x", true); s.setNote("x", "slow"); s.friend("y", true); s.wish("coltrane", true)
        expect(s.isBanned("x") && s.note("x") == "slow" && s.friends() == ["y"] && s.wishes() == ["coltrane"], "bans, notes, friends and wishes")
        s.ban("x", false); expect(!s.isBanned("x"))
    }

    func playbackProtectionPausesTransfers() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        let file = bytes(2_000_000)
        let up = FakeUploader(name: "alice", data: file, clientPort: { rig.client.listeningPort }); defer { up.stop() }
        rig.server.addresses.value["alice"] = ("127.0.0.1", up.port)
        rig.client.pauseTransfers(for: 1.5)
        rig.client.download(user: "alice", path: "S\\A\\B\\1.flac", size: UInt64(file.count))
        Thread.sleep(forTimeInterval: 0.6)
        expect(rig.client.snapshotNow().downloads.first?.state == .waiting && rig.client.snapshotNow().protectionPause, "no transfer starts while playback protection holds")
        expect(wait(12) { rig.client.snapshotNow().downloads.first?.state == .finished }, "transfers resume when it ends")
    }
}

extension SoulseekTests {
    func rowsGroupFilterAndStayFast() {
        func resp(_ u: String, folders: Int, per: Int, lossless: Bool, free: Bool) -> SlskSearchResponse {
            SlskSearchResponse(user: u, token: 1, files: (0..<folders).flatMap { f in (0..<per).map { i in
                SlskFileResult(path: "S\\Artist\\Album \(f)\\\(i).\(lossless ? "flac" : "mp3")", size: 30_000_000, ext: lossless ? "flac" : "mp3", bitrate: lossless ? nil : 192, duration: 200, sampleRate: lossless ? 96000 : nil, bitDepth: lossless ? 24 : nil, vbr: false) } },
                               freeSlot: free, speed: 100, queueLength: 2)
        }
        let rs = [resp("a", folders: 2, per: 3, lossless: true, free: true), resp("b", folders: 1, per: 5, lossless: false, free: false)]
        let all = SlskRows.build(rs, filters: SlskFilters())
        expect(all.count == 3 && all.first?.user == "a", "grouped by user and folder, free slots first: \(all.map(\.id))")
        expect(all.first?.format == "FLAC 24-bit 96 kHz", "chips read FLAC 24-bit 96 kHz: \(all.first?.format ?? "")")
        expect(SlskRows.build(rs, filters: SlskFilters(losslessOnly: true)).allSatisfy { $0.user == "a" }, "lossless only drops lossy folders")
        expect(SlskRows.build(rs, filters: SlskFilters(freeSlotsOnly: true)).allSatisfy { $0.freeSlot }, "free slots only")
        expect(SlskRows.build(rs, filters: SlskFilters(minBitrate: 256)).allSatisfy { $0.user == "a" }, "a minimum bitrate drops 192 kbps files")
        // 20 000 files, a few thousand folders: collapsed, capped, and quick
        let big = (0..<400).map { resp("u\($0)", folders: 10, per: 5, lossless: $0 % 2 == 0, free: $0 % 3 == 0) }
        let t0 = CFAbsoluteTimeGetCurrent()
        let rows = SlskRows.build(big, filters: SlskFilters())
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        expect(rows.count <= 5000 && rows.count == 4000, "20 000 files collapse to \(rows.count) folder rows")
        expect(ms < 400, "building the rows for 20 000 files takes \(Int(ms)) ms, off the main thread")
        let t1 = CFAbsoluteTimeGetCurrent()
        let many = SlskRows.songs(big, filters: SlskFilters())
        let songMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000
        expect(many.count == 5000 && Set(many.map(\.id)).count == 5000, "the song list is capped, every line its own: \(many.count)")
        expect(songMs < 400, "building the song list for 20 000 files takes \(Int(songMs)) ms")

        // names: the extension and a track number go, numbers that belong to the title stay
        let names = [("01 Neon Coast.flac", "Neon Coast"), ("01. Song.mp3", "Song"), ("01 - Song.flac", "Song"), ("1-03 Song.flac", "Song"), ("7 - Song.ogg", "Song"),
                     ("99 Problems.mp3", "99 Problems"), ("7 rings.m4a", "7 rings"), ("24K Magic.flac", "24K Magic"), ("1979.mp3", "1979"), ("01.flac", "01"), ("Mr. Brightside.mp3", "Mr. Brightside")]
        for (file, name) in names { expect(SlskAudio.songName(file) == name, "\(file) reads \(SlskAudio.songName(file))") }

        // every order, both ways
        func one(_ u: String, _ path: String, mb: Int, bits: Int?, rate: Int?, kbps: Int?, secs: Int, free: Bool, speed: UInt32, queue: UInt32) -> SlskSearchResponse {
            let ext = String(path.split(separator: ".").last ?? "")
            let f = SlskFileResult(path: path, size: UInt64(mb) * 1_048_576, ext: ext, bitrate: kbps, duration: secs, sampleRate: rate, bitDepth: bits, vbr: false)
            return SlskSearchResponse(user: u, token: 1, files: [f], freeSlot: free, speed: speed, queueLength: queue)
        }
        let three = [one("x", "S\\A\\B\\01 Charlie.mp3", mb: 5, bits: nil, rate: nil, kbps: 128, secs: 300, free: false, speed: 500, queue: 1),
                     one("y", "S\\A\\C\\02 alpha.flac", mb: 60, bits: 16, rate: 44100, kbps: nil, secs: 100, free: true, speed: 100, queue: 0),
                     one("z", "S\\A\\D\\03 Bravo.flac", mb: 250, bits: 24, rate: 96000, kbps: nil, secs: 200, free: false, speed: 900, queue: 7)]
        // the usual folder order (free slot, number of files, speed) agrees with the songs' here
        let orders: [(SlskSort, [String])] = [(.best, ["y", "z", "x"]), (.name, ["y", "z", "x"]), (.size, ["z", "y", "x"]), (.quality, ["z", "y", "x"]),
                                              (.length, ["x", "z", "y"]), (.speed, ["z", "x", "y"]), (.queue, ["y", "x", "z"])]
        for (sort, usual) in orders {
            for reversed in [false, true] {
                let want: [String] = reversed ? usual.reversed() : usual
                let songs = SlskRows.songs(three, filters: SlskFilters(), sort: sort, reversed: reversed).map(\.user)
                expect(songs == want, "songs by \(sort.rawValue), reversed \(reversed): \(songs)")
                let folders = SlskRows.build(three, filters: SlskFilters(), sort: sort, reversed: reversed).map(\.user)
                expect(folders == want, "folders by \(sort.rawValue), reversed \(reversed): \(folders)")
            }
        }
        expect(SlskRows.songs(three, filters: SlskFilters(), query: "charlie").map(\.name) == ["alpha", "Charlie", "Bravo"], "after free slots, names with the words searched for come first")
        var crawl = three[1], quick = three[0]
        crawl.speed = 20_000; quick.speed = 2_000_000; quick.freeSlot = true
        expect(SlskRows.songs([crawl, quick], filters: SlskFilters()).map(\.user) == ["x", "y"], "someone fast comes before a better file at a crawl")

        // format and size filters, in both views
        func users(_ f: SlskFilters) -> [String] {
            let songs = SlskRows.songs(three, filters: f).map(\.user).sorted()
            expect(SlskRows.build(three, filters: f).map(\.user).sorted() == songs, "both views filter alike: \(f)")
            return songs
        }
        expect(users(SlskFilters(format: .flac)) == ["y", "z"] && users(SlskFilters(format: .mp3)) == ["x"] && users(SlskFilters(format: .dsd)) == [], "format filter")
        expect(users(SlskFilters(size: .small)) == ["x"] && users(SlskFilters(size: .medium)) == [] && users(SlskFilters(size: .large)) == ["y"] && users(SlskFilters(size: .huge)) == ["z"], "size filter")

        // one user's songs from different folders are separate lines; repeats are dropped, other users are not; pictures are not songs
        let a = one("u", "S\\A\\B\\1.flac", mb: 30, bits: 16, rate: 44100, kbps: nil, secs: 200, free: true, speed: 1, queue: 0)
        let b = one("u", "S\\A\\C\\1.flac", mb: 30, bits: 16, rate: 44100, kbps: nil, secs: 200, free: true, speed: 1, queue: 0)
        var other = a; other.user = "v"
        let cover = one("u", "S\\A\\B\\cover.jpg", mb: 1, bits: nil, rate: nil, kbps: nil, secs: 0, free: true, speed: 1, queue: 0)
        let mixed = SlskRows.songs([a, b, a, other, cover], filters: SlskFilters())
        expect(mixed.map(\.id) == ["u|S\\A\\B\\1.flac", "u|S\\A\\C\\1.flac", "v|S\\A\\B\\1.flac"], "songs: \(mixed.map(\.id))")
    }

    func soulseekIsOffUntilTurnedOn() {
        expect(RailDestination.rail.last == .soulseek && RailDestination.rail.filter { $0 == .soulseek }.count == 1, "Soulseek is always on the rail, last")
        expect(RailDestination.of(.soulseek) == .soulseek, "its page belongs to it")
        let fresh = SlskConfig(downloadsDir: URL(fileURLWithPath: "/tmp/d"), incompleteDir: URL(fileURLWithPath: "/tmp/i"))
        expect(!fresh.sharing && fresh.uploadSlots == 3, "sharing is off by default")
        expect(SlskPaths.destination(remote: "a\\b\\c.flac", in: fresh.downloadsDir).path.hasPrefix("/tmp/d/") && fresh.incompleteDir.path != fresh.downloadsDir.path, "the unfinished folder is not inside the downloads folder")
    }
}

extension SoulseekTests {
    /// Opening result groups on a large result set must not stall the main thread: the page draws a bounded number of rows and files.
    @MainActor func expandingResultsStaysResponsive() {
        guard !NSScreen.screens.isEmpty else { return }
        let m = PlayerModel(); navKeepAlive.append(m)
        let s = SoulseekModel.shared
        s.loadSynthetic(users: 400, folders: 3, files: 40)
        let stage = StageModel(); navKeepAlive.append(stage)
        m.tab = .soulseek
        let host = NSHostingView(rootView: AnyView(ContentView(stage: stage).environmentObject(m).frame(width: 1440, height: 900).preferredColorScheme(.dark)))
        host.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host; win.setFrameOrigin(NSPoint(x: -9000, y: -9000)); win.orderFront(nil)
        defer { win.orderOut(nil); win.contentView = nil; s.expanded = [] }
        func settle(_ secs: Double) { let end = Date().addingTimeInterval(secs); while Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded() } }
        let t0 = CFAbsoluteTimeGetCurrent(); settle(0.5); let first = CFAbsoluteTimeGetCurrent() - t0
        var worst = 0.0, last = CFAbsoluteTimeGetCurrent()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.004, repeats: true) { _ in let now = CFAbsoluteTimeGetCurrent(); worst = max(worst, now - last - 0.004); last = now }
        defer { timer.invalidate() }
        let ids = s.rows.prefix(6).map(\.id)
        let t1 = CFAbsoluteTimeGetCurrent()
        for id in ids { s.expanded.insert(id); host.layoutSubtreeIfNeeded(); host.displayIfNeeded() }
        settle(0.6)
        let expand = CFAbsoluteTimeGetCurrent() - t1
        FileHandle.standardError.write(Data(String(format: "soulseek page: first draw %.0f ms, opening %d groups %.0f ms, worst main-thread stall %.0f ms (%d rows)\n", first * 1000, ids.count, expand * 1000, worst * 1000, s.rows.count).utf8))
        expect(worst < 0.25, "opening groups on a large result set never stalls the main thread for long: \(Int(worst * 1000)) ms")
        expect(expand < 2.5, "opening six groups takes well under a few seconds: \(Int(expand * 1000)) ms")
    }
}

extension SoulseekTests {
    func longNamesAndLargeInputs() {
        let long = String(repeating: "é", count: 300) + ".flac"
        let d = SlskPaths.destination(remote: "S\\Artist\\Album\\" + long, in: URL(fileURLWithPath: "/dl"))
        expect(d.lastPathComponent.utf8.count <= 255 && d.pathExtension == "flac", "a name too long for the disk is shortened and keeps its extension")
        expect(SlskPaths.partName(user: "u", remote: "S\\" + long).utf8.count <= 255)
        expect(SlskPaths.destination(remote: "S\\A\\B\\1.flac", in: URL(fileURLWithPath: "/dl")).path == "/dl/A/B/1.flac", "other names are untouched")
        var p = SlskFrameParser(); var many = Data()
        for i in 0..<20_000 { many.append(SlskMessages.setStatus(UInt32(i)).encoded()) }
        let got = p.feed(many + Data([1, 2, 3]))
        expect(got.count == 20_000 && got[19_999] == SlskMessages.setStatus(19_999) && p.pending == 3, "many frames in one piece: \(got.count)")
        let flat = Data(count: 3_000_000)
        expect(SlskZlib.inflate(SlskZlib.deflate(flat)) == flat, "a result that shrinks a thousandfold is read whole")
        expect(SlskZlib.inflate(SlskZlib.deflate(flat), limit: 100_000) == nil, "and refused over the limit")
    }

    func connectingTwiceOpensOneLink() {
        let rig = Rig(); defer { rig.close() }
        for _ in 0..<5 { rig.client.connect() }
        expect(wait { rig.client.snapshotNow().state.isOnline })
        Thread.sleep(forTimeInterval: 0.4)
        expect(rig.server.logins.value == 1, "one login however often Connect is pressed: \(rig.server.logins.value)")
        rig.client.disconnect(); rig.client.connect()
        expect(wait { rig.server.logins.value == 2 && rig.client.snapshotNow().state.isOnline }, "signing out and in at once works")
        Thread.sleep(forTimeInterval: 0.4)
        expect(rig.client.snapshotNow().state.isOnline && rig.server.logins.value == 2, "the old link closing late does not take the new one down")
    }

    /// The other side offers a file but never opens the link for it, then offers one that was cancelled here.
    func offersThatLeadNowhere() {
        let rig = Rig(maxAttempts: 1); defer { rig.close() }
        expect(rig.online())
        let up = FakeUploader(name: "alice", data: bytes(1000), clientPort: { rig.client.listeningPort }); defer { up.stop() }
        up.queueOnly.value = true
        rig.server.addresses.value["alice"] = ("127.0.0.1", up.port)
        rig.client.config.peerTimeout = 0.5
        let path = "S\\A\\B\\1.flac"
        rig.client.download(user: "alice", path: path, size: 1000)
        expect(wait { rig.client.snapshotNow().downloads.first?.state == .queued(place: 14) }, "queued: \(rig.client.snapshotNow().downloads.map(\.state))")
        let loop = SlskLoop(); loop.start(); defer { loop.stop() }
        let answers = SBox<[Bool]>([])
        let l = loop.connect(host: "127.0.0.1", port: rig.client.listeningPort, label: "alice") { l in
            var parser = SlskFrameParser()
            l.onData = { d in for f in parser.feed(d) { if let r = SlskTransferResponse.parse(f) { answers.mutate { $0.append(r.allowed) } } } }
        }!
        l.send(SlskMessages.peerInit(user: "alice", type: "P", token: 0) + SlskMessages.transferRequest(direction: 1, token: 5, path: path, size: 1000).encoded())
        expect(wait { answers.value == [true] }, "the offer is accepted")
        expect(wait { if case .needsAttention = rig.client.snapshotNow().downloads.first?.state { return true } else { return false } }, "without a file link the download gives its slot back")
        let id = rig.client.snapshotNow().downloads.first?.id ?? 0
        rig.client.cancel(id: id)
        l.send(SlskMessages.transferRequest(direction: 1, token: 6, path: path, size: 1000))
        expect(wait { answers.value == [true, false] }, "a cancelled download does not start again by itself: \(answers.value)")
        expect(rig.client.snapshotNow().downloads.first?.state == .needsAttention("Cancelled"))
    }
}

extension SoulseekTests {
    /// With the link table full, idle links make room for new ones in both directions; protected and keepOpen links stay.
    func fullLinkTableMakesRoom() {
        let other = SlskLoop(); other.start(); defer { other.stop() }
        let otherPort = other.listen(port: 0, loopbackOnly: true) { _ in } ?? 0
        let loop = SlskLoop(maxLinks: 4); loop.start(); defer { loop.stop() }
        let incoming = SBox<SlskLink?>(nil)
        let myPort = loop.listen(port: 0, loopbackOnly: true) { incoming.value = $0 } ?? 0
        func open(_ label: String, _ setup: (SlskLink) -> Void = { _ in }) -> SlskLink? {
            let up = SBox(false)
            let l = loop.connect(host: "127.0.0.1", port: otherPort, label: label) { l in setup(l); l.onConnect = { up.value = true } }
            if l != nil { expect(wait(2) { up.value }, "\(label) connects") }
            return l
        }
        let kept = open("kept") { $0.keepOpen = true }
        let shielded = open("protected") { $0.isProtected = true }
        let idle1 = open("idle 1"), idle2 = open("idle 2")
        expect(loop.liveLinks == 4, "the table is full: \(loop.liveLinks)")
        let new = open("new")
        expect(new?.isOpen == true, "a new outgoing connection gets in")
        expect(wait(2) { idle1?.isOpen == false }, "the longest idle link made room")
        let caller = other.connect(host: "127.0.0.1", port: myPort, label: "caller")
        expect(wait(2) { incoming.value != nil && idle2?.isOpen == false }, "a new incoming connection gets in too")
        expect(caller?.isOpen == true && incoming.value?.isOpen == true && new?.isOpen == true, "the newcomers stay")
        expect(kept?.isOpen == true && shielded?.isOpen == true, "keepOpen and protected links survive")
        expect(loop.liveLinks == 4, "still at the limit: \(loop.liveLinks)")
    }

    func unreachableUsersDoNotHoldUpOthers() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        rig.client.config.peerTimeout = 10; rig.client.config.maxAttempts = 1
        let file = bytes(1000)
        let up = FakeUploader(name: "alice", data: file, clientPort: { rig.client.listeningPort }); defer { up.stop() }
        rig.server.addresses.value["alice"] = ("127.0.0.1", up.port)
        for i in 0..<3 { rig.client.download(user: "ghost\(i)", path: "S\\A\\B\\\(i).flac", size: 10) }
        rig.client.download(user: "alice", path: "S\\A\\B\\mine.flac", size: UInt64(file.count))
        expect(wait(2.5) { rig.client.snapshotNow().downloads.last?.state == .finished }, "a reachable user's song does not wait for three unreachable ones: \(rig.client.snapshotNow().downloads.map(\.state))")
    }

    func bothRoutesDeadFailsAtOnce() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        rig.client.config.peerTimeout = 10; rig.client.config.maxAttempts = 1
        rig.server.addresses.value["gone"] = ("127.0.0.1", 1)     // nothing listens there
        rig.client.download(user: "gone", path: "S\\A\\B\\1.flac", size: 10)
        Thread.sleep(forTimeInterval: 0.4)
        expect(rig.client.snapshotNow().downloads.first?.state == .connecting, "a refused direct link alone does not fail the attempt")
        rig.server.cantConnect.value = true
        rig.client.download(user: "gone2", path: "S\\A\\B\\2.flac", size: 10)     // unknown user: address 0.0.0.0, and the server says no
        rig.server.addresses.value["gone3"] = ("127.0.0.1", 1)
        rig.client.download(user: "gone3", path: "S\\A\\B\\3.flac", size: 10)
        expect(wait(2) { rig.client.snapshotNow().downloads.dropFirst().allSatisfy { if case .needsAttention(let r) = $0.state { return r.contains("gone") } else { return false } } }, "both routes dead fails well before the timeout: \(rig.client.snapshotNow().downloads.map(\.state))")
    }

    func routerIsLeftAloneOnLoopback() {
        let fresh = SlskConfig(downloadsDir: FileManager.default.temporaryDirectory, incompleteDir: FileManager.default.temporaryDirectory)
        expect(!fresh.mapPort, "port forwarding is off unless the app turns it on")
        let rig = Rig(); defer { rig.close() }
        rig.client.config.mapPort = true
        expect(rig.online())
        Thread.sleep(forTimeInterval: 0.2)
        expect(rig.client.snapshotNow().diag.mappedPort == 0 && !rig.client.log.all().contains { $0.text.contains("router") }, "a loopback session never asks for a mapping")
    }
}

extension SoulseekTests {
    func slowSendersDoNotHoldUpOthers() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        let file = bytes(300_000)
        var slow: [FakeUploader] = []
        defer { for u in slow { u.gate.signal(); u.stop() } }
        for i in 0..<3 {
            let u = FakeUploader(name: "slow\(i)", data: file, mode: .hold(1000), clientPort: { rig.client.listeningPort }); slow.append(u)
            rig.server.addresses.value[u.name] = ("127.0.0.1", u.port)
            rig.client.download(user: u.name, path: "S\\A\\B\\\(i).flac", size: UInt64(file.count))
            expect(wait { rig.client.snapshotNow().downloads.last?.state == .transferring }, "slow sender \(i) is sending")
        }
        let up = FakeUploader(name: "alice", data: file, clientPort: { rig.client.listeningPort }); defer { up.stop() }
        rig.server.addresses.value["alice"] = ("127.0.0.1", up.port)
        rig.client.download(user: "alice", path: "S\\A\\B\\mine.flac", size: UInt64(file.count))
        expect(wait(5) { rig.client.snapshotNow().downloads.last?.state == .finished }, "the fourth finishes while three crawl: \(rig.client.snapshotNow().downloads.map(\.state))")
    }

    func slowDownloadMovesToSomeoneFaster() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        rig.client.config.slowAfter = 0.5
        let file = bytes(600_000), size = UInt64(file.count)
        let slow = FakeUploader(name: "alice", data: file, mode: .hold(50_000), clientPort: { rig.client.listeningPort }); defer { slow.gate.signal(); slow.stop() }
        let fast = FakeUploader(name: "bob", data: file, clientPort: { rig.client.listeningPort }); defer { fast.stop() }
        rig.server.addresses.value["alice"] = ("127.0.0.1", slow.port); rig.server.addresses.value["bob"] = ("127.0.0.1", fast.port)
        rig.client.search("same file")
        expect(wait { rig.client.log.all().contains { $0.text.hasPrefix("FileSearch") } })
        let token = UInt32(rig.client.log.all().last { $0.text.hasPrefix("FileSearch") }!.text.split(separator: " ").last!)!
        let loop = SlskLoop(); loop.start(); defer { loop.stop() }
        // carol's file has the name but not the size, so she is never asked
        for (user, path, n) in [("bob", "Other\\X\\Y\\1.flac", size), ("carol", "S\\A\\B\\1.flac", size + 1)] {
            let r = SlskSearchResponse(user: user, token: token, files: [SlskFileResult(path: path, size: n, ext: "flac", bitrate: nil, duration: nil, sampleRate: 44100, bitDepth: 16, vbr: false)], freeSlot: true, speed: 5_000_000, queueLength: 0)
            _ = loop.connect(host: "127.0.0.1", port: rig.client.listeningPort, label: user) { l in
                l.onConnect = { [unowned l] in l.send(SlskMessages.peerInit(user: "\(user) search", type: "P", token: 0)); l.send(SlskSearchResponse.encode(r)) }
            }
        }
        expect(wait { rig.client.snapshotNow().resultCount == 2 }, "both results arrive")
        rig.client.download(user: "alice", path: "S\\A\\B\\1.flac", size: size)
        expect(wait(10) { rig.client.snapshotNow().downloads.first?.state == .finished }, "it finishes although alice stopped sending: \(rig.client.snapshotNow().downloads.map(\.state))")
        let d = rig.client.snapshotNow().downloads
        expect(d.count == 1 && d.first?.user == "bob" && fast.offsets.value == [0], "bob sent it, from the beginning: \(d.map(\.user)) \(fast.offsets.value)")
        expect((try? Data(contentsOf: rig.downloads.appendingPathComponent("A/B/1.flac"))) == file, "the file is whole and in the place it was asked for")
        expect(wait { ((try? FileManager.default.contentsOfDirectory(atPath: rig.incomplete.path)) ?? []).filter { $0.hasSuffix(".part") }.isEmpty }, "alice's half is gone")
    }

    /// Someone whose answer to a search reaches the client over a link of its own.
    private func answer(_ rig: Rig, _ loop: SlskLoop, token: UInt32, _ user: String, _ path: String, size: UInt64, free: Bool = true) {
        let r = SlskSearchResponse(user: user, token: token, files: [SlskFileResult(path: path, size: size, ext: "flac", bitrate: nil, duration: nil, sampleRate: 44100, bitDepth: 16, vbr: false)], freeSlot: free, speed: 5_000_000, queueLength: free ? 0 : 9)
        _ = loop.connect(host: "127.0.0.1", port: rig.client.listeningPort, label: user) { l in
            l.onConnect = { [unowned l] in l.send(SlskMessages.peerInit(user: "\(user) search", type: "P", token: 0)); l.send(SlskSearchResponse.encode(r)) }
        }
    }

    /// A song stuck in a queue is searched for again by itself, and whoever has the same file and starts first sends it.
    func queuedDownloadFindsSomeoneElse() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        rig.client.config.slowAfter = 0.5
        let file = bytes(600_000), size = UInt64(file.count)
        let busy = FakeUploader(name: "alice", data: file, clientPort: { rig.client.listeningPort }); defer { busy.stop() }
        busy.queueOnly.value = true
        let no = FakeUploader(name: "dave", data: file, clientPort: { rig.client.listeningPort }); defer { no.stop() }
        no.denies.value = "File not shared."
        let free = FakeUploader(name: "bob", data: file, clientPort: { rig.client.listeningPort }); defer { free.stop() }
        for u in [busy, no, free] { rig.server.addresses.value[u.name] = ("127.0.0.1", u.port) }
        let asked = SBox<[String]>([])
        let loop = SlskLoop(); loop.start(); defer { loop.stop() }
        rig.server.onSearch.value = { token, words in
            asked.mutate { $0.append(words) }
            self.answer(rig, loop, token: token, "bob", "Music\\Glass Hours.flac", size: size)
            self.answer(rig, loop, token: token, "dave", "Music\\Night Drive - 03. Glass Hours.flac", size: size)
            self.answer(rig, loop, token: token, "erin", "Music\\Something Else.flac", size: size)
        }
        rig.client.download(user: "alice", path: "Share\\Synth\\Night Drive\\03 Glass Hours.flac", size: size)
        expect(wait(10) { rig.client.snapshotNow().downloads.first?.state == .finished }, "it does not wait for alice: \(rig.client.snapshotNow().downloads.map(\.state))")
        let d = rig.client.snapshotNow().downloads.first
        expect(d?.user == "bob" && d?.asking == 0, "bob sent it: \(d?.user ?? "nobody"), \(d?.asking ?? -1) still asked")
        expect(asked.value == ["Glass Hours Synth Night Drive"] || asked.value == ["Glass Hours Night Drive"], "one search, without the track number: \(asked.value)")
        expect(!rig.client.log.all().contains { $0.text.contains("Asking erin") }, "another song of the same size is not asked for")
        expect(rig.client.snapshotNow().resultCount == 0, "these answers are not search results")
        expect((try? Data(contentsOf: rig.downloads.appendingPathComponent("Synth/Night Drive/03 Glass Hours.flac"))) == file, "whole, under the name it was asked for")
    }

    /// A refusal is not the end when someone else has the file, and Refresh starts a failed download again.
    func refusedDownloadMovesOnAndRefreshRetries() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        let file = bytes(200_000), size = UInt64(file.count), path = "S\\A\\B\\01 Song.flac"
        let no = FakeUploader(name: "alice", data: file, clientPort: { rig.client.listeningPort }); defer { no.stop() }
        no.denies.value = "File not shared."
        let yes = FakeUploader(name: "bob", data: file, clientPort: { rig.client.listeningPort }); defer { yes.stop() }
        for u in [no, yes] { rig.server.addresses.value[u.name] = ("127.0.0.1", u.port) }
        rig.client.download(user: "alice", path: path, size: size)
        expect(wait { rig.client.snapshotNow().downloads.first?.state == .needsAttention("File not shared.") }, "nobody else is known yet")
        let loop = SlskLoop(); loop.start(); defer { loop.stop() }
        let who = SBox("alice")
        rig.server.onSearch.value = { token, _ in self.answer(rig, loop, token: token, who.value, path, size: size, free: who.value == "bob") }
        rig.client.search("song")
        expect(wait { rig.client.snapshotNow().resultCount == 1 })
        let before = rig.client.snapshotNow()
        who.value = "bob"
        rig.client.search("song", keep: true)
        expect(rig.client.snapshotNow().resultCount == 1, "the list stays while the new answers come in")
        expect(wait { rig.client.snapshotNow().resultCount == 2 }, "bob joins the list")
        who.value = "alice"
        rig.client.search("song", keep: true)
        expect(wait { rig.client.snapshotNow().resultsVersion >= before.resultsVersion + 4 }, "alice answers again")
        expect(rig.client.snapshotNow().resultCount == 2, "and is not listed twice")
        rig.client.refreshDownloads()
        expect(wait(10) { rig.client.snapshotNow().downloads.first?.state == .finished }, "refused again, it goes to bob: \(rig.client.snapshotNow().downloads.map(\.state))")
        expect(rig.client.snapshotNow().downloads.first?.user == "bob")
    }

    /// A model driving a client that talks to the fake server, and the tokens of the searches it sent.
    @MainActor private func searchRig() -> (rig: Rig, model: SoulseekModel, tokens: SBox<[UInt32]>) {
        let rig = Rig(), model = SoulseekModel(), tokens = SBox<[UInt32]>([])
        rig.client.config.searchQuiet = 1
        rig.server.onSearch.value = { t, _ in tokens.mutate { $0.append(t) } }
        model.view = .songs; model.sort = .name; model.sortReversed = false
        model.use(rig.client)
        rig.client.connect()
        expect(pump { model.isConnected }, "the model sees the sign-in")
        return (rig, model, tokens)
    }

    private func send(_ rig: Rig, _ loop: SlskLoop, _ token: UInt32, _ user: String, _ files: [SlskFileResult]) {
        let r = SlskSearchResponse(user: user, token: token, files: files, freeSlot: true, speed: 5, queueLength: 0)
        _ = loop.connect(host: "127.0.0.1", port: rig.client.listeningPort, label: user) { l in
            l.onConnect = { [unowned l] in l.send(SlskMessages.peerInit(user: user, type: "P", token: 0)); l.send(SlskSearchResponse.encode(r)) }
        }
    }

    @MainActor func searchStopsAtAHundredAndLoadsMore() {
        let (rig, s, tokens) = searchRig(); defer { rig.close() }
        let loop = SlskLoop(); loop.start(); defer { loop.stop() }
        s.query = "song"; s.search()
        expect(pump { tokens.value.count == 1 })
        send(rig, loop, tokens.value[0], "alice", songFiles(0..<250))
        expect(pump { s.songs.count == 100 && !s.searching && !rig.client.snapshotNow().searching }, "stops at 100: \(s.songs.count)")
        expect(s.shownCount == 100 && s.canLoadMore && !s.noMore, "the button is there")
        let read = rig.client.snapshotNow().diag.responsesRead
        send(rig, loop, tokens.value[0], "late", songFiles(0..<30))
        _ = pump(0.5) { false }
        expect(rig.client.snapshotNow().diag.responsesRead == read && rig.client.snapshotNow().resultCount == 250 && s.songs.count == 100, "an answer after the stop is not even read")

        s.filters.format = .mp3
        expect(pump { s.songs.isEmpty && s.shownCount == 0 }, "a filter works on what has come in")
        expect(s.canLoadMore && !s.searching && tokens.value.count == 1, "and starts no search by itself")
        s.filters.format = .all
        expect(pump { s.songs.count == 100 })

        let first = s.songs.map(\.id)
        s.loadMore()
        expect(pump { s.songs.count == 200 }, "the next 100 are those already here: \(s.songs.count)")
        expect(Array(s.songs.map(\.id).prefix(100)) == first && tokens.value.count == 1, "below the first ones, with no new search")

        s.loadMore()
        expect(pump { tokens.value.count == 2 && s.songs.count == 250 }, "what is left shows and the network is asked again")
        expect(s.searching, "and it waits for answers")
        send(rig, loop, tokens.value[1], "alice", songFiles(0..<270))
        expect(pump { s.songs.count == 270 && !s.searching }, "only the new files are added: \(s.songs.count)")
        expect(Set(s.songs.map(\.id)).count == 270 && s.canLoadMore && !s.noMore, "nothing twice")

        s.loadMore()
        expect(pump { tokens.value.count == 3 })
        send(rig, loop, tokens.value[2], "alice", songFiles(0..<270))
        expect(pump { s.noMore }, "nothing new is said so")
        expect(s.songs.count == 270)

        s.query = "other"; s.search()
        expect(s.songs.isEmpty && s.shownCount == 0 && !s.noMore && !s.canLoadMore, "a new search starts clean")
        expect(pump { tokens.value.count == 4 && s.searching })
        send(rig, loop, tokens.value[3], "bob", songFiles(0..<3))
        expect(pump { s.songs.count == 3 && !s.searching }, "fewer than 100 ends after a quiet spell")
        expect(s.canLoadMore, "and can be asked again")

        s.query = "third"; s.search()
        expect(pump { tokens.value.count == 5 && s.searching })
        s.stopSearch()
        expect(!s.searching && pump { !rig.client.snapshotNow().searching }, "Stop ends it")
        s.query = "fourth"; s.search()
        expect(pump { s.searching })
        s.disconnect()
        expect(!s.searching && pump { !rig.client.snapshotNow().searching }, "so does disconnecting")
    }

    func folderViewKeepsFoldersWhole() {
        func files(_ folder: String) -> [SlskFileResult] {
            (0..<60).map { SlskFileResult(path: "S\\\(folder)\\\($0).flac", size: 1000, ext: "flac", bitrate: nil, duration: nil, sampleRate: 44100, bitDepth: 16, vbr: false) }
        }
        let r = SlskSearchResponse(user: "a", token: 1, files: files("one") + files("two") + files("three"), freeSlot: true, speed: 5, queueLength: 0)
        let folders = SlskRows.batches([r], filters: SlskFilters(), songsOnly: false, marks: [], limit: 100)
        expect(folders.count == 120 && SlskRows.build(folders.batches[0], filters: SlskFilters()).count == 2, "the folder the 100th file is in comes whole: \(folders.count)")
        expect(SlskRows.batches([r], filters: SlskFilters(), songsOnly: true, marks: [], limit: 100).count == 100, "songs stop at exactly 100")
    }

    func loginRefusalsReadAsSentences() {
        expect(SlskFormat.failure("INVALIDPASS") == "Wrong password, or this name is already taken by someone else.")
        expect(SlskFormat.failure("INVALIDUSERNAME") == "This name is not allowed. Try another one.")
        expect(SlskFormat.failure("Server full") == "Server full", "other words stay the server's")
    }

    /// How fast the client itself can take a file in, so that a slow download is never its doing.
    func downloadsRunAtFullSpeed() {
        let rig = Rig(); defer { rig.close() }
        expect(rig.online())
        let file = bytes(64 << 20)
        let up = FakeUploader(name: "alice", data: file, clientPort: { rig.client.listeningPort }); defer { up.stop() }
        rig.server.addresses.value["alice"] = ("127.0.0.1", up.port)
        let t0 = Date()
        rig.client.download(user: "alice", path: "S\\A\\B\\big.flac", size: UInt64(file.count))
        expect(wait(30) { rig.client.snapshotNow().downloads.first?.state == .finished }, "64 MB arrive: \(rig.client.snapshotNow().downloads.map(\.state))")
        let rate = 64 / Date().timeIntervalSince(t0)
        FileHandle.standardError.write(Data(String(format: "soulseek download: %.0f MB/s\n", rate).utf8))
        expect(rate > 20, "the client takes in \(Int(rate)) MB/s")
    }
}

func soulseekTests() -> [(String, TestFn)] {
    let t = SoulseekTests()
    return [("slsk.longNames", t.longNamesAndLargeInputs), ("slsk.connectTwice", t.connectingTwiceOpensOneLink), ("slsk.deadOffers", t.offersThatLeadNowhere), ("slsk.wire", t.wireFormat), ("slsk.login", t.loginAndReconnect), ("slsk.noRealNetwork", t.realNetworkIsBlocked), ("slsk.search", t.searchResults),
            ("slsk.relay", t.searchResultsViaRelayedConnect), ("slsk.crowd", t.manyPeersAnswerAtOnce), ("slsk.download", t.downloadResumeAbortAndSize), ("slsk.downloadLinks", t.downloadsFinishWhenTheLinkArrivesInOtherWays), ("slsk.unreachable", t.peerUnreachable), ("slsk.slots", t.queuedDownloadsDoNotBlockOthers), ("slsk.again", t.cancelledDownloadsCanBeAskedForAgain), ("slsk.cancelAll", t.cancelAllRemovesUnfinishedAndKeepsFinished),
            ("slsk.upload", t.uploadsMirrorTheShareList), ("slsk.log", t.protocolLogIsReadable), ("slsk.store", t.storeKeepsQueueAndLists), ("slsk.protection", t.playbackProtectionPausesTransfers), ("slsk.rows", t.rowsGroupFilterAndStayFast), ("slsk.off", t.soulseekIsOffUntilTurnedOn),  ("slsk.expand", { MainActor.assumeIsolated { t.expandingResultsStaysResponsive() } }),
            ("slsk.fullTable", t.fullLinkTableMakesRoom), ("slsk.ghosts", t.unreachableUsersDoNotHoldUpOthers), ("slsk.deadRoutes", t.bothRoutesDeadFailsAtOnce), ("slsk.portMap", t.routerIsLeftAloneOnLoopback),
            ("slsk.slowSenders", t.slowSendersDoNotHoldUpOthers), ("slsk.faster", t.slowDownloadMovesToSomeoneFaster), ("slsk.queued", t.queuedDownloadFindsSomeoneElse), ("slsk.refresh", t.refusedDownloadMovesOnAndRefreshRetries), ("slsk.speed", t.downloadsRunAtFullSpeed),
            ("slsk.more", { MainActor.assumeIsolated { t.searchStopsAtAHundredAndLoadsMore() } }), ("slsk.folders", t.folderViewKeepsFoldersWhole), ("slsk.loginTexts", t.loginRefusalsReadAsSentences)]
}
