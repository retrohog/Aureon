import Foundation

/// Answers by path with canned JSON, and keeps the requests.
private final class CannedHTTP: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private let answers: [String: String]
    private var log: [URLRequest] = []
    init(_ answers: [String: String]) { self.answers = answers }
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return log }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        lock.lock(); log.append(request); lock.unlock()
        guard let a = answers[request.url?.path ?? ""] else { return (Data(), 404) }
        return (Data(a.utf8), 200)
    }
}

private func plainHTTPOnlyAtHome() {
    for h in ["localhost", "192.168.1.20", "10.0.0.5", "172.31.0.1", "127.0.0.1", "nas", "tower.local", "::1", "fd00::2"] {
        expect(MediaServerAddress.isPrivate(host: h), "private: \(h)")
    }
    for h in ["music.example.com", "8.8.8.8", "172.32.0.1", "192.169.0.1", "2130706433", "0x7f000001", "10.example.com", "2001:db8::1"] {
        expect(!MediaServerAddress.isPrivate(host: h), "public: \(h)")
    }
    expect((try? MediaServerAddress.url("http://music.example.com")) == nil, "no plain http outside")
    expect((try? MediaServerAddress.url("music.example.com/"))?.absoluteString == "https://music.example.com")
    expect((try? MediaServerAddress.url("https://user:pw@music.example.com")) == nil, "no credentials in the address")
    expect(MediaServerHTTP.mayFollow(from: URL(string: "http://nas:8096/a"), to: URL(string: "https://nas:8920/a")))
    expect(!MediaServerHTTP.mayFollow(from: URL(string: "https://nas/a"), to: URL(string: "https://other/a")), "a token never follows to another host")
}

private func serverPathsHoldNoSecrets() {
    let p = MediaServerPath.make(.plex, profile: "ab12", track: "4711", suffix: "flac")
    expect(p == "plex://ab12/4711.flac", p)
    let parsed = MediaServerPath.parse(p)
    expect(parsed?.kind == .plex && parsed?.profile == "ab12" && parsed?.track == "4711")
    expect(MediaServerPath.parse("jellyfin://ab12/../x") == nil && MediaServerPath.parse("subsonic://a/b") == nil)
}

private func jellyfinSignsInAndReadsTracks() {
    let http = CannedHTTP([
        "/Users/AuthenticateByName": #"{"AccessToken":"tok123","User":{"Id":"u1"}}"#,
        "/Items": #"{"Items":[{"Id":"abc","Name":"So What","Album":"Kind of Blue","AlbumId":"al1","AlbumPrimaryImageTag":"x","Artists":["Miles Davis"],"IndexNumber":1,"RunTimeTicks":5450000000,"MediaSources":[{"Id":"abc","Size":1000,"Path":"/m/01.flac","MediaStreams":[{"Type":"Audio","SampleRate":96000,"BitDepth":24,"Channels":2}]}]}],"TotalRecordCount":1}"#,
    ])
    let signed = try? Blocking.run { try await JellyfinClient.signIn(urlString: "http://nas:8096", username: "me", password: "pw", device: "D1", http: http) }
    expect(signed?.token == "tok123" && signed?.userID == "u1")
    expect(http.requests.first?.httpMethod == "POST")
    guard let c = try? JellyfinClient(urlString: "http://nas:8096", userID: "u1", token: "tok123", device: "D1", http: http),
          let t = (try? Blocking.run { try await c.track(id: "abc") }) ?? nil, let s = try? c.stream(for: t) else { expect(false, "a track is read"); return }
    expect(t.suffix == "flac" && t.sampleRate == 96_000 && t.bitDepth == 24 && abs(t.duration - 545) < 0.001 && t.cover == "al1")
    expect(s.url.absoluteString == "http://nas:8096/Audio/abc/stream?static=true&mediaSourceId=abc", s.url.absoluteString)
    expect(s.headers["Authorization"]?.contains("Token=\"tok123\"") == true)
    expect(http.requests.allSatisfy { !($0.url?.absoluteString.contains("tok123") ?? false) }, "the token stays out of addresses")
}

private func plexReadsTheFilePart() {
    let http = CannedHTTP([
        "/library/metadata/42": #"{"MediaContainer":{"Metadata":[{"ratingKey":"42","title":"Aja","parentTitle":"Aja","grandparentTitle":"Steely Dan","index":1,"duration":480000,"Media":[{"audioChannels":2,"Part":[{"key":"/library/parts/7/1/file.flac","size":2000}]}]}]}}"#,
        "/library/sections": #"{"MediaContainer":{"Directory":[{"type":"artist","key":"3"},{"type":"movie","key":"1"}]}}"#,
    ])
    guard let c = try? PlexClient(urlString: "https://plex.example.com", token: "secret-token", device: "D1", http: http),
          let t = (try? Blocking.run { try await c.track(id: "42") }) ?? nil, let s = try? c.stream(for: t) else { expect(false, "a track is read"); return }
    expect(t.suffix == "flac" && t.size == 2000 && t.duration == 480 && t.albumArtist == "Steely Dan" && t.isPlayable)
    expect(s.url.absoluteString == "https://plex.example.com/library/parts/7/1/file.flac" && s.headers["X-Plex-Token"] == "secret-token")
    expect((try? Blocking.run { try await c.ping() }) == "Plex, 1 music library")
    var moved = t; moved.locator = "//evil.example.com/x.flac"
    expect((try? c.stream(for: moved)) == nil, "a part must be on the server itself")
}

private func discogsReadsAReleaseAndHidesTheToken() {
    let release = #"{"id":5,"title":"Kind of Blue","country":"US","year":1959,"released":"1959-08-17","notes":"Cut at [l=Columbia 30th Street].","labels":[{"name":"Columbia (2)","catno":"CL 1355"}],"formats":[{"name":"Vinyl","qty":"1","descriptions":["LP","Mono"]}],"extraartists":[{"name":"Teo Macero","role":"Producer","tracks":""}]}"#
    let r = try? DiscogsParser.release(Data(release.utf8))
    expect(r?.labels.first == DiscogsRelease.Label(name: "Columbia", catalogNumber: "CL 1355"))
    expect(r?.formats == ["Vinyl, LP, Mono"] && r?.year == 1959 && r?.notes == "Cut at Columbia 30th Street.")
    expect(r?.credits.first?.role == "Producer")
    let found = try? DiscogsParser.search(Data(#"{"results":[{"id":5,"title":"Miles Davis - Kind Of Blue","year":"1959","catno":"CL 1355","label":["Columbia"],"format":["Vinyl","LP"]}]}"#.utf8))
    expect(found?.first?.catalogNumber == "CL 1355" && found?.first?.format == "Vinyl, LP")
    let req = try? DiscogsClient(token: "abc123").request("/releases/5")
    expect(req?.value(forHTTPHeaderField: "Authorization") == "Discogs token=abc123" && req?.value(forHTTPHeaderField: "User-Agent") == DiscogsClient.userAgent)
    expect(req?.url?.absoluteString == "https://api.discogs.com/releases/5")
}

private func eqSidesAreLevelled() {
    var flat = EQSettings(); flat.enabled = true
    expect(abs(EQCompare.loudnessDB(flat)) < 0.01, "flat changes nothing")
    var cut = flat; cut.autoPreamp = false; cut.preampDB = -6
    let t = EQCompare.trims(flat, cut)
    expect(abs(t.a + 6) < 0.01 && abs(t.b) < 0.01, "the louder side comes down: \(t)")
    var mid = flat; mid.autoPreamp = false; mid.bands[5].gainDB = 6
    let u = EQCompare.trims(mid, flat)
    expect(u.a < -0.3 && u.b == 0, "a boost counts as louder: \(u)")
    let m = EQCompare.matched(mid, trim: u.a)
    expect(abs(EQCompare.loudnessDB(m) - EQCompare.loudnessDB(flat)) < 0.01, "after the trim both are equally loud")
    expect(abs(EQCompare.responseDB(EQCompare.sections(mid), atHz: 1000) - 6) < 0.05, "the curve peaks at the band's gain")
}

func serviceTests() -> [(String, TestFn)] {
    [("services.privateHTTP", plainHTTPOnlyAtHome), ("services.paths", serverPathsHoldNoSecrets), ("services.jellyfin", jellyfinSignsInAndReadsTracks),
     ("services.plex", plexReadsTheFilePart), ("services.discogs", discogsReadsAReleaseAndHidesTheToken), ("services.eqLoudness", eqSidesAreLevelled)]
}
