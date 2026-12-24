import Foundation
import Combine

// Smart playlists: a saved search (the language in LibraryQuery) with an order and a limit, filled from the library each time it is opened.

enum SmartSort: String, Codable, CaseIterable, Sendable {
    case album, title, artist, addedNewest, yearNewest, yearOldest, mostPlayed, recentlyPlayed, random

    var label: String {
        switch self {
        case .album: "Album"
        case .title: "Title"
        case .artist: "Artist"
        case .addedNewest: "Recently added"
        case .yearNewest: "Year, newest first"
        case .yearOldest: "Year, oldest first"
        case .mostPlayed: "Most played"
        case .recentlyPlayed: "Recently played"
        case .random: "Random"
        }
    }
}

struct SmartPlaylist: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name = ""
    var query = ""
    var sort: SmartSort = .album
    /// 0 keeps every match.
    var limit = 0

    init(id: UUID = UUID(), name: String = "", query: String = "", sort: SmartSort = .album, limit: Int = 0) {
        self.id = id; self.name = name; self.query = query; self.sort = sort; self.limit = limit
    }

    /// An order added by a later version falls back to album order instead of losing the whole list.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        query = try c.decode(String.self, forKey: .query)
        sort = (try? c.decode(SmartSort.self, forKey: .sort)) ?? .album
        limit = max(0, (try? c.decode(Int.self, forKey: .limit)) ?? 0)
    }

    /// The parsed rule, or a sentence that says what is wrong with it.
    static func check(_ text: String) -> (query: LibraryQuery?, problem: String?) {
        if text.trimmingCharacters(in: .whitespaces).isEmpty { return (nil, "Type a rule, for example genre:jazz year:1955..1965") }
        do { return (try LibraryQuery(parsing: text), nil) }
        catch let e as QueryError { return (nil, "\(e.message) (at character \(e.position + 1))") }
        catch { return (nil, "This rule could not be read") }
    }

    /// Orders the matches and applies the limit.
    static func arrange(_ tracks: [TrackDTO], sort: SmartSort, limit: Int) -> [TrackDTO] {
        func name(_ a: String, _ b: String) -> ComparisonResult { a.localizedStandardCompare(b) }
        func inAlbum(_ a: TrackDTO, _ b: TrackDTO) -> Bool {
            let album = name(a.releaseTitle ?? "", b.releaseTitle ?? "")
            if album != .orderedSame { return album == .orderedAscending }
            let x = (a.discNumber ?? 1, a.trackNumber ?? 0, a.path), y = (b.discNumber ?? 1, b.trackNumber ?? 0, b.path)
            return x < y
        }
        /// Larger first; equal values stay in album order.
        func ranked(_ key: (TrackDTO) -> Double) -> [TrackDTO] {
            tracks.sorted { a, b in
                let x = key(a), y = key(b)
                return x == y ? inAlbum(a, b) : x > y
            }
        }
        let out: [TrackDTO]
        switch sort {
        case .album: out = tracks.sorted(by: inAlbum)
        case .title: out = tracks.sorted { a, b in let r = name(a.title, b.title); return r == .orderedSame ? inAlbum(a, b) : r == .orderedAscending }
        case .artist: out = tracks.sorted { a, b in let r = name(a.artistLine, b.artistLine); return r == .orderedSame ? inAlbum(a, b) : r == .orderedAscending }
        case .addedNewest: out = ranked { $0.addedAt ?? 0 }
        case .yearNewest: out = ranked { Double($0.year ?? Int.min) }
        case .yearOldest: out = ranked { -Double($0.year ?? Int.max) }
        case .mostPlayed: out = ranked { Double($0.playCount ?? 0) }
        case .recentlyPlayed: out = ranked { $0.lastPlayedAt ?? 0 }
        case .random: out = tracks.shuffled()
        }
        return limit > 0 ? Array(out.prefix(limit)) : out
    }

    /// The songs as they are now. Runs a database query: call off the main thread.
    func tracks(in store: LibraryStore) -> [TrackDTO] {
        guard let q = Self.check(query).query else { return [] }
        return Self.arrange(store.tracks(matching: q, limit: 0), sort: sort, limit: limit)
    }

    static func encode(_ list: [SmartPlaylist]) -> Data? { try? JSONEncoder().encode(list) }
    static func decode(_ data: Data?) -> [SmartPlaylist] { data.flatMap { try? JSONDecoder().decode([SmartPlaylist].self, from: $0) } ?? [] }
}

/// The saved rules and which one is open.
@MainActor
final class SmartPlaylistStore: ObservableObject {
    static let shared = SmartPlaylistStore()
    static let key = "aureon.smartPlaylists"

    @Published private(set) var list: [SmartPlaylist]
    @Published var openID: UUID?
    private let persists: Bool

    var opened: SmartPlaylist? { list.first { $0.id == openID } }

    init() {
        let env = ProcessInfo.processInfo.environment
        persists = env["AUREON_TESTING"] == nil && env["AUREON_SNAPSHOT"] == nil
        list = persists ? SmartPlaylist.decode(UserDefaults.standard.data(forKey: Self.key)) : []
    }

    /// Adds the rule, or replaces the one with the same id.
    func save(_ p: SmartPlaylist) {
        if let i = list.firstIndex(where: { $0.id == p.id }) { list[i] = p } else { list.append(p) }
        write()
    }

    func delete(_ id: UUID) {
        list.removeAll { $0.id == id }
        if openID == id { openID = nil }
        write()
    }

    private func write() {
        if persists, let data = SmartPlaylist.encode(list) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
