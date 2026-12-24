import Foundation

// Jellyfin and Plex servers of the user's own. The original file streams into the same chunk reader as a bucket or a Subsonic server.
// This file holds what both kinds share (addresses, paths, readers, import) and the Jellyfin client; Plex.swift holds the Plex client.
//
// Access tokens live in the Keychain and travel in request headers, so no URL, queue entry or error message carries one.
// Jellyfin API: https://api.jellyfin.org

enum MediaServerKind: String, Codable, Sendable, CaseIterable {
    case jellyfin, plex
    var title: String { self == .jellyfin ? "Jellyfin" : "Plex" }
    var scheme: String { rawValue + "://" }
}

struct MediaServerProfile: Codable, Identifiable, Equatable, Sendable {
    var id: String = UUID().uuidString.prefix(8).lowercased().description
    var kind: MediaServerKind = .jellyfin
    var name = ""
    var url = ""
    var username = ""                 // Jellyfin only
    var userID = ""                   // Jellyfin only: the id the server gave at sign-in
    var secretAccount: String { "\(kind.rawValue).\(id)" }
}

struct MediaTrack: Equatable, Sendable, Identifiable {
    var id: String
    var title: String
    var album: String?
    var albumID: String?
    var artist: String?
    var albumArtist: String?
    var track: Int?
    var disc: Int?
    var year: Int?
    var genre: String?
    var duration = 0.0
    var size: Int64 = 0
    var suffix = ""
    var sampleRate: Double?
    var bitDepth: Int?
    var channels: Int?
    var locator: String?              // Jellyfin: media source id. Plex: the path of the file part.
    var cover: String?                // Jellyfin: the item with the picture. Plex: the picture's path.

    /// Formats the player can decode from a stream. Others are left out rather than transcoded.
    static let playable: Set<String> = ["flac", "m4a", "mp4", "alac", "wav", "aif", "aiff", "aifc", "caf", "mp3", "aac"]
    var isPlayable: Bool { Self.playable.contains(suffix) && size > 0 }
}

/// An artist, album or playlist on the server.
struct MediaGroup: Equatable, Sendable, Identifiable {
    enum Kind: String, Sendable { case artist, album, playlist }
    var id: String
    var kind: Kind
    var name: String
    var detail: String = ""
}

struct MediaSearch: Equatable, Sendable {
    var groups: [MediaGroup] = []
    var tracks: [MediaTrack] = []
}

enum MediaServerError: LocalizedError, Equatable {
    case rejected
    case http(Int)
    case badAnswer
    case insecure
    var errorDescription: String? {
        switch self {
        case .rejected: return "The server rejected the sign-in. Check the user name, password or token."
        case .http(let s): return "The server answered HTTP \(s). Check the address."
        case .badAnswer: return "That address does not answer like the expected server."
        case .insecure: return "Plain http is only allowed on your own network (a private IP address or a .local name). Use https:// for this server."
        }
    }
}

enum MediaServerAddress {
    /// The server's base URL: https unless the user typed http, and http only for hosts on a private network.
    static func url(_ text: String) throws -> URL {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        guard let c = URLComponents(string: s), let u = c.url, let host = u.host, !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil else { throw MediaServerError.badAnswer }
        switch (c.scheme ?? "").lowercased() {
        case "https": return u
        case "http": if isPrivate(host: host) { return u }; throw MediaServerError.insecure
        default: throw MediaServerError.badAnswer
        }
    }

    static func isPrivate(host raw: String) -> Bool {
        let h = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h == "::1" { return true }
        if h.contains(":") { return h.hasPrefix("fe80:") || h.hasPrefix("fc") || h.hasPrefix("fd") }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { p -> Int? in p.allSatisfy(\.isNumber) && (p == "0" || !p.hasPrefix("0")) ? Int(p) : nil }
        if parts.count == 4, numbers.count == 4, numbers.allSatisfy({ (0...255).contains($0) }) {
            let a = numbers[0], b = numbers[1]
            return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b)) || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b))
        }
        if h.hasSuffix(".local") { return true }
        // an unqualified machine name, not a number written another way
        return !h.contains(".") && h.contains(where: \.isLetter) && !h.hasPrefix("0x")
    }
}

/// HTTP for media servers: a redirect is followed only to the same host, so a token header never leaves for another one.
final class MediaServerHTTP: NSObject, HTTPClient, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = MediaServerHTTP()
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost = 8; c.timeoutIntervalForRequest = 30; c.timeoutIntervalForResource = 300
        c.requestCachePolicy = .reloadIgnoringLocalCacheData; c.urlCache = nil; c.waitsForConnectivity = false
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()
    private let lock = NSLock()

    private var current: URLSession { lock.lock(); defer { lock.unlock() }; return session }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (d, r) = try await current.data(for: request)
        return (d, (r as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func mayFollow(from: URL?, to: URL?) -> Bool {
        guard let from, let to, let a = from.host?.lowercased(), let b = to.host?.lowercased(), a == b else { return false }
        let s = from.scheme?.lowercased(), t = to.scheme?.lowercased()
        return (s == t && from.port == to.port) || (s == "http" && t == "https")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        Self.mayFollow(from: task.originalRequest?.url, to: request.url) ? request : nil
    }
}

/// What the app needs from a server, whichever kind it is.
protocol MediaServerClient: Sendable {
    /// Checks the address and the token; returns a short description of the server.
    func ping() async throws -> String
    func groups(_ kind: MediaGroup.Kind) async throws -> [MediaGroup]
    func albums(ofArtist id: String) async throws -> [MediaGroup]
    func tracks(in group: MediaGroup) async throws -> [MediaTrack]
    func search(_ text: String) async throws -> MediaSearch
    func track(id: String) async throws -> MediaTrack?
    /// Every track on the server in pages; `body` gets the page and the total, and returns false to stop.
    func eachTrackPage(_ body: @Sendable ([MediaTrack], Int) -> Bool) async throws
    /// The original file and the headers that authorise it.
    func stream(for track: MediaTrack) throws -> (url: URL, headers: [String: String])
    func coverArt(_ cover: String) async throws -> Data?
}

enum MediaServerWire {
    static let pageSize = 500
    static let listLimit = 20_000
    static let maxAnswer = 48 << 20

    /// Ids are put into URL paths and library paths, so only plain characters are accepted.
    static func isID(_ s: String) -> Bool { !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }

    static func url(_ base: URL, _ path: String, _ items: [URLQueryItem] = []) throws -> URL {
        guard var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw MediaServerError.badAnswer }
        var p = c.path
        while p.hasSuffix("/") { p.removeLast() }
        c.path = p + path
        if !items.isEmpty {
            c.queryItems = items
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let u = c.url else { throw MediaServerError.badAnswer }
        return u
    }

    static func json(_ http: HTTPClient, _ request: URLRequest) async throws -> JSONObject {
        let (d, status) = try await http.send(request)
        if status == 401 || status == 403 { throw MediaServerError.rejected }
        guard status == 200 else { throw MediaServerError.http(status) }
        guard d.count <= maxAnswer, let o = try? parseJSON(d) else { throw MediaServerError.badAnswer }
        return o
    }

    static func picture(_ http: HTTPClient, _ request: URLRequest) async throws -> Data? {
        let (d, status) = try await http.send(request)
        return status == 200 && !d.isEmpty && d.count <= 16 << 20 ? d : nil
    }

    /// A number from the server as a whole number, or nil when it is absurd.
    static func int(_ v: Double?) -> Int? { guard let v, v.isFinite, v >= 0, v < 1e9 else { return nil }; return Int(v) }
    static func size(_ v: Double?) -> Int64 { guard let v, v.isFinite, v > 0, v < 1e13 else { return 0 }; return Int64(v) }
}

// MARK: - Jellyfin

final class JellyfinClient: MediaServerClient, @unchecked Sendable {
    let base: URL
    private let userID: String
    private let token: String
    private let device: String
    private let http: HTTPClient

    init(urlString: String, userID: String, token: String, device: String, http: HTTPClient = MediaServerHTTP.shared) throws {
        base = try MediaServerAddress.url(urlString)
        self.userID = userID; self.token = token; self.device = device; self.http = http
    }

    static func authorization(token: String?, device: String) -> String {
        func clean(_ s: String) -> String { s.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_") } }
        var v = "MediaBrowser Client=\"Aureon\", Device=\"Mac\", DeviceId=\"\(clean(device))\", Version=\"0.6\""
        if let token { v += ", Token=\"\(clean(token))\"" }
        return v
    }

    /// Exchanges a user name and password for an access token. The password is not kept.
    static func signIn(urlString: String, username: String, password: String, device: String, http: HTTPClient = MediaServerHTTP.shared) async throws -> (token: String, userID: String) {
        var req = URLRequest(url: try MediaServerWire.url(try MediaServerAddress.url(urlString), "/Users/AuthenticateByName"))
        req.httpMethod = "POST"; req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(authorization(token: nil, device: device), forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["Username": username, "Pw": password])
        let j = try await MediaServerWire.json(http, req)
        guard let token = j.str("AccessToken"), !token.isEmpty, let uid = j.obj("User")?.str("Id"), MediaServerWire.isID(uid) else { throw MediaServerError.badAnswer }
        return (token, uid)
    }

    private var headers: [String: String] { ["Authorization": Self.authorization(token: token, device: device)] }

    private func request(_ path: String, _ items: [URLQueryItem]) throws -> URLRequest {
        var req = URLRequest(url: try MediaServerWire.url(base, path, items))
        req.timeoutInterval = 30
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    private func items(_ path: String, _ query: [String: String]) async throws -> (items: [JSONObject], total: Int) {
        var q = query
        q["userId"] = userID
        let list = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let j = try await MediaServerWire.json(http, try request(path, list))
        let a = j.arr("Items")
        return (a, MediaServerWire.int(j.num("TotalRecordCount")) ?? a.count)
    }

    /// Reads every page of a list, up to a generous cap.
    private func all(_ path: String, _ query: [String: String]) async throws -> [JSONObject] {
        var out: [JSONObject] = []
        while out.count < MediaServerWire.listLimit {
            var q = query
            q["startIndex"] = "\(out.count)"; q["limit"] = "\(MediaServerWire.pageSize)"
            let page = try await items(path, q)
            out += page.items
            if page.items.count < MediaServerWire.pageSize { break }
        }
        return out
    }

    static func group(_ j: JSONObject, kind: MediaGroup.Kind) -> MediaGroup? {
        guard let id = j.str("Id"), MediaServerWire.isID(id) else { return nil }
        var detail = ""
        if kind == .album { detail = [j.str("AlbumArtist"), MediaServerWire.int(j.num("ProductionYear")).map(String.init)].compactMap { $0 }.joined(separator: " · ") }
        if kind == .playlist, let n = MediaServerWire.int(j.num("ChildCount")) { detail = "\(n) tracks" }
        return MediaGroup(id: id, kind: kind, name: j.str("Name") ?? "", detail: detail)
    }

    static func track(_ j: JSONObject) -> MediaTrack? {
        guard let id = j.str("Id"), MediaServerWire.isID(id), let title = j.str("Name") else { return nil }
        let source = j.arr("MediaSources").first
        let audio = source?.arr("MediaStreams").first { $0.str("Type") == "Audio" }
        var suffix = ((source?.str("Path") ?? "") as NSString).pathExtension.lowercased()
        if !MediaTrack.playable.contains(suffix) {
            // "mov,mp4,m4a,…" lists every name of the container
            let names = (source?.str("Container") ?? j.str("Container") ?? "").lowercased().split(separator: ",").map(String.init)
            suffix = names.contains("m4a") ? "m4a" : (names.first { MediaTrack.playable.contains($0) } ?? names.first ?? suffix)
        }
        let album = j.str("AlbumId").flatMap { MediaServerWire.isID($0) ? $0 : nil }
        let cover = j.str("AlbumPrimaryImageTag") != nil ? album : id
        let ticks = j.num("RunTimeTicks") ?? 0
        let seconds: Double = ticks.isFinite && ticks > 0 ? ticks / 10_000_000 : 0
        return MediaTrack(id: id, title: title, album: j.str("Album"), albumID: album, artist: j.strs("Artists").first, albumArtist: j.str("AlbumArtist"),
                          track: MediaServerWire.int(j.num("IndexNumber")), disc: MediaServerWire.int(j.num("ParentIndexNumber")), year: MediaServerWire.int(j.num("ProductionYear")),
                          genre: j.strs("Genres").first, duration: seconds, size: MediaServerWire.size(source?.num("Size")), suffix: suffix,
                          sampleRate: audio?.num("SampleRate"), bitDepth: MediaServerWire.int(audio?.num("BitDepth")), channels: MediaServerWire.int(audio?.num("Channels")),
                          locator: source?.str("Id").flatMap { MediaServerWire.isID($0) ? $0 : nil }, cover: cover)
    }

    private static let trackFields = "MediaSources,Genres"

    func ping() async throws -> String {
        let j = try await MediaServerWire.json(http, try request("/System/Info", []))
        return "Jellyfin \(j.str("Version") ?? "server")"
    }

    func groups(_ kind: MediaGroup.Kind) async throws -> [MediaGroup] {
        let raw: [JSONObject]
        switch kind {
        case .artist: raw = try await all("/Artists/AlbumArtists", ["sortBy": "SortName", "recursive": "true"])
        case .album: raw = try await all("/Items", ["includeItemTypes": "MusicAlbum", "recursive": "true", "sortBy": "SortName"])
        case .playlist: raw = try await all("/Items", ["includeItemTypes": "Playlist", "recursive": "true", "sortBy": "SortName", "fields": "ChildCount"]).filter { ($0.str("MediaType") ?? "Audio") == "Audio" }
        }
        return raw.compactMap { Self.group($0, kind: kind) }
    }

    func albums(ofArtist id: String) async throws -> [MediaGroup] {
        try await all("/Items", ["includeItemTypes": "MusicAlbum", "recursive": "true", "albumArtistIds": id, "sortBy": "ProductionYear,SortName"]).compactMap { Self.group($0, kind: .album) }
    }

    func tracks(in group: MediaGroup) async throws -> [MediaTrack] {
        guard MediaServerWire.isID(group.id) else { throw MediaServerError.badAnswer }
        let raw: [JSONObject]
        switch group.kind {
        case .album: raw = try await all("/Items", ["parentId": group.id, "includeItemTypes": "Audio", "sortBy": "ParentIndexNumber,IndexNumber,SortName", "fields": Self.trackFields])
        case .playlist: raw = try await all("/Playlists/\(group.id)/Items", ["fields": Self.trackFields])
        case .artist: raw = try await all("/Items", ["albumArtistIds": group.id, "includeItemTypes": "Audio", "recursive": "true", "sortBy": "Album,ParentIndexNumber,IndexNumber", "fields": Self.trackFields])
        }
        return raw.compactMap(Self.track)
    }

    func search(_ text: String) async throws -> MediaSearch {
        let artists = try await items("/Artists/AlbumArtists", ["searchTerm": text, "limit": "20"]).items.compactMap { Self.group($0, kind: .artist) }
        let found = try await items("/Items", ["searchTerm": text, "includeItemTypes": "MusicAlbum,Audio,Playlist", "recursive": "true", "limit": "80", "fields": Self.trackFields]).items
        var out = MediaSearch(groups: artists)
        for j in found {
            switch j.str("Type") {
            case "MusicAlbum": if let g = Self.group(j, kind: .album) { out.groups.append(g) }
            case "Playlist": if let g = Self.group(j, kind: .playlist) { out.groups.append(g) }
            case "Audio": if let t = Self.track(j) { out.tracks.append(t) }
            default: break
            }
        }
        return out
    }

    func track(id: String) async throws -> MediaTrack? {
        guard MediaServerWire.isID(id) else { return nil }
        return try await items("/Items", ["ids": id, "fields": Self.trackFields]).items.first.flatMap(Self.track)
    }

    func eachTrackPage(_ body: @Sendable ([MediaTrack], Int) -> Bool) async throws {
        var offset = 0
        while true {
            let page = try await items("/Items", ["includeItemTypes": "Audio", "recursive": "true", "sortBy": "SortName", "fields": Self.trackFields,
                                                 "startIndex": "\(offset)", "limit": "\(MediaServerWire.pageSize)"])
            offset += page.items.count
            if !body(page.items.compactMap(Self.track), page.total) || page.items.count < MediaServerWire.pageSize { break }
        }
    }

    /// `static=true` asks for the file as it is on disk, with byte ranges.
    func stream(for track: MediaTrack) throws -> (url: URL, headers: [String: String]) {
        guard MediaServerWire.isID(track.id) else { throw MediaServerError.badAnswer }
        var q = [URLQueryItem(name: "static", value: "true")]
        if let s = track.locator { q.append(URLQueryItem(name: "mediaSourceId", value: s)) }
        return (try MediaServerWire.url(base, "/Audio/\(track.id)/stream", q), headers)
    }

    func coverArt(_ cover: String) async throws -> Data? {
        guard MediaServerWire.isID(cover) else { return nil }
        var req = try request("/Items/\(cover)/Images/Primary", [URLQueryItem(name: "maxWidth", value: "600")])
        req.setValue("image/*", forHTTPHeaderField: "Accept")
        return try await MediaServerWire.picture(http, req)
    }
}

// MARK: - Library paths

/// `jellyfin://profile/track.flac` and `plex://profile/track.flac`: an id only, never an address or a token.
enum MediaServerPath {
    static func isMediaServer(_ p: String) -> Bool { MediaServerKind.allCases.contains { p.hasPrefix($0.scheme) } }
    static func make(_ kind: MediaServerKind, profile: String, track: String, suffix: String) -> String { kind.scheme + profile + "/" + track + (suffix.isEmpty ? "" : "." + suffix) }
    static func parse(_ p: String) -> (kind: MediaServerKind, profile: String, track: String)? {
        guard let kind = MediaServerKind.allCases.first(where: { p.hasPrefix($0.scheme) }) else { return nil }
        let rest = p.dropFirst(kind.scheme.count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        var t = String(rest[rest.index(after: slash)...])
        if let dot = t.lastIndex(of: "."), t.distance(from: dot, to: t.endIndex) <= 6 { t = String(t[..<dot]) }
        return MediaServerWire.isID(t) ? (kind, String(rest[..<slash]), t) : nil
    }
}

// MARK: - Registry (profiles, readers)

final class MediaServerRegistry: @unchecked Sendable {
    static let shared = MediaServerRegistry()
    var secrets: SecretStore = KeychainSecretStore()
    var http: HTTPClient = MediaServerHTTP.shared
    var defaults = UserDefaults.standard
    var playbackConfig = ChunkedReader.Config()

    private let lock = NSLock()
    private var readers: [(path: String, reader: ChunkedReader)] = []
    private var known: [String: MediaTrack] = [:]

    var profiles: [MediaServerProfile] {
        get { (defaults.data(forKey: "aureon.mediaservers.profiles").flatMap { try? JSONDecoder().decode([MediaServerProfile].self, from: $0) }) ?? [] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "aureon.mediaservers.profiles") }
    }
    func profile(_ id: String) -> MediaServerProfile? { profiles.first { $0.id == id } }

    /// An id for this installation, which Jellyfin asks every client to send.
    var deviceID: String {
        if let d = defaults.string(forKey: "aureon.mediaservers.device") { return d }
        let d = UUID().uuidString
        defaults.set(d, forKey: "aureon.mediaservers.device")
        return d
    }

    func save(_ p: MediaServerProfile, token: String?) {
        var all = profiles
        if let i = all.firstIndex(where: { $0.id == p.id }) { all[i] = p } else { all.append(p) }
        profiles = all
        if let token, !token.isEmpty { secrets.set(token, for: p.secretAccount) }
        forget(p.id)
    }

    func remove(_ p: MediaServerProfile) {
        profiles = profiles.filter { $0.id != p.id }
        secrets.set(nil, for: p.secretAccount)
        forget(p.id)
    }

    private func forget(_ profile: String) {
        lock.lock()
        readers.removeAll { MediaServerPath.parse($0.path)?.profile == profile }
        known = known.filter { MediaServerPath.parse($0.key)?.profile != profile }
        lock.unlock()
    }

    func client(for p: MediaServerProfile) throws -> MediaServerClient {
        guard let token = secrets.get(p.secretAccount), !token.isEmpty else { throw AureonError.message("“\(p.name)” is signed out: edit it on the Cloud page.") }
        switch p.kind {
        case .jellyfin: return try JellyfinClient(urlString: p.url, userID: p.userID, token: token, device: deviceID, http: http)
        case .plex: return try PlexClient(urlString: p.url, token: token, device: deviceID, http: http)
        }
    }

    func remember(_ track: MediaTrack, for path: String) { lock.lock(); known[path] = track; lock.unlock() }

    private func lookUp(_ path: String, id: String, client: MediaServerClient) throws -> MediaTrack {
        lock.lock(); let have = known[path]; lock.unlock()
        if let have { return have }
        guard let t = try Blocking.run({ try await client.track(id: id) }) else { throw AureonError.message("The server no longer has this track.") }
        remember(t, for: path)
        return t
    }

    func reader(for path: String) throws -> ChunkedReader {
        lock.lock()
        if let i = readers.firstIndex(where: { $0.path == path }) { let r = readers.remove(at: i); readers.append(r); lock.unlock(); return r.reader }
        lock.unlock()
        guard let parsed = MediaServerPath.parse(path), let p = profile(parsed.profile) else { throw AureonError.message("This track belongs to a media server that is no longer set up.") }
        let client = try client(for: p)
        let track = try lookUp(path, id: parsed.track, client: client)
        guard track.size > 0 else { throw AureonError.message("The server did not say how big this file is, so it cannot be streamed.") }
        let source = try client.stream(for: track)
        let fetcher = HTTPRangeFetcher(url: source.url, size: track.size, http: http, headers: source.headers)
        let r = ChunkedReader(fetcher: fetcher, config: playbackConfig)
        lock.lock(); readers.append((path, r)); if readers.count > 4 { readers.removeFirst(readers.count - 4) }; lock.unlock()
        return r
    }

    func openFile(_ path: String) throws -> LosslessFile {
        let ext = (path as NSString).pathExtension
        let r = try reader(for: path)
        let f = try RemoteAudioHandle.open(reader: r, fileExtension: ext)
        if f.info.duration > 0 { r.setBitrate(bytesPerSecond: Double(r.size) / f.info.duration) }
        return f
    }

    func warm(_ path: String) { DispatchQueue.global(qos: .utility).async { [self] in (try? reader(for: path))?.warm(head: 3, tail: 1) } }

    func coverArt(for path: String) -> Data? {
        guard let parsed = MediaServerPath.parse(path), let p = profile(parsed.profile), let c = try? client(for: p),
              let cover = (try? lookUp(path, id: parsed.track, client: c))?.cover else { return nil }
        return try? Blocking.run { try await c.coverArt(cover) }
    }
}

// MARK: - Importer

enum MediaServerImporter {
    struct Report: Equatable { var songs = 0, skipped = 0, removed = 0 }

    static func facts(_ t: MediaTrack, path: String) -> FileFacts {
        var f = FileFacts(path: path, mtime: 0, size: t.size)
        f.duration = t.duration; f.sampleRate = t.sampleRate ?? 0; f.bitDepth = t.bitDepth ?? 0; f.channels = t.channels ?? 2; f.codec = t.suffix.uppercased()
        return f
    }

    static func tags(_ t: MediaTrack) -> TrackMetadata {
        var m = TrackMetadata()
        m.title = t.title; m.album = t.album; m.trackNumber = t.track; m.discNumber = t.disc; m.year = t.year
        m.date = t.year.map(String.init)
        if let g = t.genre, !g.isEmpty { m.genres = [g] }
        if let a = t.artist ?? t.albumArtist, !a.isEmpty { m.credits.append(Credit(role: .artist, name: a)) }
        if let a = t.albumArtist ?? t.artist, !a.isEmpty { m.credits.append(Credit(role: .albumArtist, name: a)) }
        return m
    }

    /// Puts tracks into the library (and remembers where each file is), returning their paths in the same order. Unplayable ones are left out.
    @discardableResult
    static func add(_ tracks: [MediaTrack], profile: MediaServerProfile, registry: MediaServerRegistry = .shared, store: LibraryStore) -> [String] {
        var items: [(facts: FileFacts, tags: TrackMetadata)] = [], paths: [String] = []
        for t in tracks where t.isPlayable {
            let path = MediaServerPath.make(profile.kind, profile: profile.id, track: t.id, suffix: t.suffix)
            registry.remember(t, for: path)
            items.append((facts(t, path: path), tags(t))); paths.append(path)
        }
        if !items.isEmpty { store.upsert(items) }
        return paths
    }

    /// Indexes the whole server. Tracks gone from it are removed only after a complete listing.
    static func run(profile: MediaServerProfile, registry: MediaServerRegistry = .shared, store: LibraryStore,
                    progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }, cancelled: @escaping @Sendable () -> Bool = { false }) throws -> Report {
        let client = try registry.client(for: profile)
        final class Shared: @unchecked Sendable { var report = Report(); var paths = Set<String>(); var seen = 0 }
        let sh = Shared()
        try Blocking.run {
            try await client.eachTrackPage { page, total in
                let paths = MediaServerImporter.add(page, profile: profile, registry: registry, store: store)
                sh.paths.formUnion(paths)
                sh.report.songs += paths.count; sh.report.skipped += page.count - paths.count; sh.seen += page.count
                progress(sh.seen, max(total, sh.seen))
                return !cancelled()
            }
        }
        if !cancelled() { sh.report.removed = store.removeTracks(under: profile.kind.scheme + profile.id, keeping: sh.paths) }
        return sh.report
    }
}
