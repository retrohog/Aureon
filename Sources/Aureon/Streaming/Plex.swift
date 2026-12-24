import Foundation

// A Plex Media Server, reached directly with its address and an access token the user enters (X-Plex-Token). Answers are asked for as
// JSON, and the file played is the media part itself. Nothing goes through plex.tv and the server is never asked to transcode.

final class PlexClient: MediaServerClient, @unchecked Sendable {
    let base: URL
    private let token: String
    private let device: String
    private let http: HTTPClient

    init(urlString: String, token: String, device: String, http: HTTPClient = MediaServerHTTP.shared) throws {
        base = try MediaServerAddress.url(urlString)
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.device = device; self.http = http
    }

    private var headers: [String: String] {
        ["X-Plex-Token": token, "X-Plex-Client-Identifier": device, "X-Plex-Product": "Aureon", "X-Plex-Version": "0.6"]
    }

    private func request(_ path: String, _ items: [URLQueryItem] = []) throws -> URLRequest {
        var req = URLRequest(url: try MediaServerWire.url(base, path, items))
        req.timeoutInterval = 30
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    private func container(_ path: String, _ items: [URLQueryItem] = [], start: Int? = nil) async throws -> JSONObject {
        var req = try request(path, items)
        if let start {
            req.setValue("\(start)", forHTTPHeaderField: "X-Plex-Container-Start")
            req.setValue("\(MediaServerWire.pageSize)", forHTTPHeaderField: "X-Plex-Container-Size")
        }
        guard let c = try await MediaServerWire.json(http, req).obj("MediaContainer") else { throw MediaServerError.badAnswer }
        return c
    }

    /// Reads every page of a list, up to a generous cap.
    private func all(_ path: String, _ items: [URLQueryItem] = []) async throws -> [JSONObject] {
        var out: [JSONObject] = []
        while out.count < MediaServerWire.listLimit {
            let c = try await container(path, items, start: out.count)
            let page = c.arr("Metadata")
            out += page
            let total = MediaServerWire.int(c.num("totalSize")) ?? out.count
            if page.isEmpty || out.count >= total { break }
        }
        return out
    }

    /// The ids of the music libraries.
    private func sections() async throws -> [String] {
        let c = try await container("/library/sections")
        return c.arr("Directory").filter { $0.str("type") == "artist" }.compactMap { Self.id($0["key"]) }
    }

    /// Plex writes ids as strings in some places and numbers in others.
    static func id(_ v: Any?) -> String? {
        let s = (v as? String) ?? (v as? NSNumber)?.stringValue
        return s.flatMap { MediaServerWire.isID($0) ? $0 : nil }
    }

    static func group(_ j: JSONObject, kind: MediaGroup.Kind) -> MediaGroup? {
        guard let id = Self.id(j["ratingKey"]) else { return nil }
        var detail = ""
        if kind == .album { detail = [j.str("parentTitle"), MediaServerWire.int(j.num("year")).map(String.init)].compactMap { $0 }.joined(separator: " · ") }
        if kind == .playlist, let n = MediaServerWire.int(j.num("leafCount")) { detail = "\(n) tracks" }
        return MediaGroup(id: id, kind: kind, name: j.str("title") ?? "", detail: detail)
    }

    /// A picture or file path from the server, accepted only when it stays inside the server's own library.
    static func libraryPath(_ s: String?) -> String? {
        guard let s, s.hasPrefix("/library/"), !s.contains(".."), !s.contains("?"), !s.contains("#") else { return nil }
        return s
    }

    static func track(_ j: JSONObject) -> MediaTrack? {
        guard let id = Self.id(j["ratingKey"]), let title = j.str("title") else { return nil }
        let media = j.arr("Media").first
        let part = media?.arr("Part").first
        let key = libraryPath(part?.str("key"))
        var suffix = ((key ?? "") as NSString).pathExtension.lowercased()
        if suffix.isEmpty { suffix = (part?.str("container") ?? media?.str("container") ?? "").lowercased() }
        let audio = part?.arr("Stream").first { MediaServerWire.int($0.num("streamType")) == 2 }
        let ms = j.num("duration") ?? 0
        let seconds: Double = ms.isFinite && ms > 0 ? ms / 1000 : 0
        return MediaTrack(id: id, title: title, album: j.str("parentTitle"), albumID: Self.id(j["parentRatingKey"]),
                          artist: j.str("originalTitle") ?? j.str("grandparentTitle"), albumArtist: j.str("grandparentTitle"),
                          track: MediaServerWire.int(j.num("index")), disc: MediaServerWire.int(j.num("parentIndex")), year: MediaServerWire.int(j.num("parentYear") ?? j.num("year")),
                          genre: j.arr("Genre").first?.str("tag"), duration: seconds, size: MediaServerWire.size(part?.num("size")), suffix: suffix,
                          sampleRate: audio?.num("samplingRate"), bitDepth: MediaServerWire.int(audio?.num("bitDepth")), channels: MediaServerWire.int(media?.num("audioChannels")),
                          locator: key, cover: libraryPath(j.str("thumb") ?? j.str("parentThumb")))
    }

    func ping() async throws -> String {
        let n = try await sections().count
        return n == 0 ? "Plex, with no music library" : "Plex, \(n) music librar\(n == 1 ? "y" : "ies")"
    }

    func groups(_ kind: MediaGroup.Kind) async throws -> [MediaGroup] {
        var raw: [JSONObject] = []
        switch kind {
        case .playlist: raw = try await all("/playlists", [URLQueryItem(name: "playlistType", value: "audio")])
        case .artist, .album:
            for s in try await sections() { raw += try await all("/library/sections/\(s)/all", [URLQueryItem(name: "type", value: kind == .artist ? "8" : "9")]) }
        }
        return raw.compactMap { Self.group($0, kind: kind) }
    }

    func albums(ofArtist id: String) async throws -> [MediaGroup] {
        guard MediaServerWire.isID(id) else { return [] }
        return try await all("/library/metadata/\(id)/children").compactMap { Self.group($0, kind: .album) }
    }

    func tracks(in group: MediaGroup) async throws -> [MediaTrack] {
        guard MediaServerWire.isID(group.id) else { throw MediaServerError.badAnswer }
        let path: String
        switch group.kind {
        case .album: path = "/library/metadata/\(group.id)/children"
        case .artist: path = "/library/metadata/\(group.id)/allLeaves"
        case .playlist: path = "/playlists/\(group.id)/items"
        }
        return try await all(path).compactMap(Self.track)
    }

    func search(_ text: String) async throws -> MediaSearch {
        let c = try await container("/hubs/search", [URLQueryItem(name: "query", value: text), URLQueryItem(name: "limit", value: "30")])
        var out = MediaSearch()
        for hub in c.arr("Hub") {
            for j in hub.arr("Metadata") {
                switch j.str("type") {
                case "artist": if let g = Self.group(j, kind: .artist) { out.groups.append(g) }
                case "album": if let g = Self.group(j, kind: .album) { out.groups.append(g) }
                case "playlist": if j.str("playlistType") == "audio", let g = Self.group(j, kind: .playlist) { out.groups.append(g) }
                case "track": if let t = Self.track(j) { out.tracks.append(t) }
                default: break
                }
            }
        }
        return out
    }

    func track(id: String) async throws -> MediaTrack? {
        guard MediaServerWire.isID(id) else { return nil }
        return try await container("/library/metadata/\(id)").arr("Metadata").first.flatMap(Self.track)
    }

    func eachTrackPage(_ body: @Sendable ([MediaTrack], Int) -> Bool) async throws {
        var before = 0, total = 0
        let keys = try await sections()
        for s in keys {
            var offset = 0
            while true {
                let c = try await container("/library/sections/\(s)/all", [URLQueryItem(name: "type", value: "10")], start: offset)
                let page = c.arr("Metadata")
                offset += page.count
                let here = MediaServerWire.int(c.num("totalSize")) ?? offset
                total = before + here
                if !body(page.compactMap(Self.track), total) { return }
                if page.isEmpty || offset >= here { break }
            }
            before = total
        }
    }

    func stream(for track: MediaTrack) throws -> (url: URL, headers: [String: String]) {
        guard let key = Self.libraryPath(track.locator), key.hasPrefix("/library/parts/") else { throw AureonError.message("The server did not say where this file is.") }
        return (try MediaServerWire.url(base, key), headers)
    }

    func coverArt(_ cover: String) async throws -> Data? {
        guard let path = Self.libraryPath(cover) else { return nil }
        var req = try request(path)
        req.setValue("image/*", forHTTPHeaderField: "Accept")
        return try await MediaServerWire.picture(http, req)
    }
}
