import Foundation

// Discogs: which pressings of an album exist, and what each release says about itself. API: https://www.discogs.com/developers
// Uses the user's own personal access token, at most one request per second (the limit is 60 a minute). Answers are kept in memory
// only, and nothing is written to any file or tag.

struct DiscogsPressing: Equatable, Sendable, Identifiable {
    var id: Int
    var title: String
    var year: String
    var country: String
    var label: String
    var catalogNumber: String
    var format: String
}

struct DiscogsRelease: Equatable, Sendable {
    struct Label: Equatable, Sendable { var name: String; var catalogNumber: String }
    struct Credit: Equatable, Sendable { var name: String; var role: String; var tracks: String }
    struct Identifier: Equatable, Sendable { var type: String; var value: String; var note: String }
    var id: Int
    var title: String
    var labels: [Label]
    var country: String
    var year: Int?
    var released: String
    var formats: [String]
    var notes: String
    var credits: [Credit]
    var identifiers: [Identifier]
}

enum DiscogsError: LocalizedError {
    case badToken
    case busy
    case http(Int)
    case badAnswer
    var errorDescription: String? {
        switch self {
        case .badToken: return "Discogs did not accept the token."
        case .busy: return "Discogs is limiting requests. Wait a minute and try again."
        case .http(let s): return "Discogs answered HTTP \(s)."
        case .badAnswer: return "Discogs sent an answer that could not be read."
        }
    }
}

enum DiscogsParser {
    /// "Artist (2)" is how Discogs tells namesakes apart.
    static func name(_ s: String) -> String { s.replacingOccurrences(of: #" \(\d+\)$"#, with: "", options: .regularExpression) }

    /// Notes use a small markup: [a=Name], [l=Label], [url=…]text[/url], [b], [i]. Keep the words.
    static func plain(_ s: String) -> String {
        var t = String(s.prefix(6000))
        t = t.replacingOccurrences(of: #"\[(?:a|l|m|r)=([^\]]*)\]"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\[/?(?:b|i|u|url)(?:=[^\]]*)?\]"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\[[almr]\d+\]"#, with: "", options: .regularExpression)
        return t.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func format(_ f: JSONObject) -> String {
        var parts = f.strs("descriptions")
        if let t = f.str("text"), !t.isEmpty { parts.append(t) }
        let qty = f.str("qty").flatMap { Int($0) } ?? 1
        let head = (qty > 1 ? "\(qty) × " : "") + (f.str("name") ?? "")
        return parts.isEmpty ? head : head + ", " + parts.joined(separator: ", ")
    }

    static func search(_ d: Data) throws -> [DiscogsPressing] {
        guard let j = try? parseJSON(d) else { throw DiscogsError.badAnswer }
        return j.arr("results").prefix(100).compactMap { r in
            guard let id = r.num("id").flatMap({ MediaServerWire.int($0) }) else { return nil }
            let year = r.str("year") ?? r.num("year").flatMap({ MediaServerWire.int($0) }).map({ String($0) }) ?? ""
            return DiscogsPressing(id: id, title: r.str("title") ?? "", year: year, country: r.str("country") ?? "", label: r.strs("label").first ?? "",
                                   catalogNumber: r.str("catno") ?? "", format: r.strs("format").joined(separator: ", "))
        }
    }

    static func release(_ d: Data) throws -> DiscogsRelease {
        guard let j = try? parseJSON(d), let id = j.num("id").flatMap({ MediaServerWire.int($0) }) else { throw DiscogsError.badAnswer }
        let labels = j.arr("labels").prefix(20).map { DiscogsRelease.Label(name: name($0.str("name") ?? ""), catalogNumber: $0.str("catno") ?? "") }
        let credits = j.arr("extraartists").prefix(200).map { DiscogsRelease.Credit(name: name($0.str("name") ?? ""), role: $0.str("role") ?? "", tracks: $0.str("tracks") ?? "") }
        let identifiers = j.arr("identifiers").prefix(60).map { DiscogsRelease.Identifier(type: $0.str("type") ?? "", value: $0.str("value") ?? "", note: $0.str("description") ?? "") }
        let year = j.num("year").flatMap { MediaServerWire.int($0) }
        return DiscogsRelease(id: id, title: j.str("title") ?? "", labels: Array(labels), country: j.str("country") ?? "", year: year == 0 ? nil : year,
                              released: j.str("released") ?? "", formats: j.arr("formats").prefix(10).map(format), notes: plain(j.str("notes") ?? ""),
                              credits: Array(credits), identifiers: Array(identifiers))
    }
}

final class DiscogsClient: @unchecked Sendable {
    static let base = "https://api.discogs.com"
    static let userAgent = "Aureon/0.6 +https://github.com/retrohog/Aureon"
    static let tokenAccount = "discogs.token"
    /// One limiter for the whole app, however many clients are made.
    private static let limiter = RateLimiter(interval: 1.05)

    private let token: String
    private let http: HTTPClient
    var retryDelay: TimeInterval = 20

    init(token: String, http: HTTPClient = URLSessionClient()) {
        self.token = token.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        self.http = http
    }

    func request(_ path: String, _ items: [URLQueryItem] = []) throws -> URLRequest {
        guard var c = URLComponents(string: Self.base + path) else { throw DiscogsError.badAnswer }
        if !items.isEmpty {
            c.queryItems = items
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let u = c.url else { throw DiscogsError.badAnswer }
        var r = URLRequest(url: u)
        r.timeoutInterval = 30
        r.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("Discogs token=\(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        return r
    }

    private func get(_ path: String, _ items: [URLQueryItem] = []) async throws -> Data {
        let req = try request(path, items)
        for attempt in 0..<2 {
            await Self.limiter.wait()
            let (d, status) = try await http.send(req)
            if status == 200 {
                guard d.count <= 8 << 20 else { throw DiscogsError.badAnswer }
                return d
            }
            if status == 401 || status == 403 { throw DiscogsError.badToken }
            if status == 429 {
                if attempt == 0 { try await Task.sleep(nanoseconds: UInt64(retryDelay * 1_000_000_000)); continue }
                throw DiscogsError.busy
            }
            throw DiscogsError.http(status)
        }
        throw DiscogsError.busy
    }

    func pressings(artist: String, album: String) async throws -> [DiscogsPressing] {
        var q = [URLQueryItem(name: "type", value: "release"), URLQueryItem(name: "release_title", value: album), URLQueryItem(name: "per_page", value: "50")]
        if !artist.isEmpty { q.append(URLQueryItem(name: "artist", value: artist)) }
        return try DiscogsParser.search(try await get("/database/search", q))
    }

    func release(id: Int) async throws -> DiscogsRelease {
        try DiscogsParser.release(try await get("/releases/\(id)"))
    }
}
