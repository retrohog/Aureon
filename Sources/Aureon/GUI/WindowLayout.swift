import Foundation

// How the window is arranged: the sidebar, the top bar, the sections of Home, the player bar, the song columns and the corners. Saved as one record,
// apart from the look (`LookSettings`), so resetting the colours never moves the furniture. The defaults are the window as it was designed.

enum SidebarSize: String, CaseIterable, Identifiable, Codable {
    case wide, icons, hidden
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum CornerStyle: String, CaseIterable, Identifiable, Codable {
    case sharp, soft, round
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var factor: CGFloat { switch self { case .sharp: 0.35; case .soft: 1; case .round: 1.5 } }
}

/// The movable parts of Home. The shelves carry the ids the mix gives them.
enum HomeSection: String, CaseIterable, Identifiable, Codable {
    case quick, rotation, hires, new, because, mood, library, stations
    var id: String { rawValue }
    var title: String {
        switch self {
        case .quick: "Quick picks"; case .rotation: "Back in rotation"; case .hires: "Hi-Res you haven’t heard"; case .new: "New in your library"
        case .because: "Because you play…"; case .mood: "For the time of day"; case .library: "From your library"; case .stations: "Your stations"
        }
    }
}

enum SongColumn: String, CaseIterable, Identifiable, Codable {
    case cover, artist, album, year, genre, plays, added, size, like, quality, time
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cover: "Cover"; case .artist: "Artist"; case .album: "Album"; case .year: "Year"; case .genre: "Genre"; case .plays: "Plays"
        case .added: "Date added"; case .size: "File size"; case .like: "Heart"; case .quality: "Quality"; case .time: "Time"
        }
    }
    /// nil shares the room that is left with the title.
    var width: CGFloat? {
        switch self {
        case .cover: 32; case .artist, .album: nil; case .year: 44; case .genre: 100; case .plays: 48
        case .added: 88; case .size: 68; case .like: 24; case .quality: 150; case .time: 46
        }
    }
    var trailing: Bool { switch self { case .year, .plays, .added, .size, .quality, .time: true; default: false } }
    var sort: SortKey? {
        switch self {
        case .cover, .like: nil
        case .artist: .artist; case .album: .album; case .year: .year; case .genre: .genre; case .plays: .plays
        case .added: .added; case .size: .size; case .quality: .quality; case .time: .duration
        }
    }

    static let standard: [SongColumn] = [.artist, .album, .like, .quality, .time]
    static let flexibleMinimum: CGFloat = 70
    /// What leaves first when the list is too narrow for everything that was chosen.
    private static let leaving: [SongColumn] = [.size, .added, .genre, .plays, .year, .cover, .quality, .album, .like, .artist]

    /// The columns that fit a list this wide; the title and the time always stay.
    static func fitting(_ chosen: [SongColumn], width: CGFloat) -> [SongColumn] {
        func needed(_ c: [SongColumn]) -> CGFloat {
            let fixed = c.reduce(CGFloat(0)) { $0 + ($1.width ?? flexibleMinimum) }
            return 24 + 26 + flexibleMinimum + fixed + TrackButtons.width + 12 * CGFloat(c.count + 2)
        }
        var c = chosen
        for next in leaving where needed(c) > width { c.removeAll { $0 == next } }
        return c
    }
}

enum VolumeStyle: String, Codable, CaseIterable {
    case slider, knob, button
    var title: String { switch self { case .slider: "Slider"; case .knob: "Knob"; case .button: "Button only" } }
}

/// Which player bar is shown: the one that comes with the colour, the plain one, or the hi-fi front panel.
enum PlayerBarStyle: String, Codable, CaseIterable {
    case standard, simple, hiFi
    var title: String { switch self { case .standard: "Standard"; case .simple: "Simple"; case .hiFi: "Hi-fi" } }
}

/// The player bar: what is on it, how the volume is shown and what the time at the right counts.
struct BarOptions: Codable, Equatable {
    var like = true, add = true, lyrics = true, queue = true, output = true, sleep = true, quality = true, fullScreen = true
    var volume = VolumeStyle.slider
    var sliderWidth = 88.0
    var timeLeft = false
    var style = PlayerBarStyle.standard
    static let sliderRange = 64.0...180.0

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ k: CodingKeys, _ d: Bool) -> Bool { (try? c.decode(Bool.self, forKey: k)) ?? d }
        like = flag(.like, true); add = flag(.add, true); lyrics = flag(.lyrics, true); queue = flag(.queue, true)
        output = flag(.output, true); sleep = flag(.sleep, true); quality = flag(.quality, true); fullScreen = flag(.fullScreen, true)
        volume = (try? c.decode(VolumeStyle.self, forKey: .volume)) ?? .slider; timeLeft = flag(.timeLeft, false)
        style = (try? c.decode(PlayerBarStyle.self, forKey: .style)) ?? .standard
        let w = (try? c.decode(Double.self, forKey: .sliderWidth)) ?? 88
        sliderWidth = min(Self.sliderRange.upperBound, max(Self.sliderRange.lowerBound, w))
    }
}

struct WindowLayout: Codable, Equatable {
    /// Wide or icons; `sidebarHidden` keeps the choice while the sidebar is away.
    var sidebar = SidebarSize.wide
    var sidebarHidden = false
    var sidebarRight = false
    var counts = true
    var topAddFolder = true, topDownloads = true, topMini = true

    /// Empty until the person moves something: then the shelves keep the order of each mix.
    var homeOrder: [HomeSection] = []
    var homeHidden: [HomeSection] = []
    var homeCover = 1.0
    var greeting = true
    var moodChips = true
    var coverTint = true

    var bar = BarOptions()
    var columnOrder: [SongColumn] = SongColumn.standard + SongColumn.allCases.filter { !SongColumn.standard.contains($0) }
    var columns: [SongColumn] = SongColumn.standard
    var corners = CornerStyle.soft

    static let homeCoverRange = 0.8...1.6
    /// With the margins of its card in the Paper theme.
    static var wideWidth: CGFloat { Theme.current.hasCapsuleBar ? 248 : 216 }
    /// Read by `Metrics` while views are built. Written on the main thread by `PlayerModel`.
    nonisolated(unsafe) static var current = WindowLayout()

    init() {}
    /// Anything missing or unreadable (a later version's record) takes its default; the rest is kept.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ k: CodingKeys, _ d: Bool) -> Bool { (try? c.decode(Bool.self, forKey: k)) ?? d }
        func list<T: RawRepresentable & Hashable>(_ k: CodingKeys, _ d: [T]) -> [T] where T.RawValue == String {
            guard let raw = try? c.decode([String].self, forKey: k) else { return d }
            var seen = Set<T>()
            return raw.compactMap(T.init(rawValue:)).filter { seen.insert($0).inserted }
        }
        let d = WindowLayout()
        let size = (try? c.decode(SidebarSize.self, forKey: .sidebar)) ?? d.sidebar
        sidebar = size == .hidden ? d.sidebar : size
        sidebarHidden = flag(.sidebarHidden, false); sidebarRight = flag(.sidebarRight, false); counts = flag(.counts, true)
        topAddFolder = flag(.topAddFolder, true); topDownloads = flag(.topDownloads, true); topMini = flag(.topMini, true)
        homeOrder = list(.homeOrder, d.homeOrder); homeHidden = list(.homeHidden, d.homeHidden)
        let cover = (try? c.decode(Double.self, forKey: .homeCover)) ?? 1
        homeCover = min(Self.homeCoverRange.upperBound, max(Self.homeCoverRange.lowerBound, cover))
        greeting = flag(.greeting, true); moodChips = flag(.moodChips, true); coverTint = flag(.coverTint, true)
        bar = (try? c.decode(BarOptions.self, forKey: .bar)) ?? d.bar
        let order: [SongColumn] = list(.columnOrder, d.columnOrder)
        columnOrder = order + SongColumn.allCases.filter { !order.contains($0) }
        columns = list(.columns, d.columns)
        corners = (try? c.decode(CornerStyle.self, forKey: .corners)) ?? d.corners
    }

    // MARK: sidebar

    var shownSidebar: SidebarSize {
        get { sidebarHidden ? .hidden : sidebar }
        set { sidebarHidden = newValue == .hidden; if newValue != .hidden { sidebar = newValue } }
    }

    /// The sidebar this window has room for: a wide one becomes icons before the page gets too narrow to read. Beside a panel the page may be as narrow as
    /// it is in the smallest window, or choosing Wide in the panel would do nothing in a window of the usual size.
    func fittedSidebar(window: CGFloat, panel: CGFloat) -> SidebarSize {
        shownSidebar == .wide && window - Self.wideWidth - panel < (panel > 0 ? 440 : 600) ? .icons : shownSidebar
    }

    // MARK: Home

    /// The order the panel lists the sections in.
    var homeList: [HomeSection] {
        homeOrder.isEmpty ? HomeSection.allCases : homeOrder + HomeSection.allCases.filter { !homeOrder.contains($0) }
    }
    /// What Home shows, given the shelves of the mix in the mix's own order.
    func homeSections(mix: [String]) -> [HomeSection] {
        let shelves = mix.compactMap(HomeSection.init(rawValue:))
        let all = homeOrder.isEmpty ? [.quick] + shelves + [.stations] : homeList.filter { $0 == .quick || $0 == .stations || shelves.contains($0) }
        return all.filter { !homeHidden.contains($0) }
    }

    // MARK: song columns

    var shownColumns: [SongColumn] { columnOrder.filter { columns.contains($0) } }

    // MARK: saving

    static let key = "aureon.layout"
    static func load(_ d: UserDefaults = .standard) -> WindowLayout {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode(WindowLayout.self, from: $0) } ?? WindowLayout()
    }
    func save(_ d: UserDefaults = .standard) { if let data = try? JSONEncoder().encode(self) { d.set(data, forKey: Self.key) } }
    static func initial() -> WindowLayout {
        var l = RailLayout.persists ? load() : WindowLayout()
        // the tests measure the window with the narrow sidebar, and ask for the wide one where it is what they are about
        if ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil { l.sidebar = .icons }
        current = l
        return l
    }
}

enum Arrange {
    /// Dragging onto an item takes its place: after it when coming from above, before it when coming from below.
    static func drag<T: Equatable>(_ item: T, onto target: T, in list: [T]) -> [T] {
        guard item != target, let from = list.firstIndex(of: item), let to = list.firstIndex(of: target) else { return list }
        var l = list
        l.remove(at: from)
        l.insert(item, at: to)
        return l
    }
}

/// A whole arrangement kept under a name.
struct SavedLayout: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var layout: WindowLayout
    var queue = false

    static let key = "aureon.layouts"
    static func load(_ d: UserDefaults = .standard) -> [SavedLayout] {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode([SavedLayout].self, from: $0) } ?? []
    }
    static func save(_ list: [SavedLayout], _ d: UserDefaults = .standard) { if let data = try? JSONEncoder().encode(list) { d.set(data, forKey: key) } }
}

/// The arrangements that come with the app. They move the window's parts and leave Home, the columns and the corners as they are.
enum LayoutPreset: String, CaseIterable, Identifiable {
    case standard, compact, queue, music
    var id: String { rawValue }
    var title: String { switch self { case .standard: "Standard"; case .compact: "Icons only"; case .queue: "Queue open"; case .music: "Just music" } }
    var icon: String { switch self { case .standard: "macwindow"; case .compact: "sidebar.left"; case .queue: "sidebar.right"; case .music: "rectangle" } }
    var opensQueue: Bool { self == .queue }

    func applied(to l: WindowLayout) -> WindowLayout {
        var n = l
        n.shownSidebar = switch self { case .standard: .wide; case .compact, .queue: .icons; case .music: .hidden }
        let quiet = self == .music
        n.topAddFolder = !quiet; n.topDownloads = !quiet; n.topMini = true
        var bar = BarOptions()
        bar.sliderWidth = l.bar.sliderWidth; bar.volume = l.bar.volume; bar.timeLeft = l.bar.timeLeft; bar.style = l.bar.style
        if quiet { bar.quality = false; bar.sleep = false; bar.add = false }
        n.bar = bar
        return n
    }
}

/// Undo for the Customise panel: what the window looked like before each change since the panel was opened. A slider being dragged is one change.
struct CustomiseHistory {
    struct Moment: Equatable {
        var layout: WindowLayout
        var look: LookSettings
        var family: String
        var appearance: AppearanceMode
    }
    private(set) var now: Moment?
    private(set) var past: [Moment] = []
    private var last = Date.distantPast

    mutating func begin(_ m: Moment) { now = m; past = []; last = .distantPast }
    mutating func end() { now = nil; past = [] }
    mutating func note(_ m: Moment, at time: Date = Date()) {
        guard let old = now, old != m else { return }
        if time.timeIntervalSince(last) > 0.6 { past.append(old); if past.count > 60 { past.removeFirst() } }
        last = time
        now = m
    }
    mutating func undo() -> Moment? {
        guard now != nil, let back = past.popLast() else { return nil }
        now = back
        last = .distantPast
        return back
    }
}
