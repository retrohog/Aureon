import Foundation

private func request(_ s: String) -> HTTPRequest.Parsed { HTTPRequest.parse(Data(s.utf8)) }

private func requestsAreBounded() {
    if case .ok(let r) = request("POST /api/cmd?q=a%20b HTTP/1.1\r\nHost: 10.0.0.2:8791\r\nContent-Length: 2\r\n\r\n{}") {
        expect(r.method == "POST" && r.path == "/api/cmd" && r.query["q"] == "a b" && r.body == Data("{}".utf8) && r.headers["host"] == "10.0.0.2:8791")
    } else { expect(false, "a good request parses") }
    if case .incomplete = request("GET / HTTP/1.1\r\n") {} else { expect(false, "half a request waits") }
    if case .incomplete = request("POST / HTTP/1.1\r\nContent-Length: 5\r\n\r\nab") {} else { expect(false, "a short body waits") }
    for bad in ["POST / HTTP/1.1\r\nContent-Length: 999999999\r\n\r\n", "POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n", "GET http://x/ HTTP/1.1\r\n\r\n",
                "GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n", "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n", String(repeating: "a", count: 20_000)] {
        if case .bad = request(bad) {} else { expect(false, "refused: \(bad.prefix(40))") }
    }
}

private func onlyTheLocalNetwork() {
    for a in ["10.1.2.3", "192.168.1.9", "172.16.0.1", "172.31.255.1", "127.0.0.1", "169.254.3.3", "::1", "fe80::1%en0", "fd00::2", "::ffff:192.168.0.4"] { expect(LANGuard.isPrivate(a), "private: \(a)") }
    for a in ["8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.0.1", "2001:4860::1", "10.0.0", "10.0.0.1.evil.com", ""] { expect(!LANGuard.isPrivate(a), "public: \(a)") }
    expect(LANGuard.hostAllowed("192.168.1.5:8791", port: 8791) && LANGuard.hostAllowed("studio.local:8791", port: 8791) && LANGuard.hostAllowed("[fe80::1]:8791", port: 8791))
    expect(!LANGuard.hostAllowed("evil.example:8791", port: 8791) && !LANGuard.hostAllowed("192.168.1.5:80", port: 8791) && !LANGuard.hostAllowed(nil, port: 8791), "rebinding names are refused")
    expect(LANGuard.originAllowed(nil, host: "10.0.0.2:1") && LANGuard.originAllowed("http://10.0.0.2:1", host: "10.0.0.2:1") && !LANGuard.originAllowed("http://evil.example", host: "10.0.0.2:1"))
}

private func pairingIsLimited() {
    var gate = PairingGate()
    let t0 = Date(timeIntervalSince1970: 1_000)
    gate.open(code: "12345678", now: t0)
    for _ in 0..<5 { expect(gate.attempt("00000000", from: "a", now: t0) == .wrong) }
    expect(gate.attempt("12345678", from: "a", now: t0) == .limited, "five wrong guesses and even the right one waits")
    expect(gate.attempt("12345678", from: "b", now: t0) == .ok)
    expect(gate.attempt("12345678", from: "b", now: t0) == .wrong, "a code works once")
    gate.open(code: "12345678", now: t0)
    expect(gate.attempt("12345678", from: "c", now: t0.addingTimeInterval(PairingGate.lifetime + 1)) == .wrong, "it expires")
    gate.open(code: "12345678", now: t0)
    for i in 0..<20 { _ = gate.attempt("0", from: "guess\(i)", now: t0) }
    expect(gate.code == nil, "many wrong guesses withdraw the code")
    expect(PairingGate.newCode().count == 8)
}

private func tokensAreStoredHashed() {
    let url = tempDir("phones-\(UUID().uuidString.prefix(6))").appendingPathComponent("phones.json")
    let reg = PhoneRegistry(url: url)
    let token = reg.add(name: "iPhone\nx")
    expect(reg.knows(token) && !reg.knows(token + "0") && !reg.knows(""))
    let saved = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    expect(!saved.contains(token) && PhoneRegistry(url: url).knows(token), "only the hash is on disk")
    reg.forget(reg.phones[0].id)
    expect(!reg.knows(token) && PhoneRegistry(url: url).phones.isEmpty)
}

private func pageStandsAlone() {
    let h = WebRemotePage.html
    expect(!h.contains("innerHTML") && !h.contains("https://") && !h.contains("src=\"http") && !h.contains(" onclick=") && !h.contains(" style="))
    expect(WebRemotePage.contentSecurityPolicy.hasPrefix("default-src 'none'; script-src 'sha256-"))
}

private func untrustedXML() {
    expect(!RendererXML.safe(Data("<!DOCTYPE a [<!ENTITY b \"c\">]><a/>".utf8)))
    expect(!RendererXML.safe(Data(String(repeating: "<a>", count: 700).utf8)))
    let body = SOAP.envelope(service: RendererDescription.transport, action: "SetAVTransportURI", args: [("InstanceID", "0"), ("CurrentURI", "http://10.0.0.2/a.flac?x=1&y=2")])
    let a = RendererXML.action(body)
    expect(a?.name == "SetAVTransportURI" && a?.args["CurrentURI"] == "http://10.0.0.2/a.flac?x=1&y=2")
    expect(RendererXML.describe(didl: SOAP.didl(title: "So <What>", url: "http://x/y")).title == "So <What>")
    for u in ["file:///etc/hosts", "ftp://a/b", "x-rincon:abc", "http://localhost/a", "http://127.0.0.1/a", ""] { expect(RendererXML.playable(u) == nil, "refused: \(u)") }
    expect(RendererXML.playable("https://media.example/a.flac") != nil)
    expect(RendererXML.time(3_723.9) == "1:02:03" && RendererXML.time(.nan) == "0:00:00")
}

private func descriptionsParse() {
    let d = Data(RendererDescription.device(name: "A & B", uuid: "u").utf8)
    let dev = UPnPDevice.parse(xml: d, location: URL(string: "http://10.0.0.2:5/description.xml")!)
    expect(dev?.name == "A & B" && dev?.avTransport.path == "/ctl/avt" && dev?.renderingControl?.path == "/ctl/rc")
    for s in ["avt", "rc", "cm"] { expect(RendererDescription.scpd(s).flatMap { XMLTree.parse(Data($0.utf8)) }?.find("actionList") != nil, "scpd \(s)") }
    expect(RendererDescription.scpd("../etc") == nil)
    expect(SSDPResponder.searchTarget(in: SSDP.request(st: "ssdp:all")) == "ssdp:all")
    expect(SSDPResponder.targets(for: "ssdp:all", uuid: "u").count == 6 && SSDPResponder.targets(for: "urn:other", uuid: "u").isEmpty)
}

private func formatsAndRanges() {
    let sink = DirectFormat.accepted(sink: "http-get:*:audio/x-flac:*,http-get:*:audio/mpeg:DLNA.ORG_PN=MP3,rtsp:*:audio/wav:*,junk")
    expect(sink == ["audio/x-flac", "audio/mpeg"])
    expect(DirectFormat.plan(ext: "flac", lossless: true, bits: 24, channels: 2, accepted: sink) == DirectFormat.Plan(mime: "audio/x-flac", ext: "flac", convert: false))
    expect(DirectFormat.plan(ext: "wav", lossless: true, bits: 24, channels: 2, accepted: sink)?.convert == true, "wav goes as FLAC when only FLAC is taken")
    expect(DirectFormat.plan(ext: "wav", lossless: true, bits: 32, channels: 2, accepted: sink) == nil, "32-bit is never cut down")
    expect(DirectFormat.plan(ext: "dsf", lossless: true, bits: 1, channels: 2, accepted: sink) == nil)
    expect(DirectFormat.plan(ext: "m4a", lossless: false, bits: 16, channels: 2, accepted: sink) == nil, "lossy is not re-encoded")
    func r(_ h: String?) -> [Int64]? { DirectFormat.range(h, size: 100).map { [$0.start, $0.end, $0.partial ? 1 : 0] } }
    expect(r(nil) == [0, 99, 0] && r("bytes=10-19") == [10, 19, 1] && r("bytes=90-") == [90, 99, 1] && r("bytes=-10") == [90, 99, 1] && r("bytes=50-500") == [50, 99, 1])
    expect(r("bytes=100-") == nil && r("bytes=a-b") == [0, 99, 0] && r("bytes=0-1,5-6") == [0, 99, 0])
    expect(DirectFormat.step(state: "PLAYING", uri: "b", next: "b", started: true, nearEnd: false) == .advanced)
    expect(DirectFormat.step(state: "STOPPED", uri: "a", next: "b", started: true, nearEnd: true) == .playNext)
    expect(DirectFormat.step(state: "STOPPED", uri: "a", next: "b", started: true, nearEnd: false) == .finished, "stopped by hand stays stopped")
    expect(DirectFormat.step(state: "STOPPED", uri: "a", next: "b", started: false, nearEnd: false) == .stay)
}

private func flacCopyKeepsEverySample() {
    let dir = tempDir("direct-\(UUID().uuidString.prefix(6))")
    let wav = writeWAV(dir.appendingPathComponent("a.wav"), rate: 96_000, bits: 24, frames: 10_000) { f, c in (f * 997 + c * 13) % 100_000 - 50_000 }
    let flac = dir.appendingPathComponent("a.flac")
    do {
        try DirectFormat.writeFLAC(from: wav.path, to: flac)
        let a = try LosslessFile(path: wav.path), b = try LosslessFile(path: flac.path)
        expect(b.info.sampleRate == 96_000 && b.info.sourceBits == 24 && b.info.totalFrames == 10_000, "rate, depth and length kept: \(b.info)")
        expect(readAll(a) == readAll(b), "the samples are identical")
    } catch { expect(false, "\(error.localizedDescription)") }
}

func networkFeatureTests() -> [(String, TestFn)] {
    [("net.requests", requestsAreBounded), ("net.localOnly", onlyTheLocalNetwork), ("net.pairing", pairingIsLimited), ("net.tokens", tokensAreStoredHashed),
     ("net.page", pageStandsAlone), ("net.xml", untrustedXML), ("net.descriptions", descriptionsParse), ("net.direct", formatsAndRanges), ("net.flacCopy", flacCopyKeepsEverySample)]
}
