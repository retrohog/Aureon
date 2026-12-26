import SwiftUI
import Combine
import Security
import SlskCore

// The Soulseek user-interface layer. The client (SlskCore) lives on its own queues and publishes a snapshot four times a second; this model turns that
// into what the pages draw, off the main thread where it is more than a copy. The player never calls into any of it.

/// One line of the folder view: the files one user offers from one folder.
struct SlskRow: Identifiable, Equatable {
    var id: String { user + "|" + folder }
    var user: String
    var folder: String
    var files: [SlskFileResult]
    var freeSlot: Bool
    var queueLength: Int
    var speed: Int
    var bytes: UInt64 { files.reduce(0) { $0 + $1.size } }
    /// "FLAC 24-bit 96 kHz" for the most common format in the folder.
    var format: String {
        guard let f = files.first(where: { $0.isLossless }) ?? files.first else { return "" }
        return SlskAudio.format(f)
    }
    /// The heading: the song when there is only one, else "Artist · Album".
    var title: String {
        if files.count == 1, let f = files.first { return SlskAudio.displayName(f) }
        let place = SlskAudio.place(folder)
        return place.isEmpty ? files.first?.name ?? "" : place
    }
}

/// One line of the song view: one file from one user.
struct SlskSong: Identifiable, Equatable {
    let id: String
    var user: String
    var file: SlskFileResult
    var name: String
    var place: String
    var freeSlot: Bool
    var queueLength: Int
    var speed: Int
}

enum SlskView: String, CaseIterable, Identifiable {
    case songs = "Songs", folders = "Folders"
    var id: String { rawValue }
}

enum SlskSort: String, CaseIterable, Identifiable {
    case best = "Best match", name = "Song name", size = "Size", quality = "Quality", length = "Length", speed = "Speed", queue = "Shortest queue"
    var id: String { rawValue }
    /// Whether the usual order of this choice counts upwards.
    var ascending: Bool { self == .name || self == .queue }
}

enum SlskFormatFilter: String, CaseIterable, Identifiable {
    case all = "Any", flac = "FLAC", pcm = "ALAC/WAV/AIFF", dsd = "DSD", mp3 = "MP3", other = "Other"
    var id: String { rawValue }
    func matches(_ f: SlskFileResult) -> Bool {
        if self == .all { return true }
        return SlskAudio.isAudio(f) && SlskFormatFilter.kind(f) == self
    }
    private static func kind(_ f: SlskFileResult) -> SlskFormatFilter {
        switch f.ext.lowercased() {
        case "flac": return .flac
        case "alac", "wav", "aiff", "aif": return .pcm
        case "m4a": return f.bitDepth == nil ? .other : .pcm     // a bit depth means Apple Lossless
        case "dsf", "dff": return .dsd
        case "mp3": return .mp3
        default: return .other
        }
    }
}

enum SlskSizeFilter: String, CaseIterable, Identifiable {
    case all = "Any", small = "Under 10 MB", medium = "10–50 MB", large = "50–200 MB", huge = "Over 200 MB"
    var id: String { rawValue }
    func matches(_ size: UInt64) -> Bool {
        let mb: UInt64 = 1_048_576
        switch self {
        case .all: return true
        case .small: return size < 10 * mb
        case .medium: return size >= 10 * mb && size < 50 * mb
        case .large: return size >= 50 * mb && size <= 200 * mb
        case .huge: return size > 200 * mb
        }
    }
}

struct SlskFilters: Equatable {
    var losslessOnly = false
    var minBitrate = 0
    var freeSlotsOnly = false
    var minBitDepth = 0
    var format = SlskFormatFilter.all
    var size = SlskSizeFilter.all

    func allows(_ f: SlskFileResult) -> Bool {
        if losslessOnly && !f.isLossless { return false }
        if minBitrate > 0, !f.isLossless, (f.bitrate ?? 0) < minBitrate { return false }
        if minBitDepth > 0, (f.bitDepth ?? 0) < minBitDepth { return false }
        return format.matches(f) && size.matches(f.size)
    }
}

/// What a file name and its figures say about a song.
enum SlskAudio {
    /// Lossy formats; the lossless ones are those of `SlskFileResult.isLossless`.
    static let lossy: Set<String> = ["mp3", "m4a", "aac", "ogg", "opus", "wma"]
    static func isAudio(_ f: SlskFileResult) -> Bool { f.isLossless || lossy.contains(f.ext.lowercased()) }

    static func fileName(_ path: String) -> String {
        guard let i = path.lastIndex(where: { $0 == "\\" || $0 == "/" }) else { return path }
        return String(path[path.index(after: i)...])
    }

    /// Some users send no extension field: take it from the name.
    static func filled(_ f: SlskFileResult) -> SlskFileResult {
        guard f.ext.isEmpty, let dot = f.path.lastIndex(of: ".") else { return f }
        var g = f; g.ext = String(f.path[f.path.index(after: dot)...]).lowercased()
        return g
    }

    // "1-03 ", "01 ", "01. ", "01 - ", "7. ", "7 - "; never "99 Problems", "24K Magic" or "1979"
    private static let trackNumber = try? NSRegularExpression(pattern: #"^(?:\d{1,2}-\d{2}(?!\d)|0\d{0,2}(?!\d)|\d{1,3}(?=\.|\s+-\s))(?:\s*[-_]\s*|\s*\.(?!\d)\s*|\s+)"#)

    /// The file name without its extension and leading track number.
    static func songName(_ file: String) -> String {
        var stem = file[...]
        if let dot = file.lastIndex(of: "."), dot != file.startIndex {
            let tail = file[file.index(after: dot)...]
            if (1...5).contains(tail.count), tail.allSatisfy({ $0.isLetter || $0.isNumber }) { stem = file[..<dot] }
        }
        let name = stem.trimmingCharacters(in: .whitespaces)
        guard let re = trackNumber, let m = re.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)), let r = Range(m.range, in: name) else { return name }
        let rest = name[r.upperBound...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? name : rest
    }

    /// Songs are named cleanly; other files (covers, notes) keep their full name.
    static func displayName(_ f: SlskFileResult) -> String { isAudio(filled(f)) ? songName(f.name) : f.name }

    /// The last two folders: "Artist · Album".
    static func place(_ folder: String) -> String { folder.split(separator: "\\").suffix(2).joined(separator: " · ") }

    static func format(_ f: SlskFileResult) -> String {
        var parts = [f.ext.uppercased()]
        if let b = f.bitDepth { parts.append("\(b)-bit") }
        if let r = f.sampleRate { parts.append(String(format: r % 1000 == 0 ? "%.0f kHz" : "%.1f kHz", Double(r) / 1000)) }
        if f.bitDepth == nil, let br = f.bitrate { parts.append("\(br) kbps") }
        return parts.joined(separator: " ")
    }

    static func length(_ seconds: Int?) -> String {
        guard let s = seconds, s > 0 else { return "" }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Lossless above lossy, then bit depth and sample rate, or bitrate.
    static func quality(_ f: SlskFileResult) -> Int {
        guard f.isLossless else { return f.bitrate ?? 0 }
        let dsd = f.ext.lowercased() == "dsf" || f.ext.lowercased() == "dff"
        return 10_000_000_000 + (dsd ? 24 : f.bitDepth ?? 16) * 10_000_000 + (f.sampleRate ?? 44_100)
    }
}

/// One line's sort values, worked out once. Bigger numbers come first, text runs A to Z, and `tie` keeps equal lines still.
private struct SlskSortKey {
    var a = 0, b = 0, c = 0, d = 0
    var text = ""
    var tie: String
    var unknown = false      // nothing to sort by: last in either direction

    static func before(_ x: SlskSortKey, _ y: SlskSortKey, reversed: Bool) -> Bool {
        if x.unknown != y.unknown { return y.unknown }
        if x.a != y.a { return (x.a > y.a) != reversed }
        if x.b != y.b { return (x.b > y.b) != reversed }
        if x.c != y.c { return (x.c > y.c) != reversed }
        if x.d != y.d { return (x.d > y.d) != reversed }
        if x.text != y.text { return (x.text < y.text) != reversed }
        return x.tie < y.tie
    }

    /// The positions of `keys` in sorted order.
    static func order(_ keys: [SlskSortKey], reversed: Bool) -> [Int] {
        Array(keys.indices).sorted { before(keys[$0], keys[$1], reversed: reversed) }
    }
}

enum SlskRows {
    /// The first `limit` files the filters let through, in the order they arrived, cut into one batch per "Load 100 more" (`marks`: where each began).
    /// The folder view never cuts a folder in one answer short, so it may count a few files over.
    static func batches(_ responses: [SlskSearchResponse], filters: SlskFilters, songsOnly: Bool, marks: [Int], limit: Int) -> (batches: [[SlskSearchResponse]], count: Int) {
        var out: [[SlskSearchResponse]] = [[]]
        var seen = Set<String>()
        var count = 0, rest = marks[...]
        for r in responses {
            if count >= limit { break }
            if filters.freeSlotsOnly && !r.freeSlot { continue }
            var part = r; part.files = []
            var folders = Set<String>()
            for raw in r.files {
                let f = SlskAudio.filled(raw)
                if count >= limit && (songsOnly || !folders.contains(f.folder)) { continue }
                if (songsOnly && !SlskAudio.isAudio(f)) || !filters.allows(f) || !seen.insert(r.user + "|" + f.path).inserted { continue }
                while let m = rest.first, count >= m {
                    if !part.files.isEmpty { out[out.count - 1].append(part); part.files = [] }
                    out.append([]); rest = rest.dropFirst()
                }
                part.files.append(f); count += 1
                if !songsOnly { folders.insert(f.folder) }
            }
            if !part.files.isEmpty { out[out.count - 1].append(part) }
        }
        return (out, count)
    }

    /// Batches of folder rows one after the other; a folder that got more files later stays where it was.
    static func joined(_ batches: [[SlskRow]]) -> [SlskRow] {
        var out: [SlskRow] = [], index: [String: Int] = [:]
        for row in batches.joined() {
            if let i = index[row.id] { out[i].files += row.files }
            else { index[row.id] = out.count; out.append(row) }
        }
        return out
    }

    /// Groups responses by user and folder, applies the filters and sorts. Capped, so a huge search stays light.
    static func build(_ responses: [SlskSearchResponse], filters: SlskFilters, cap: Int = 5000, sort: SlskSort = .best, reversed: Bool = false) -> [SlskRow] {
        var rows: [SlskRow] = []
        // one row per user and folder, however many answers the user sent, so every row has its own identity
        var index: [String: Int] = [:]
        var seen = Set<String>()
        for r in responses {
            if Task.isCancelled { return [] }
            if filters.freeSlotsOnly && !r.freeSlot { continue }
            for raw in r.files {
                let f = SlskAudio.filled(raw)
                if !filters.allows(f) || !seen.insert(r.user + "|" + f.path).inserted { continue }
                let folder = f.folder
                let key = r.user + "|" + folder
                if let i = index[key] {
                    rows[i].files.append(f)
                    if r.freeSlot { rows[i].freeSlot = true }
                } else {
                    index[key] = rows.count
                    rows.append(SlskRow(user: r.user, folder: folder, files: [f], freeSlot: r.freeSlot, queueLength: Int(r.queueLength), speed: Int(r.speed)))
                }
            }
        }
        let keys = rows.map { key(for: $0, sort: sort) }
        return SlskSortKey.order(keys, reversed: reversed).prefix(cap).map { i -> SlskRow in
            var row = rows[i]; row.files.sort { $0.path < $1.path }
            return row
        }
    }

    /// One line per audio file. The same user and path is listed once; different users are never merged.
    static func songs(_ responses: [SlskSearchResponse], filters: SlskFilters, query: String = "", sort: SlskSort = .best, reversed: Bool = false, cap: Int = 5000) -> [SlskSong] {
        let words = query.lowercased().split(separator: " ").map(String.init).filter { !$0.hasPrefix("-") }
        var found: [(response: Int, file: SlskFileResult)] = []
        var keys: [SlskSortKey] = []
        var seen = Set<String>()
        for (n, r) in responses.enumerated() {
            if Task.isCancelled { return [] }
            if filters.freeSlotsOnly && !r.freeSlot { continue }
            for raw in r.files {
                let f = SlskAudio.filled(raw)
                if !SlskAudio.isAudio(f) || !filters.allows(f) { continue }
                let id = r.user + "|" + f.path
                if !seen.insert(id).inserted { continue }
                found.append((n, f))
                keys.append(key(for: f, from: r, id: id, words: words, sort: sort))
            }
        }
        return SlskSortKey.order(keys, reversed: reversed).prefix(cap).map { i -> SlskSong in
            let r = responses[found[i].response], f = found[i].file
            return SlskSong(id: keys[i].tie, user: r.user, file: f, name: SlskAudio.songName(SlskAudio.fileName(f.path)), place: SlskAudio.place(f.folder), freeSlot: r.freeSlot, queueLength: Int(r.queueLength), speed: Int(r.speed))
        }
    }

    private static func key(for f: SlskFileResult, from r: SlskSearchResponse, id: String, words: [String], sort: SlskSort) -> SlskSortKey {
        var k = SlskSortKey(tie: id)
        switch sort {
        case .best:
            let name = words.isEmpty ? "" : SlskAudio.fileName(f.path).lowercased()
            k.a = readiness(free: r.freeSlot, speed: Int(r.speed))
            k.b = words.reduce(0) { $0 + (name.contains($1) ? 1 : 0) }      // a word may be the artist, which is in the folder
            k.c = SlskAudio.quality(f)
            k.d = Int(r.speed)
        case .name: k.text = SlskAudio.songName(SlskAudio.fileName(f.path)).lowercased()
        case .size: k.a = Int(clamping: f.size)
        case .quality: k.a = SlskAudio.quality(f)
        case .length: k.a = f.duration ?? 0; k.unknown = f.duration == nil
        case .speed: k.a = Int(r.speed)
        case .queue: k.a = r.freeSlot ? 1 : 0; k.b = -Int(r.queueLength)
        }
        return k
    }

    /// Free slots first, and among them people who usually send at 250 KB/s or more: a better file is no use at a crawl.
    private static func readiness(free: Bool, speed: Int) -> Int { (free ? 2 : 0) + (speed >= 256_000 ? 1 : 0) }

    private static func key(for row: SlskRow, sort: SlskSort) -> SlskSortKey {
        var k = SlskSortKey(tie: row.id)
        switch sort {
        case .best: k.a = readiness(free: row.freeSlot, speed: row.speed); k.b = row.files.count; k.c = row.speed
        case .name: k.text = row.title.lowercased()
        case .size: k.a = Int(clamping: row.bytes)
        case .quality: k.a = row.files.map(SlskAudio.quality).max() ?? 0
        case .length: k.a = row.files.reduce(0) { $0 + ($1.duration ?? 0) }; k.unknown = k.a == 0
        case .speed: k.a = row.speed
        case .queue: k.a = row.freeSlot ? 1 : 0; k.b = -row.queueLength
        }
        return k
    }
}

/// The password lives in the keychain, never in the preferences.
enum SlskKeychain {
    static let service = "Aureon Soulseek"
    static func password(for user: String) -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: user, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    static func set(_ password: String, for user: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: user]
        SecItemDelete(base as CFDictionary)
        guard !password.isEmpty else { return }
        var add = base; add[kSecValueData as String] = Data(password.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

@MainActor
final class SoulseekModel: ObservableObject {
    static let shared = SoulseekModel()
    /// A snapshot or a self-test is running.
    nonisolated static let sandboxed = ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil || ProcessInfo.processInfo.arguments.contains("selftest")
    /// Snapshots and tests keep their own throw-away preferences, so a picture never reads or changes the real settings.
    private let d: UserDefaults = SoulseekModel.sandboxed ? (UserDefaults(suiteName: "aureon.snapshot.soulseek") ?? .standard) : .standard

    // settings (the switch is off until the listener turns it on)
    @Published var enabled: Bool { didSet { d.set(enabled, forKey: "aureon.slsk.enabled"); if !enabled { disconnect(); pressedDisconnect = false } } }
    @Published var username: String { didSet { d.set(username, forKey: "aureon.slsk.user") } }
    @Published var sharing: Bool { didSet { d.set(sharing, forKey: "aureon.slsk.sharing"); client?.setSharing(sharing); if sharing { scheduleShareRebuild() } } }
    @Published var sharedFolders: [String] { didSet { d.set(sharedFolders, forKey: "aureon.slsk.shared"); scheduleShareRebuild() } }
    @Published var addToLibrary: Bool { didSet { d.set(addToLibrary, forKey: "aureon.slsk.addToLibrary") } }
    @Published var pauseWhileHiRes: Bool { didSet { d.set(pauseWhileHiRes, forKey: "aureon.slsk.pauseHiRes") } }
    @Published var connectAtLaunch: Bool { didSet { d.set(connectAtLaunch, forKey: "aureon.slsk.launch") } }
    @Published var uploadLimitKB: Int { didSet { d.set(uploadLimitKB, forKey: "aureon.slsk.uploadKB"); client?.config.uploadLimit = uploadLimitKB * 1024 } }
    /// Ask the router to open the listening port while connected.
    @Published var openRouterPort: Bool { didSet { d.set(openRouterPort, forKey: "aureon.slsk.mapPort"); client?.config.mapPort = openRouterPort } }
    @Published var firstRunDone: Bool { didSet { d.set(firstRunDone, forKey: "aureon.slsk.firstRun") } }

    // what the pages draw
    @Published private(set) var snapshot = SlskSnapshot()
    @Published private(set) var rows: [SlskRow] = []
    @Published private(set) var songs: [SlskSong] = []
    @Published var filters = SlskFilters() { didSet { regroup() } }
    @Published var view: SlskView { didSet { d.set(view.rawValue, forKey: "aureon.slsk.view"); regroup() } }
    @Published var sort: SlskSort { didSet { d.set(sort.rawValue, forKey: "aureon.slsk.sort"); regroup() } }
    @Published var sortReversed: Bool { didSet { d.set(sortReversed, forKey: "aureon.slsk.sortReversed"); regroup() } }
    @Published var query = ""
    /// The result groups that are open (kept here so a rebuilt list keeps them open, and so a test can open them).
    @Published var expanded: Set<String> = []
    /// How many files of an open group the page draws (more on request).
    @Published var shownFiles: [String: Int] = [:]
    static let step = 100, fileStep = 25
    /// How many files the lists show.
    @Published private(set) var shownCount = 0
    private var limit = SoulseekModel.step
    /// The count at each "Load 100 more", so what it brings goes below what was there.
    private var marks: [Int] = []
    private var stopped = false
    /// The number of the latest search sent, and of the one that started the list on show.
    private var searchID = 0, freshID = 0
    @Published var panelOpen = false
    @Published var page: SoulseekPageID = .search
    @Published var browseUser = ""
    @Published var log: [SlskLogLine] = []
    @Published var lastError: String?
    /// A short confirmation shown under the search field ("Added 4 files to Transfers.").
    @Published var notice: String?
    @Published private(set) var inLibrary: Set<String> = []

    private(set) var client: SlskClient?
    private var store: SlskStore?
    private var rowTask: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var shareTask: Task<Void, Never>?
    private var lastResults = -1
    /// The words of the search whose results are shown (the field may hold something newer).
    private var searched = ""
    private var pressedDisconnect = false
    private weak var libraryRef: LibraryModel?
    private var importTimer: Timer?
    private var protectTimer: Timer?
    private weak var playerRef: PlayerModel?

    var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Aureon Soulseek", isDirectory: true) }
    var downloadsFolder: URL { folder.appendingPathComponent("Downloads", isDirectory: true) }
    var incompleteFolder: URL { folder.appendingPathComponent(".incomplete", isDirectory: true) }

    init() {
        enabled = d.bool(forKey: "aureon.slsk.enabled")
        username = d.string(forKey: "aureon.slsk.user") ?? ""
        sharing = d.bool(forKey: "aureon.slsk.sharing")
        sharedFolders = d.stringArray(forKey: "aureon.slsk.shared") ?? []
        addToLibrary = d.object(forKey: "aureon.slsk.addToLibrary") as? Bool ?? true
        pauseWhileHiRes = d.object(forKey: "aureon.slsk.pauseHiRes") as? Bool ?? true
        connectAtLaunch = d.bool(forKey: "aureon.slsk.launch")
        uploadLimitKB = d.object(forKey: "aureon.slsk.uploadKB") as? Int ?? 0
        openRouterPort = d.object(forKey: "aureon.slsk.mapPort") as? Bool ?? true
        view = SlskView(rawValue: d.string(forKey: "aureon.slsk.view") ?? "") ?? .songs
        sort = SlskSort(rawValue: d.string(forKey: "aureon.slsk.sort") ?? "") ?? .best
        sortReversed = d.bool(forKey: "aureon.slsk.sortReversed")
        firstRunDone = d.bool(forKey: "aureon.slsk.firstRun")
    }

    var state: SlskLinkState { snapshot.state }
    var isConnected: Bool { snapshot.state.isOnline }
    var badge: Int { snapshot.activeCount }
    var hasAttention: Bool { (snapshot.downloads + snapshot.uploads).contains { if case .needsAttention = $0.state { return $0.state != .needsAttention("Cancelled") }; return false } }

    /// A large made-up result set for the performance test: `users` people, each with `folders` folders of `files` songs.
    func loadSynthetic(users: Int, folders: Int, files: Int) {
        enabled = true; username = "listener"
        var s = SlskSnapshot(); s.state = .online("Welcome"); s.listenPort = 2234
        var responses: [SlskSearchResponse] = []
        for u in 0..<users {
            var fs: [SlskFileResult] = []
            for f in 0..<folders { for i in 0..<files {
                fs.append(SlskFileResult(path: "Music\\Artist \(u % 40)\\Album \(f)\\\(String(format: "%02d", i)) Track \(i).flac", size: 31_000_000, ext: "flac", bitrate: nil, duration: 200, sampleRate: 44100, bitDepth: 16, vbr: false))
            } }
            responses.append(SlskSearchResponse(user: "user_\(u)", token: 1, files: fs, freeSlot: u % 3 == 0, speed: 1_000_000, queueLength: UInt32(u % 9)))
        }
        s.results = responses; s.resultCount = users * folders * files
        view = .folders; sort = .best; sortReversed = false      // the timing test opens folder groups
        snapshot = s; limit = .max; showAll(responses); expanded = []; page = .search
    }

    /// A made-up state for pictures (`AUREON_SLSK_FIXTURE`): invented users and files, never the network.
    func loadFixture() {
        enabled = true; username = "listener"
        var s = SlskSnapshot()
        s.state = .online("Welcome"); s.listenPort = 2234; s.resultCount = 14
        func f(_ n: String, _ ext: String, bits: Int?, rate: Int?, kbps: Int? = nil, mb: Double) -> SlskFileResult {
            SlskFileResult(path: "Music\\Synth Pop\\Night Drive\\" + n + "." + ext, size: UInt64(mb * 1_048_576), ext: ext, bitrate: kbps, duration: 240, sampleRate: rate, bitDepth: bits, vbr: false)
        }
        s.results = [
            SlskSearchResponse(user: "vinyl_room", token: 1, files: ["01 Neon Coast", "02 Midnight Run", "03 Glass Hours", "04 Afterglow"].map { f($0, "flac", bits: 24, rate: 96000, mb: 78) }, freeSlot: true, speed: 4_200_000, queueLength: 0),
            SlskSearchResponse(user: "quiet_harbor", token: 1, files: ["01 Neon Coast", "02 Midnight Run", "03 Glass Hours"].map { f($0, "flac", bits: 16, rate: 44100, mb: 31) }, freeSlot: true, speed: 2_800_000, queueLength: 0),
            SlskSearchResponse(user: "tape_loop", token: 1, files: ["01 Neon Coast", "02 Midnight Run", "03 Glass Hours", "04 Afterglow", "05 Slow Light"].map { f($0, "mp3", bits: nil, rate: nil, kbps: 320, mb: 9.4) }, freeSlot: false, speed: 900_000, queueLength: 6)
        ]
        func t(_ id: Int, _ n: String, _ p: Double, _ st: SlskTransferState, _ sp: Double) -> SlskTransferInfo {
            SlskTransferInfo(id: id, kind: .download, user: "vinyl_room", path: "Music\\Synth Pop\\Night Drive\\" + n + ".flac", size: 81_788_928, done: UInt64(p * 81_788_928), state: st, speed: sp, attempts: 1)
        }
        s.downloads = [t(1, "01 Neon Coast", 1, .finished, 0), t(2, "02 Midnight Run", 0.62, .transferring, 4_300_000), t(3, "03 Glass Hours", 0.18, .transferring, 3_100_000), t(4, "04 Afterglow", 0, .queued(place: 3), 0)]
        s.downSpeed = 7_400_000
        view = .songs; sort = .best; sortReversed = false
        query = "night drive"; searched = query
        snapshot = s; showAll(s.results); page = .search
    }

    /// Fills both lists at once, for the made-up states.
    private func showAll(_ responses: [SlskSearchResponse]) {
        rowTask?.cancel()
        rows = SlskRows.build(responses, filters: SlskFilters())
        songs = SlskRows.songs(responses, filters: SlskFilters(), query: searched)
        shownCount = view == .songs ? songs.count : rows.reduce(0) { $0 + $1.files.count }
    }

    /// Called once with the models the page works with. Connects at launch when the listener asked for it.
    func attach(player: PlayerModel) {
        playerRef = player; libraryRef = player.library
        if ProcessInfo.processInfo.environment["AUREON_SLSK_FIXTURE"] != nil { loadFixture(); return }
        PlaylistFillModel.shared.start(player)
        if enabled, connectAtLaunch, !username.isEmpty { connect() }
        protectTimer?.invalidate()
        protectTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.protectPlayback() } }
    }

    // MARK: connection

    func connect(password: String? = nil) {
        guard enabled, !username.isEmpty else { lastError = "Enter a username first"; return }
        if let password { SlskKeychain.set(password, for: username) }
        let pw = password ?? SlskKeychain.password(for: username)
        guard !pw.isEmpty else { lastError = "Enter your password"; return }
        lastError = nil
        pressedDisconnect = false
        let c = ensureClient()
        c.config.username = username; c.config.password = pw
        c.connect()
    }

    /// Signs in with the saved password when the page opens, unless the listener disconnected.
    func connectIfReady() {
        let env = ProcessInfo.processInfo.environment
        if Self.sandboxed || env["AUREON_TESTING"] != nil || env["AUREON_SLSK_FIXTURE"] != nil { return }
        guard enabled, !username.isEmpty, state == .offline, !pressedDisconnect else { return }
        if !SlskKeychain.password(for: username).isEmpty { connect() }
    }

    func disconnect() { pressedDisconnect = true; stopped = true; marks = []; client?.disconnect(); client?.pauseAll(false) }

    /// The same port every time, picked once.
    private func listeningPort() -> UInt16 {
        let range = 50_000...59_999
        let saved = d.integer(forKey: "aureon.slsk.port")
        if range.contains(saved) { return UInt16(saved) }
        let picked = Int.random(in: range)
        d.set(picked, forKey: "aureon.slsk.port")
        return UInt16(picked)
    }

    private func ensureClient() -> SlskClient {
        if let client { return client }
        try? FileManager.default.createDirectory(at: downloadsFolder, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: incompleteFolder, withIntermediateDirectories: true)
        // the incomplete folder is hidden from Finder and never inside the library
        var u = incompleteFolder; var rv = URLResourceValues(); rv.isHidden = true; try? u.setResourceValues(rv)
        var cfg = SlskConfig(downloadsDir: downloadsFolder, incompleteDir: incompleteFolder)
        cfg.sharing = sharing; cfg.uploadLimit = uploadLimitKB * 1024
        cfg.listenPort = listeningPort(); cfg.mapPort = openRouterPort
        cfg.verifyFile = { url in
            // the file must be readable as audio before it is moved into place
            let probe = url.deletingPathExtension().lastPathComponent
            _ = probe
            return (try? FileHandle(forReadingFrom: url)).map { h in defer { try? h.close() }; return ((try? h.read(upToCount: 4))?.count ?? 0) == 4 } ?? false
        }
        let s = SlskStore(url: folder.appendingPathComponent("Soulseek.sqlite"))
        store = s; blocked = Set(s.bans())
        let c = SlskClient(config: cfg, store: s)
        use(c)
        c.onDownloaded = { [weak self] info, url in Task { @MainActor in self?.downloaded(info, url) } }
        c.startPublishing(); c.restoreQueue()
        return c
    }

    /// Also how the self tests hand in a client that talks to their own server.
    func use(_ c: SlskClient) {
        client = c
        c.onSnapshot = { [weak self] snap in Task { @MainActor in self?.take(snap) } }
    }

    private func take(_ snap: SlskSnapshot) {
        let results = snap.resultsVersion
        snapshot = snap
        keepRunning(snap.state.isOnline && snap.activeCount > 0)
        if results != lastResults { lastResults = results; rebuildRows() }
        if panelOpen || page == .log { log = Array((client?.log.all() ?? []).suffix(400)) }
        if snap.state.isOnline, sharing { scheduleShareRebuild(initial: true) }
    }

    /// Without this macOS slows the app down while its window is hidden and nothing plays, and transfers with it.
    private func keepRunning(_ on: Bool) {
        if on, activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Soulseek transfers") }
        else if !on, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    /// What has arrived for the list on show; a snapshot from before the latest new search holds another list.
    private var held: [SlskSearchResponse] { snapshot.searchID >= freshID ? snapshot.results : [] }

    /// A change of filter, view or order works on everything shown at once, so the batches no longer apply.
    private func regroup() { marks = []; rebuildRows() }

    private func rebuildRows() {
        rowTask?.cancel()
        let responses = held, f = filters, words = searched, order = sort, reversed = sortReversed
        let bySong = view == .songs, cuts = marks, most = limit
        rowTask = Task.detached(priority: .userInitiated) { [weak self] in
            let picked = SlskRows.batches(responses, filters: f, songsOnly: bySong, marks: cuts, limit: most)
            if bySong {
                let r = picked.batches.flatMap { SlskRows.songs($0, filters: f, query: words, sort: order, reversed: reversed) }
                await MainActor.run { if !Task.isCancelled { self?.songs = r; self?.show(picked.count) } }
            } else {
                let r = SlskRows.joined(picked.batches.map { SlskRows.build($0, filters: f, sort: order, reversed: reversed) })
                await MainActor.run { if !Task.isCancelled { self?.rows = r; self?.show(picked.count) } }
            }
        }
    }

    private func show(_ count: Int) {
        shownCount = count
        if count >= limit, snapshot.searching, snapshot.searchID == searchID { stopSearch() }
    }

    /// More answers are still wanted and may still come.
    var searching: Bool {
        isConnected && !stopped && !searched.isEmpty && shownCount < limit && (snapshot.searchID < searchID || snapshot.searching)
    }
    /// The last "Load 100 more" ended without anything new.
    var noMore: Bool { if let m = marks.last { return isConnected && !searching && shownCount <= m }; return false }
    var canLoadMore: Bool {
        !searched.isEmpty && !searching && !held.isEmpty && (isConnected || snapshot.resultCount > shownCount)
    }

    func stopSearch() { stopped = true; client?.stopSearch(id: searchID) }

    /// Shows the next 100: first what has already arrived, and asks the network again when that is not enough.
    func loadMore() {
        marks.append(shownCount); limit = shownCount + Self.step
        shownCount = SlskRows.batches(held, filters: filters, songsOnly: view == .songs, marks: [], limit: limit).count
        if shownCount < limit, isConnected {
            stopped = false; searchID += 1
            client?.search(searched, keep: true, id: searchID)
        }
        rebuildRows()
    }

    // MARK: actions

    /// Choosing the sort already in use turns it round.
    func choose(sort new: SlskSort) {
        if new == sort { sortReversed.toggle(); return }
        sortReversed = false; sort = new
    }

    func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        start(q)
    }
    private func start(_ q: String) {
        rowTask?.cancel()
        searched = q; lastResults = -1; rows = []; songs = []; expanded = []; shownFiles = [:]
        marks = []; limit = Self.step; shownCount = 0; stopped = false
        searchID += 1; freshID = searchID
        client?.search(q, id: searchID)
    }
    var canRefreshSearch: Bool { isConnected && !searched.isEmpty }
    /// Asks the network the same question again, from the start: who is online and free right now.
    func refreshSearch() { if canRefreshSearch { start(searched) } }
    /// Asks again for one download, or for everything that waits or failed, and looks for others who have the same files.
    func refreshDownloads(_ id: Int? = nil) {
        guard isConnected else { connectIfReady(); return }
        client?.refreshDownloads(id: id)
    }
    func download(_ files: [SlskFileResult], from user: String) {
        guard let client, isConnected else { lastError = "Not connected. Sign in on the Connection page first."; notice = nil; return }
        lastError = nil
        var added = 0, skipped = 0
        for f in files {
            if isInLibrary(f) { skipped += 1; continue }
            client.download(user: user, path: f.path, size: f.size); added += 1
        }
        notice = added == 0 ? "Already in your library." : "Added \(added) file\(added == 1 ? "" : "s") to Transfers" + (skipped > 0 ? " (\(skipped) already in your library)" : "") + "."
    }
    func pauseAll(_ on: Bool) { client?.pauseAll(on) }
    func cancel(_ id: Int) { client?.cancel(id: id) }
    /// Downloads that could still be cancelled (everything but the finished).
    var cancellableCount: Int { snapshot.downloads.filter { $0.state != .finished }.count }
    /// Set when Cancel all was asked and downloads are running: the top bar shows the question.
    @Published var confirmCancelAll = false
    func requestCancelAll() { if cancellableCount == 0 { return }; if snapshot.downloads.contains(where: { $0.state.isActive }) { confirmCancelAll = true } else { cancelAllNow() } }
    func cancelAllNow() { confirmCancelAll = false; PlaylistFillModel.shared.setOn(false); client?.cancelAllDownloads() }
    func retry(_ id: Int) { client?.retry(id: id) }
    func clearFinished() { client?.clearFinished() }
    func browse(_ user: String) { browseUser = user; page = .browse; client?.browse(user: user) }
    func message(_ user: String, _ text: String) { client?.sendPrivateMessage(to: user, text) }
    /// Kept in memory: every row asks, several times a second.
    @Published private var blocked: Set<String> = []
    func block(_ user: String, _ on: Bool) { guard let store else { return }; store.ban(user, on); if on { blocked.insert(user) } else { blocked.remove(user) } }
    func isBlocked(_ user: String) -> Bool { blocked.contains(user) }
    func addFriend(_ user: String) { store?.friend(user, true) }
    func wish(_ q: String) { store?.wish(q, true); objectWillChange.send() }
    var wishes: [String] { store?.wishes() ?? [] }
    func togglePanel() { panelOpen.toggle(); if panelOpen { log = Array((client?.log.all() ?? []).suffix(400)) } }
    func openTransfers() { panelOpen = false; page = .transfers; playerRef?.go(.tab(.soulseek)) }

    // MARK: library

    /// "Already in your library": a file with the same name and size as a song the library holds (checked against the titles it knows).
    func isInLibrary(_ f: SlskFileResult) -> Bool { inLibrary.contains(Self.key(f.name, f.size)) }
    nonisolated static func key(_ name: String, _ size: UInt64) -> String { name.lowercased() + "|" + String(size) }

    /// Builds the set of names and sizes the library already has, in the background.
    func refreshLibraryIndex() {
        guard let store = libraryRef?.store else { return }
        Task.detached(priority: .utility) {
            var set = Set<String>(); var off = 0
            while true {
                let page = store.allTracks(offset: off, limit: 2000)
                for t in page { if let s = t.fileSize { set.insert(Self.key((t.path as NSString).lastPathComponent, UInt64(s))) } }
                if page.count < 2000 || set.count > 400_000 { break }
                off += 2000
            }
            await MainActor.run { self.inLibrary = set }
        }
    }

    /// When the oldest file that is not in the library yet came in.
    private var importWaiting: Date?
    private func downloaded(_ info: SlskTransferInfo, _ url: URL) {
        // a song a playlist waits for goes in even when other downloads stay out
        let waited = PlaylistFillModel.shared.finished(info, url)
        guard addToLibrary || waited, let lib = libraryRef else { return }
        if importWaiting == nil { importWaiting = Date() }
        // an album goes in at once rather than song by song, but a place in someone's queue can take hours, so only moving files are waited for, and not for long
        importTimer?.invalidate()
        importTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in MainActor.assumeIsolated {
            guard let self else { return }
            let moving = self.snapshot.downloads.contains { $0.state == .transferring || $0.state == .connecting }
            if moving, Date().timeIntervalSince(self.importWaiting ?? Date()) < 120 { self.downloaded(info, url); return }
            self.importWaiting = nil
            let folder = self.downloadsFolder.path
            if !lib.folders.contains(folder) { lib.addFolder(self.downloadsFolder) } else { lib.rescan(folder) }
        } }
    }

    // MARK: sharing

    private func scheduleShareRebuild(initial: Bool = false) {
        guard sharing, let store = libraryRef?.store, client != nil else { return }
        if initial, shareTask != nil { return }
        shareTask?.cancel()
        let folders = sharedFolders
        shareTask = Task.detached(priority: .utility) { [weak self] in
            if !initial { try? await Task.sleep(nanoseconds: 30_000_000_000) }          // a change settles for 30 s before the list is rebuilt
            if Task.isCancelled { return }
            var files: [(String, UInt64)] = []; var off = 0
            while !folders.isEmpty {
                let page = store.allTracks(offset: off, limit: 2000)
                for t in page { files.append((t.path, UInt64(t.fileSize ?? 0))) }
                if page.count < 2000 { break }
                off += 2000
            }
            let shares = SlskShares.build(files: files, folders: folders)
            await MainActor.run { self?.client?.setShares(shares) }
        }
    }

    // MARK: playback protection

    /// Transfers wait when a high-resolution song from the network is about to run dry (Soulseek → Connection); uploads drop to one slot while music plays.
    private func protectPlayback() {
        guard let c = client, let m = playerRef else { return }
        let rate = m.status.info?.sampleRate ?? 0
        let streaming = m.isActive && m.focusItem?.remotePath != nil && rate > 48_000
        c.setPlaybackGuard(m.isActive)
        if pauseWhileHiRes && streaming && m.status.bufferedSeconds < 1.5 { c.pauseTransfers(for: 4) }
    }
}

enum SoulseekPageID: String, CaseIterable, Identifiable {
    case search = "Search", transfers = "Transfers", browse = "Browse", chat = "Chat", shares = "Shares", connection = "Connection", log = "Log"
    var id: String { rawValue }
}

enum SlskFormat {
    /// The server refuses a sign-in with a code; anything else is already in words.
    static func failure(_ reason: String) -> String {
        switch reason {
        case "INVALIDPASS": "Wrong password, or this name is already taken by someone else."
        case "INVALIDUSERNAME": "This name is not allowed. Try another one."
        default: reason
        }
    }
    static func bytes(_ n: UInt64) -> String {
        let mb = Double(n) / 1_048_576
        return mb >= 1024 ? String(format: "%.2f GB", mb / 1024) : (mb >= 1 ? String(format: "%.1f MB", mb) : String(format: "%.0f KB", Double(n) / 1024))
    }
    static func speed(_ bps: Double) -> String { bps >= 1_048_576 ? String(format: "%.1f MB/s", bps / 1_048_576) : String(format: "%.0f KB/s", bps / 1024) }
    static func state(_ s: SlskTransferState) -> String {
        switch s {
        case .waiting: "Waiting"; case .connecting: "Connecting"; case .queued(let p): p.map { "Queued, #\($0)" } ?? "Queued"
        case .transferring: "Downloading"; case .finished: "Finished"; case .paused: "Paused"
        case .needsAttention(let r): "Needs attention: \(r)"; case .retrying(let r): "Trying again: \(r)"
        }
    }
}
