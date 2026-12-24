import Foundation

// What is on the side rail, in the person's own order. Saved, and editable from the rail itself or in Settings → Pages.

/// One thing on the rail. The name is kept with it so a pinned item can be named before the library has loaded.
struct RailEntry: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case destination, page, dj, settings, playlist, smartPlaylist, album, artist, station }
    var kind: Kind
    var ref = ""
    var name = ""
    /// A pinned station carries everything needed to play it.
    var station: RadioStation?
    var id: String { kind.rawValue + ":" + ref }

    static func destination(_ d: RailDestination) -> RailEntry { RailEntry(kind: .destination, ref: d.rawValue) }
    static func page(_ t: Tab) -> RailEntry { RailEntry(kind: .page, ref: t.rawValue) }
    static let dj = RailEntry(kind: .dj)
    static func settings(_ s: SettingsSection) -> RailEntry { RailEntry(kind: .settings, ref: s.rawValue) }
    static func playlist(id: String, name: String) -> RailEntry { RailEntry(kind: .playlist, ref: id, name: name) }
    static func smart(_ p: SmartPlaylist) -> RailEntry { RailEntry(kind: .smartPlaylist, ref: p.id.uuidString, name: p.name) }
    static func album(id: String, name: String) -> RailEntry { RailEntry(kind: .album, ref: id, name: name) }
    static func artist(id: String, name: String) -> RailEntry { RailEntry(kind: .artist, ref: id, name: name) }
    static func station(_ s: RadioStation) -> RailEntry { RailEntry(kind: .station, ref: s.id, name: s.name, station: s) }

    /// The destinations the rail can hold (Settings and Now Playing have their own buttons).
    static let destinations: [RailDestination] = [.home] + RailDestination.rail
    /// The pages that are not destinations of their own.
    static let pages: [Tab] = {
        let others: [Tab] = [.home, .player, .search, .radio, .podcasts, .rooms, .soulseek, .settings, .cloud]
        return Tab.allCases.filter { !others.contains($0) }
    }()

    /// The entry for a page, the console or a settings section; nil for what cannot be pinned.
    static func target(_ t: NavTarget) -> RailEntry? {
        switch t {
        case .dj: return .dj
        case .settings(let s): return .settings(s)
        case .tab(let tab):
            if tab == .cloud { return .settings(.cloud) }
            if pages.contains(tab) { return .page(tab) }
            let d = RailDestination.of(tab)
            return destinations.contains(d) && d.tabs.first == tab ? .destination(d) : nil
        }
    }

    var isItem: Bool {
        switch kind {
        case .playlist, .smartPlaylist, .album, .artist, .station: true
        case .destination, .page, .dj, .settings: false
        }
    }

    var isValid: Bool {
        switch kind {
        case .destination: Self.destinations.contains { $0.rawValue == ref }
        case .page: Self.pages.contains { $0.rawValue == ref }
        case .dj: true
        case .settings: SettingsSection(rawValue: ref) != nil
        case .smartPlaylist: UUID(uuidString: ref) != nil
        case .station: station != nil
        case .playlist, .album, .artist: !ref.isEmpty
        }
    }

    var title: String {
        switch kind {
        case .destination: return ref
        case .page:
            // these two would otherwise read like the destinations Playlists and Sound
            if ref == Tab.playlists.rawValue { return "All lists" }
            if ref == Tab.audio.rawValue { return "Audio" }
            return Tab(rawValue: ref).map { NavTarget.tab($0).title } ?? ref
        case .dj: return "DJ"
        case .settings: return ref
        case .playlist, .smartPlaylist, .album, .artist, .station: return name
        }
    }

    var icon: String {
        switch kind {
        case .destination: RailDestination(rawValue: ref)?.icon ?? "square"
        case .page: ref == Tab.playlists.rawValue ? "list.bullet.rectangle" : (Tab(rawValue: ref)?.icon ?? "square")
        case .dj: "dial.medium"
        case .settings: SettingsSection(rawValue: ref)?.icon ?? "gearshape"
        case .playlist: "music.note.list"
        case .smartPlaylist: "gearshape"
        case .album: "square.stack"
        case .artist: "music.mic"
        case .station: "dot.radiowaves.left.and.right"
        }
    }

    var kindName: String {
        switch kind {
        case .destination, .page, .dj: "Page"
        case .settings: "Settings"
        case .playlist: "Playlist"
        case .smartPlaylist: "Smart playlist"
        case .album: "Album"
        case .artist: "Artist"
        case .station: "Station"
        }
    }

    /// The name tests measure it under.
    var probeName: String { kind == .destination ? ref : id }
}

/// What is on screen, as far as the rail is concerned.
struct RailScreen {
    var destination: RailDestination
    var tab: Tab
    var djMode = false
    var section: SettingsSection = .general
    var playlist: String? = nil
    var smartPlaylist: String? = nil
    var librarySelection: String? = nil

    /// How closely the entry names what is on screen: nil when it does not, a higher number when it is more exact. A station is not a screen.
    func specificity(of e: RailEntry) -> Int? {
        switch e.kind {
        case .destination: return e.ref == destination.rawValue ? 0 : nil
        case .dj: return djMode ? 1 : nil
        case .station: return nil
        default: break
        }
        if djMode { return nil }
        switch e.kind {
        case .page: return e.ref == tab.rawValue ? 1 : nil
        case .settings: return tab == .settings && e.ref == section.rawValue ? 1 : nil
        case .playlist: return tab == .playlists && e.ref == playlist ? 2 : nil
        case .smartPlaylist: return tab == .playlists && playlist == nil && e.ref == smartPlaylist ? 2 : nil
        case .album: return tab == .albums && e.ref == librarySelection ? 2 : nil
        case .artist: return tab == .artists && e.ref == librarySelection ? 2 : nil
        case .destination, .dj, .station: return nil
        }
    }
}

struct RailLayout: Codable, Equatable {
    private(set) var entries: [RailEntry]

    static var defaultEntries: [RailEntry] { RailDestination.rail.map { RailEntry.destination($0) } }

    init(entries: [RailEntry] = RailLayout.defaultEntries) {
        var seen = Set<String>()
        self.entries = entries.filter { $0.isValid && seen.insert($0.id).inserted }
    }

    private enum CodingKeys: String, CodingKey { case entries }
    /// An entry that cannot be read (a later version's, or a broken one) is left out, never the whole list.
    private struct Lossy: Decodable {
        let entry: RailEntry?
        init(from decoder: Decoder) throws { entry = try? RailEntry(from: decoder) }
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decode([Lossy].self, forKey: .entries)
        self.init(entries: raw.compactMap(\.entry))
    }

    func contains(_ e: RailEntry) -> Bool { entries.contains { $0.id == e.id } }

    mutating func add(_ e: RailEntry) { if e.isValid, !contains(e) { entries.append(e) } }
    mutating func remove(_ id: String) { entries.removeAll { $0.id == id } }
    mutating func reset() { entries = Self.defaultEntries }

    /// One step up (-1) or down (1).
    mutating func move(_ id: String, by delta: Int) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries.indices.contains(i + delta) else { return }
        entries.swapAt(i, i + delta)
    }

    /// Puts an entry just before or just after another one.
    mutating func move(_ id: String, to target: String, after: Bool) {
        guard id != target, let from = entries.firstIndex(where: { $0.id == id }), entries.contains(where: { $0.id == target }) else { return }
        let e = entries.remove(at: from)
        guard let to = entries.firstIndex(where: { $0.id == target }) else { return }
        entries.insert(e, at: after ? to + 1 : to)
    }

    /// Dragging onto an entry takes its place: after it when coming from above, before it when coming from below.
    mutating func drag(_ id: String, onto target: String) {
        guard let from = entries.firstIndex(where: { $0.id == id }), let to = entries.firstIndex(where: { $0.id == target }) else { return }
        move(id, to: target, after: from < to)
    }

    /// The one entry of `list` to show as selected: the most exact.
    static func selected(in list: [RailEntry], on screen: RailScreen) -> RailEntry? {
        var best: (entry: RailEntry, rank: Int)?
        for e in list {
            guard let rank = screen.specificity(of: e) else { continue }
            if rank > (best?.rank ?? -1) { best = (e, rank) }
        }
        return best?.entry
    }

    /// Without the things that are gone; they stay in the saved list.
    func visible(playlists: Set<String>, smartPlaylists: Set<String>, gone: Set<String>) -> [RailEntry] {
        entries.filter { e in
            switch e.kind {
            case .playlist: playlists.contains(e.ref)
            case .smartPlaylist: smartPlaylists.contains(e.ref)
            case .album, .artist: !gone.contains(e.id)
            default: true
            }
        }
    }

    static let key = "aureon.rail"
    static func load(_ d: UserDefaults = .standard) -> RailLayout {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode(RailLayout.self, from: $0) } ?? RailLayout()
    }
    func save(_ d: UserDefaults = .standard) { d.set(try? JSONEncoder().encode(self), forKey: Self.key) }

    /// Tests and snapshots never read or write the person's own rail.
    static var persists: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["AUREON_TESTING"] == nil && env["AUREON_SNAPSHOT"] == nil
    }
    static func initial() -> RailLayout { persists ? load() : RailLayout() }
}

// MARK: - Opening what is on the rail

extension PlayerModel {
    var railScreen: RailScreen {
        RailScreen(destination: currentDestination, tab: tab, djMode: djMode, section: settingsSection,
                   playlist: collections.selected, smartPlaylist: SmartPlaylistStore.shared.openID?.uuidString, librarySelection: library.selectedID)
    }

    func togglePin(_ e: RailEntry) { if rail.contains(e) { rail.remove(e.id) } else { rail.add(e) } }

    func open(rail e: RailEntry) {
        switch e.kind {
        case .destination:
            guard let d = RailDestination(rawValue: e.ref) else { return }
            if currentDestination == d { closePinnedItem(); go(d.home) } else { go(lastPage[d] ?? d.home) }
        case .page:
            guard let t = Tab(rawValue: e.ref) else { return }
            if tab == t { closePinnedItem() }
            go(.tab(t))
        case .dj: go(.dj)
        case .settings:
            if let s = SettingsSection(rawValue: e.ref) { go(.settings(s)) }
        case .playlist:
            SmartPlaylistStore.shared.openID = nil
            go(.tab(.playlists))
            collections.open(e.ref)
        case .smartPlaylist:
            collections.selected = nil
            SmartPlaylistStore.shared.openID = UUID(uuidString: e.ref)
            go(.tab(.playlists))
        case .album: openInLibrary(.albums, id: e.ref)
        case .artist: openInLibrary(.artists, id: e.ref)
        case .station:
            guard let s = e.station else { return }
            if current?.station?.id == s.id && isActive { togglePlay() }
            else { if djMode { djMode = false }; radio.onPlay?(s) }
        }
    }

    private func openInLibrary(_ page: Tab, id: String) {
        go(.tab(page))
        guard tab == page else { return }          // the equaliser may be asking about unsaved changes first
        library.clearFocus()
        library.selectedID = id
    }

    /// Choosing the page a pinned item belongs to, while the item is open, goes back to the list.
    private func closePinnedItem() {
        guard let on = RailLayout.selected(in: rail.entries, on: railScreen), on.isItem else { return }
        if tab == .playlists { collections.selected = nil; SmartPlaylistStore.shared.openID = nil }
        else { library.selectedID = nil }
    }
}
