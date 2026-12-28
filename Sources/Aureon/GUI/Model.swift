import SwiftUI
import Combine
import AppKit
import AVFoundation
import CoreAudio
import CoreAudioKit
import UniformTypeIdentifiers

let audioExtensions: Set<String> = ["flac", "wav", "aif", "aiff", "alac", "m4a", "mp3", "aac", "caf", "dsf", "dff", "wv", "opus"]

struct QueueItem: Identifiable {
    enum ArtSource: Equatable { case unknown, embedded, fetched, none, remote(String) }
    let id: UUID
    let url: URL
    /// The path the engine and the library know this item by.
    var path: String { remotePath ?? url.path }
    var title: String
    var artist = ""
    var album = ""
    /// The library path of a track that is not a local file (`cloud://…`, `subsonic://…`), which cannot be written as a file URL.
    var remotePath: String? = nil
    var albumArtist = ""
    var composer = ""
    var genre = ""
    var year: Int?
    var trackNumber: Int?, trackTotal: Int?
    var thumb: NSImage?                 // small cover for list rows
    var artSource = ArtSource.unknown   // where the full-size cover comes from; .unknown until tags are read
    var analysis: TrackAnalysis?
    var analyzing = false
    var isStream = false                // internet radio: endless, no tags, no analysis
    var station: RadioStation?
    var locked = false                  // title/artist were set by the app (radio, podcasts): never overwrite them from file tags
    var queued = false                  // added by hand and not heard yet: stays when something else is played
    var isDSD: Bool { ["dsf", "dff"].contains(url.pathExtension.lowercased()) }
}

/// The short message over the window.
struct Notice: Equatable {
    var title: String
    var detail: String? = nil
    var undo = false
    var failed = 0
    /// Set when Undo is to put an effects setup back.
    var effects: EffectsModel.Undo? = nil
    /// Set when Undo is to like a song again.
    var unliked: TrackDTO? = nil

    /// Failures that arrive while the last message still shows are counted together.
    static func failure(_ new: [(name: String, reason: String)], after old: Notice?) -> Notice {
        let n = (old?.failed ?? 0) + new.count
        guard n == 1, let one = new.first else { return Notice(title: "\(n) songs couldn't be played", failed: n) }
        return Notice(title: "Couldn't play \(one.name)", detail: one.reason.prefix(1).uppercased() + one.reason.dropFirst(), failed: 1)
    }
}

/// The queue as it was before Clear queue.
private struct ClearedQueue {
    var items: [QueueItem]
    var originalOrder: [UUID]
    var current: UUID?
    var position: Double
    var duration: Double
}

/// A song that is ready at the place it was left at the last launch.
struct PendingResume: Equatable {
    var id: UUID
    var position: Double
    var duration: Double
    var title: String
    var artist: String
}

struct HostedPlugin: Identifiable {
    let id = UUID()
    let info: PluginInfo
    let unit: AVAudioUnit
}

enum Tab: String, CaseIterable, Identifiable {
    case home = "Home", player = "Now Playing", search = "Search", radio = "Radio", podcasts = "Podcasts"
    case liked = "Liked Songs", playlists = "Playlists"
    case albums = "Albums", artists = "Artists", songs = "Songs", composers = "Composers", works = "Works", conductors = "Conductors", ensembles = "Ensembles"
    case deepDive = "Deep Dive"
    case rooms = "Rooms"
    case audio = "Audio", dsp = "DSP", effects = "Effects", gear = "My gear"
    case rip = "Rip CD", convert = "Convert", cloud = "Cloud"
    case folders = "Folders", abx = "ABX Test"
    case lab = "Lab"
    case soulseek = "Soulseek"
    case settings = "Settings"
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: "house"; case .player: "play.circle"; case .search: "magnifyingglass"; case .radio: "dot.radiowaves.left.and.right"; case .podcasts: "mic"
        case .albums: "square.stack"; case .artists: "music.mic"; case .songs: "music.note"
        case .liked: "heart"; case .playlists: "music.note.list"
        case .composers: "music.quarternote.3"; case .works: "book"; case .conductors: "wand.and.rays"; case .ensembles: "person.3"
        case .deepDive: "sparkle.magnifyingglass"; case .rooms: "hifispeaker.2"; case .audio: "waveform"; case .dsp: "slider.vertical.3"; case .effects: "waveform.path.badge.plus"; case .gear: "headphones"; case .rip: "opticaldisc"; case .convert: "arrow.triangle.2.circlepath"; case .cloud: "icloud"; case .folders: "folder"; case .abx: "ear"; case .lab: "testtube.2"; case .soulseek: "arrow.down.circle"; case .settings: "gearshape"
        }
    }

    enum Section: String { case listen = "", library = "Library", classical = "Classical", discover = "Discover", sound = "Sound", tools = "Tools", footer = "Settings" }
    var section: Section {
        switch self {
        case .home, .player, .search, .radio, .podcasts: .listen
        case .albums, .artists, .songs, .liked, .playlists, .folders: .library
        case .composers, .works, .conductors, .ensembles: .classical
        case .deepDive: .discover
        case .rooms, .audio, .dsp, .effects, .gear: .sound
        case .rip, .convert, .cloud, .abx, .lab, .soulseek: .tools
        case .settings: .footer
        }
    }

    var libraryCategory: LibraryModel.Category? {
        switch self {
        case .albums: .albums; case .artists: .artists; case .songs: .songs; case .composers: .composers
        case .works: .works; case .conductors: .conductors; case .ensembles: .ensembles
        default: nil
        }
    }
}

/// The sections of Settings, in the order of the menu, which is in five groups. Everything that is a setting is one of these; the Sound page keeps only the tools.
enum SettingsSection: String, CaseIterable, Identifiable {
    case appearance = "Appearance", nowPlaying = "Now Playing", miniPlayer = "Mini player", fullScreen = "Full screen", sidebar = "Pages"
    case general = "General", startup = "Startup & memory", midi = "MIDI"
    case connect = "Connect", cloud = "Cloud"
    case system = "System"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .appearance: "paintpalette"; case .nowPlaying: "play.rectangle"; case .miniPlayer: "pip"; case .fullScreen: "play.display"; case .sidebar: "sidebar.left"
        case .general: "gearshape"; case .startup: "memorychip"; case .midi: "pianokeys"
        case .connect: "network"; case .cloud: "icloud"; case .system: "stethoscope"
        }
    }
    var group: SettingsGroup {
        switch self {
        case .appearance, .nowPlaying, .miniPlayer, .fullScreen, .sidebar: .look
        case .general, .startup, .midi: .playback
        case .connect, .cloud: .connected
        case .system: .advanced
        }
    }
}

/// The groups of the Settings menu (small capitals over their rows).
enum SettingsGroup: String, CaseIterable, Identifiable {
    case look = "Look", playback = "Playback and sound", connected = "Connected", advanced = "Advanced"
    var id: String { rawValue }
    var sections: [SettingsSection] { SettingsSection.allCases.filter { $0.group == self } }
}

/// The big cover of the current track and the colours derived from it.
struct HeroArt {
    var token = ""
    var image: NSImage?
    var palette = ArtPalette.neutral
}

@MainActor
final class PlayerModel: ObservableObject {
    @Published var items: [QueueItem] = []
    /// The engine's latest status. Deliberately not @Published: it changes ten times a second (the playhead), and publishing every tick made every
    /// page redraw continuously. `objectWillChange` fires only when something other than the playhead changed; time lives in `progress`.
    private(set) var status = PlayerStatus()
    let progress = ProgressModel()
    @Published var devices: [OutputDeviceInfo] = []
    /// The quick-find palette (⌘K).
    @Published var showPalette = false
    /// The page of each destination that was open last, so choosing the destination again returns to it.
    var lastPage: [RailDestination: NavTarget] = [:]
    @Published var tab: Tab = .home {
        didSet {
            // leaving the DSP page with unsaved changes asks first
            if oldValue == .dsp, tab != .dsp, dspModel.needsPrompt, !djMode {
                pendingTab = tab; tab = .dsp; showDSPPrompt = true
                return
            }
            updateAnalysisActivity()
            // the search field belongs to the Search page: leaving it empties the field and closes the suggestions (Back brings the query back with the page)
            if oldValue == .search, tab != .search { if !searchText.isEmpty { searchText = "" }; search.dropdownOpen = false; search.highlight = -1 }
            // the page's filter belongs to that page: it does not follow you to the next one
            if tab != oldValue, !library.search.isEmpty { library.search = "" }
            if tab == .deepDive { loadDeepDiveForCurrent() }
            if let c = tab.libraryCategory, library.category != c { library.category = c }
            lastPage[RailDestination.of(tab)] = .tab(tab)
            navigator.visit(place)
        }
    }
    /// Normal layout, or the two-deck DJ console.
    @Published var djMode = false {
        didSet {
            defaults.set(djMode, forKey: "aureon.djMode")
            guard djMode != oldValue else { return }
            if djMode { enterDJ() } else { dj.exit(); updateAnalysisActivity() }
        }
    }

    /// The console takes over the output: the normal player stops, and two decks play side by side on the same device.
    private func enterDJ() {
        if djMinimumSink == nil { djMinimumSink = dj.$preset.sink { [weak self] p in self?.djMinimum = p.minimumWindow } }
        if started { player.stop(); started = false; resetStatus() }
        player.analysis.setActive(false)
        library.category = .songs
        LibraryModelBridge.shared.model = library
        LibraryModelBridge.shared.collections = collections
        collections.attach(library.store)
        if ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil {
            repeatMode = RepeatMode(rawValue: defaults.integer(forKey: "aureon.repeat")) ?? .off
            player.repeatMode = repeatMode
        }
        var o = PlayerOptions(); o.hog = false; o.rateSwitch = false; o.deviceID = deviceID == 0 ? nil : deviceID; o.bufferSeconds = 0.4
        if ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil { dj.outputFactory = { core in let p = PullOutput(core: core, speed: 1); p.keep = false; return p } }
        let rate = OutputDevice(id: deviceID == 0 ? nil : deviceID)?.currentRate ?? 48_000
        dj.enter(options: o, rate: rate > 0 ? rate : 48_000)
    }
    @Published var settingsSection: SettingsSection = .general
    /// The tab of Atelier → Sound that is open; the last one chosen comes back.
    @Published var soundSection: SoundSection = SoundSection.saved(UserDefaults.standard.string(forKey: "aureon.soundSection")) { didSet { if soundSection != oldValue, ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil { defaults.set(soundSection.rawValue, forKey: "aureon.soundSection") } } }
    /// A page that was hidden from the sidebar and is being used inside Settings instead.
    @Published var settingsPage: Tab?
    @Published var sidebar = SidebarLayout.load() { didSet { if sidebar != oldValue { sidebar.save() } } }
    /// What is on the side rail, in the person's order.
    @Published var rail = RailLayout.initial() { didSet { if rail != oldValue, RailLayout.persists { rail.save() } } }
    /// How the window is arranged (the Customise panel).
    @Published var layout = WindowLayout.initial() {
        didSet {
            guard layout != oldValue else { return }
            WindowLayout.current = layout
            if RailLayout.persists { layout.save() }
            if layout.corners != oldValue.corners { lookRevision &+= 1 }
            if layout.bar.style != oldValue.bar.style { updateAnalysisActivity() }
            noteCustomise()
        }
    }
    /// Arrangements saved under a name.
    @Published var savedLayouts: [SavedLayout] = RailLayout.persists ? SavedLayout.load() : [] { didSet { if savedLayouts != oldValue, RailLayout.persists { SavedLayout.save(savedLayouts) } } }
    @Published var customising = false
    @Published var customiseTab = CustomiseTab.window
    @Published var customiseHistory = CustomiseHistory()
    var undoingCustomise = false
    /// The colour theme. Changing it rebuilds the whole interface (the root view is keyed on the theme's id).
    @Published private(set) var theme: Theme = Theme.current
    /// The colour family (Graphite, Midnight, Forest, Plum or Cocoa). Each has a dark and a light half; `appearance` decides which is shown (Auto follows
    /// macOS) and `look.pureBlack` puts the dark half on true black.
    @Published var themeFamily = Theme.aureon.family { didSet { if themeFamily != oldValue { resolveTheme(); noteCustomise() } } }
    /// The id of the theme being shown.
    var themeID: String { theme.id }
    /// Chooses a colour family; the mode (Dark, Light, Auto) stays as it is.
    func choose(family id: String) {
        guard Theme.families.contains(where: { $0.id == id }) else { return }
        // a new family resolves the theme by itself (see `themeFamily`)
        if themeFamily == id { resolveTheme() } else { themeFamily = id }
    }
    /// Chooses the family of a theme (the palette's older "theme" entries): a light theme also switches to Light unless Auto is on.
    func choose(theme t: Theme) {
        if t.isLight, appearance == .dark { appearance = .light }
        else if !t.isLight, appearance == .light { appearance = .dark }
        choose(family: t.family)
    }
    /// The look: density, type weight and size, light brightness, accent, edges, backdrop strength, tags, the Now Playing layout.
    @Published var look: LookSettings = {
        // tests start from the defaults and never read or write the person's own settings
        var l = ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil ? LookSettings().clamped() : LookSettings.load()
        if ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil, let e = ProcessInfo.processInfo.environment["AUREON_LOOK"] { l.apply(environment: e); l = l.clamped() }
        Look.current = l
        return l
    }() {
        didSet {
            guard look != oldValue else { return }
            Look.current = look
            let env = ProcessInfo.processInfo.environment
            if env["AUREON_SNAPSHOT"] == nil, env["AUREON_TESTING"] == nil { look.save(defaults) }
            resolveTheme(persist: false)
            if look.rebuildsInterface(from: oldValue) { rebuildInterface(from: oldValue) }
            if look.mini != oldValue.mini { mini.settingsChanged() }
            noteCustomise()
        }
    }
    /// The floating mini player and the menu bar item (created when first asked for).
    private(set) lazy var mini = MiniPlayerController(model: self)
    /// Counts changes of the look; the root view is rebuilt when it changes, so the type and spacing tokens are read again.
    @Published private(set) var lookRevision = 0
    private var pendingRebuild: DispatchWorkItem?
    private func rebuildInterface(from old: LookSettings) {
        pendingRebuild?.cancel()
        // the colour well sends a value for every move of the pointer: the window is built again when it rests, or it freezes
        guard look.accentHex != old.accentHex, let hex = look.accentHex, !AccentPicker.presets.contains(where: { $0.0 == hex }) else { lookRevision &+= 1; return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.lookRevision &+= 1 } }
        pendingRebuild = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
    /// Several parts of the look changed together count as one rebuild.
    func changingLook(_ change: () -> Void) {
        let before = lookRevision
        change()
        if lookRevision != before { lookRevision = before &+ 1 }
    }
    /// How the page backdrop is painted. Remembered separately for each theme, so Obsidian can stay soft while another theme is flat.
    @Published var backdrop = BackdropMode.soft { didSet { if backdrop != oldValue, !restoringBackdrop, ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil { defaults.set(backdrop.rawValue, forKey: "aureon.backdrop." + Self.backdropKey(theme)) } } }
    /// While the backdrop is being set to a theme's remembered choice, that is not a new choice and is not saved.
    private var restoringBackdrop = false
    /// The dark half and its pure black version share a backdrop choice; the light half has its own.
    static func backdropKey(_ t: Theme) -> String { t.isLight ? t.family + ".light" : t.family }
    func savedBackdrop(for family: String) -> BackdropMode {
        if let e = ProcessInfo.processInfo.environment["AUREON_BACKDROP"], let m = BackdropMode(rawValue: e) { return m }
        // Paper opens on its plain colour (its page and window are one); a stored choice that no longer exists becomes the quiet wash
        if let stored = defaults.string(forKey: "aureon.backdrop." + family) { return BackdropMode(rawValue: stored) ?? .soft }
        return family.hasPrefix("cream") ? .off : .soft
    }
    /// How strong the Album backdrop is (Subtle / Rich / Vivid). One choice for every theme.
    @Published var backdropIntensity: BackdropIntensity = {
        if let e = ProcessInfo.processInfo.environment["AUREON_INTENSITY"], let i = BackdropIntensity(rawValue: e) { return i }
        return UserDefaults.standard.string(forKey: "aureon.backdropIntensity").flatMap(BackdropIntensity.init(rawValue:)) ?? .rich
    }() { didSet { if backdropIntensity != oldValue, ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil { defaults.set(backdropIntensity.rawValue, forKey: "aureon.backdropIntensity") } } }
    /// Liquid-glass surfaces on the player bar, the Now Playing panels, the palette and the pop-ups. Off: those are flat theme surfaces.
    @Published var glassAccents: Bool = {
        if let e = ProcessInfo.processInfo.environment["AUREON_GLASS"] { return e != "0" }
        return UserDefaults.standard.object(forKey: "aureon.glassAccents") as? Bool ?? false
    }() { didSet { if glassAccents != oldValue, ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil { defaults.set(glassAccents, forKey: "aureon.glassAccents") } } }
    @Published var appearance = AppearanceMode.dark { didSet { if appearance != oldValue { resolveTheme(); noteCustomise() } } }

    /// How pages change: a quick fade, or at once.
    @Published var pageTransitions: TabMotion.Mode = TabMotion.Mode.saved(UserDefaults.standard.string(forKey: "aureon.pageTransitions")) { didSet { if pageTransitions != oldValue, ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil { defaults.set(pageTransitions.rawValue, forKey: "aureon.pageTransitions") } } }
    /// The launch animation (a short splash before the window opens).
    @Published var launchAnimation: Bool = SplashPolicy.setting { didSet { if launchAnimation != oldValue, ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil { defaults.set(launchAnimation, forKey: SplashPolicy.settingKey) } } }
    /// Where Rooms should scroll to when it opens (from the quick panel and the palette).
    enum RoomsFocus: Equatable { case levelSpeakers }
    @Published var roomsFocus: RoomsFocus?
    func showLevelSpeakers() { quickPanel = nil; roomsFocus = .levelSpeakers; djMode = false; settingsPage = nil; tab = .rooms }
    /// Where the quick control panel is open (from the rail or from the player bar), if it is.
    @Published var quickPanel: QuickPanelAnchor?
    /// Opens the panel at `anchor`, or closes it when that very one is showing. A panel left open for another place does not swallow the click; a chip
    /// rebuilt while open clears its own flag (see `windowPopover`).
    func toggleQuickPanel(_ anchor: QuickPanelAnchor = .rail) { quickPanel = quickPanel == nil ? anchor : nil }
    /// Where the appearance switch sits in the window (top-left origin), so the change of appearance grows out of it.
    var switchAnchor: CGPoint?
    /// Whether macOS is in its light appearance (replaceable for tests).
    var systemIsLight: () -> Bool = { NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua }
    private var systemAppearanceObserver: NSObjectProtocol?
    /// While the appearance is Auto, the theme follows the system's appearance as it changes.
    func observeSystemAppearance() {
        guard systemAppearanceObserver == nil else { return }
        systemAppearanceObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.followSystem()
                // the notice can arrive before the app's own appearance has changed
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in MainActor.assumeIsolated { self?.followSystem() } }
            }
        }
    }
    private func followSystem() { if appearance == .system, theme.isLight != systemIsLight() { resolveTheme(persist: false) } }

    /// Where the colour family is remembered (the key "aureon.themeFamily" belongs to older versions and held a different kind of id).
    nonisolated static let familyKey = "aureon.pulse.family"

    /// The family, mode and pure black switch to start with. A saved Pulse choice wins; a choice from the earlier nine-theme builds is carried over (Graphite
    /// stays Graphite, AMOLED is Graphite on pure black, Stone is Graphite in Light, Sage is Forest in Light, Paper is Cocoa in Light, the other dark themes
    /// keep their name); with nothing saved it is Paper and follows the system. (`NewLook` has already replaced a choice from before the look changed.)
    static func startingTheme(defaults d: UserDefaults, environmentTheme: Theme?) -> (family: String, mode: AppearanceMode, pureBlack: Bool) {
        if let t = environmentTheme { return (t.family, t.isLight ? .light : .dark, t.pureBlack) }
        let saved = d.string(forKey: "aureon.appearance").flatMap(AppearanceMode.init(rawValue:))
        if let f = d.string(forKey: familyKey), Theme.families.contains(where: { $0.id == f }) { return (f, saved ?? .dark, false) }
        let darkID = d.string(forKey: "aureon.darkTheme") ?? d.string(forKey: "aureon.theme")
        let lightID = d.string(forKey: "aureon.lightTheme")
        guard darkID != nil || lightID != nil else { return (Theme.standardFamily, saved ?? .system, false) }
        let mode = saved ?? .dark
        // the half that was showing decides the family: the light choice when the appearance was Light, the dark one otherwise
        let from = Theme.migrated(id: mode == .light ? (lightID ?? darkID) : (darkID ?? lightID), light: mode == .light)
        return (from.family, mode, from.pureBlack && mode != .light)
    }

    func resolveTheme(persist: Bool = true) {
        let systemLight = systemIsLight()
        let light = appearance == .light || (appearance == .system && systemLight)
        let previous = Self.backdropKey(theme)
        theme = Look.themed(Theme.resolve(family: themeFamily, light: light, pureBlack: look.pureBlack), look)
        Theme.current = theme
        // each half of a family remembers its own backdrop: switching brings its choice back
        if Self.backdropKey(theme) != previous { restoringBackdrop = true; backdrop = savedBackdrop(for: Self.backdropKey(theme)); restoringBackdrop = false }
        if persist, ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil {
            defaults.set(themeFamily, forKey: Self.familyKey); defaults.set(appearance.rawValue, forKey: "aureon.appearance")
        }
    }
    let navigator = Navigator(start: Place(tab: .player))
    let radio = RadioModel()
    let podcasts = PodcastModel()
    let artistArt = ArtistArt()
    let dj = DJModel()
    /// The smallest window the DJ console in use is designed for (follows the Pro / Compact choice).
    @Published var djMinimum = DJLayoutPreset.load().minimumWindow
    private var djMinimumSink: AnyCancellable?
    let collections = CollectionsModel()
    /// The search field's state: filter chip, recent searches, the suggestions list.
    let search = SearchModel()
    let rip = RipModel()
    let convert = ConvertModel()
    let cloud = CloudModel()
    let lms = LMSModel()
    let cast = CastModel()
    let zone = ZoneModel()
    let network = NetworkModel()
    let speakers = SpeakerModel()
    let bridge = BridgeModel()
    let dspModel = DSPModel()
    /// MIDI controllers: mappings, learn and the connection to the DJ, EQ and transport controls.
    let midi = MIDIController()
    @Published var showDSPPrompt = false
    private var pendingTab: Tab?
    private var parameterTokens: [UUID: AUParameterObserverToken] = [:]
    /// The queue panel (slides in over the page, so it can never fall outside the window).
    @Published var showQueue = false
    /// The popover that is open (drawn inside the window; see `WindowPopovers`).
    let popovers = WindowPopovers()
    /// The tab of the queue panel that is open.
    @Published var queueTab = QueueTab.queue
    /// The songs played since the app opened (the queue panel's History tab).
    @Published private(set) var playedLog = PlayedLog()
    func clearPlayedLog() { playedLog.clear() }
    /// Plays a song from the history again: the one in the queue when it is still there, otherwise it is added and played.
    func playAgain(path: String) {
        if let it = items.first(where: { $0.path == path }) { play(it.id); return }
        if PodcastPath.isPodcast(path) { if let t = PodcastShelf.shared.track(path) { addTracks([t], play: true) }; return }
        if path.contains("://") { if let t = library.store?.track(path: path) { addTracks([t], play: true) }; return }
        add(urls: [URL(fileURLWithPath: path)], play: true)
    }
    @Published var showDropToast = false
    @Published private(set) var notice: Notice?
    private var noticeEnd: DispatchWorkItem?
    private var cleared: ClearedQueue?
    /// Home's mix, kept for the life of the app so that a rebuilt window shows it at once.
    let home = HomeModel()
    @Published var shuffle = ShuffleMode.off { didSet { if shuffle != oldValue { applyShuffle(from: oldValue); defaults.set(shuffle.rawValue, forKey: "aureon.shuffle") } } }
    @Published var repeatMode = RepeatMode.off { didSet { player.repeatMode = repeatMode; defaults.set(repeatMode.rawValue, forKey: "aureon.repeat") } }
    private var originalOrder: [UUID] = []
    private var metaQueue: [UUID] = []
    private var metaSeen = Set<UUID>()
    private var metaRunning = 0
    private var metaFor: UUID?
    private var countedPlay: UUID?
    /// The episode being heard, for remembering where it was left.
    var episodeHeard: EpisodeHeard?
    @Published var viewOptions: [String: ViewOptions] = [:] { didSet { if let d = try? JSONEncoder().encode(viewOptions), ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil { defaults.set(d, forKey: "aureon.viewOptions") } } }

    var place: Place { Place(tab: tab, library: library.selectedID, radio: radio.navKey, podcast: podcasts.navKey, search: tab == .search ? Self.searchKey(searchText) : nil) }
    static func searchKey(_ q: String) -> String? { let t = q.trimmingCharacters(in: .whitespaces); return t.isEmpty ? nil : t }
    func options(for t: Tab) -> ViewOptions { viewOptions[t.rawValue] ?? ViewOptions.defaults(for: t) }
    func setOptions(_ o: ViewOptions, for t: Tab) { viewOptions[t.rawValue] = o }
    @Published var searchText = "" {
        didSet {
            library.runSearch(searchText.trimmingCharacters(in: .whitespaces))
            if !searchText.isEmpty && tab != .search { withAnimation(.smooth(duration: 0.3)) { tab = .search } }
            if tab == .search { navigator.updateSearch(Self.searchKey(searchText)) }
        }
    }
    let albumArt = AlbumArt()
    @Published var hero = HeroArt()
    @Published var fetchMissingArt = true { didSet { defaults.set(fetchMissingArt, forKey: "aureon.fetchArt"); if fetchMissingArt && !oldValue { lookUpMissingArtwork() } } }
    let artFetcher = ArtworkFetcher()
    private var heroLoading = ""
    @Published var scrub: Double?
    /// The notch glow follows the bass, so it needs the analyser even where nothing else shows it.
    var notchGlowListens = false { didSet { if notchGlowListens != oldValue { updateAnalysisActivity() } } }
    /// The full-screen looks follow the music: while one covers the screen, and while their previews are shown.
    var fullScreenOpen = false { didSet { if fullScreenOpen != oldValue { updateAnalysisActivity() } } }
    var fullScreenPreview = false { didSet { if fullScreenPreview != oldValue { updateAnalysisActivity() } } }
    /// 0 voice off, 1 untouched, 2 voice only. Not saved: every launch starts at 1.
    @Published var vocalLevel: Float = 1 { didSet { player.vocals.level = vocalLevel } }

    @Published var deviceID: AudioDeviceID = 0 { didSet { if oldValue != deviceID { bindVolumeDevice(); loadProfile(); if !outputLost { restartInPlace() } } } }
    private var outputLost = false          // the output in use was unplugged and `deviceID` is being moved to another one
    /// The Mac's own output and this one are changed together, wherever the change is made.
    @Published var syncOutput = true { didSet { if oldValue != syncOutput { defaults.set(syncOutput, forKey: "aureon.syncOutput"); if syncOutput { followSystemOutput() } } } }
    private var systemOutputWork: DispatchWorkItem?
    private var lastStart: (id: UUID, seconds: Double, paused: Bool)?      // what was asked for last, until it is heard
    private var lastExclusiveStart = Date.distantPast
    @Published var exclusive = false { didSet { if oldValue != exclusive { if !loadingProfile { restartInPlace() }; defaults.set(exclusive, forKey: "aureon.exclusive"); keepProfile() } } }
    @Published var followRate = true { didSet { if oldValue != followRate { if !loadingProfile { restartInPlace() }; defaults.set(followRate, forKey: "aureon.followRate"); keepProfile() } } }

    @Published var settings = PlaybackSettings() {
        didSet {
            guard settings != oldValue else { return }
            // a change that would clash with something that is on is held back until the person says what to do (see SettingRules)
            if !skipRules, let c = SettingRules.check(old: oldValue, new: settings) {
                let proposed = settings
                settings = oldValue
                conflict = ConflictPrompt(message: c.message, fixLabel: c.fixLabel, proposed: proposed, fix: c.fix)
                return
            }
            player.settings = settings; persist(); keepProfile()
            if settings.rt.effects != oldValue.rt.effects { effects.record(settings.rt.effects) }
        }
    }
    private var skipRules = false
    /// A change waiting for an answer: the interface shows it as a question.
    @Published var conflict: ConflictPrompt?

    func resolveConflict(accept: Bool) {
        guard let c = conflict else { return }
        conflict = nil
        guard accept else { return }
        var s = c.proposed
        c.fix(&s)
        skipRules = true; settings = s; skipRules = false
    }

    /// The device volume, only when the device can report it. `volume` is never written from anywhere but `setVolume`, which only the
    /// user's own gestures call: nothing in the app (binding a device, switching tracks, laying out a view) can change the volume.
    @Published private(set) var hasVolume = false
    @Published private(set) var volume: Float = 0
    /// A ceiling for the volume controls (Settings → General). 1 = no limit.
    @Published var volumeLimit: Float = 1 { didSet { defaults.set(volumeLimit, forKey: "aureon.volumeLimit"); speakers.setCeiling(volumeLimit); if hasVolume, volume > volumeLimit { setVolume(volumeLimit) }; keepProfile() } }
    /// One profile per output, by the device's persistent identifier. Used from the moment the last session is back.
    @Published private(set) var profiles: [String: DACProfile] = [:]
    private var profilesReady = false, loadingProfile = false

    /// The level a mute came from (the device volume itself is never scaled: muting sets it to zero, unmuting puts it back).
    var muteMemory = MuteMemory()
    func toggleMute() { guard hasVolume else { return }; muteMemory.toggle(current: volume) { setVolume($0) } }

    func setVolume(_ v: Float) {
        guard hasVolume, let dev = volumeDevice else { return }
        let c = max(0, min(volumeLimit, v.isFinite ? v : 0))
        if dev.writeVolume(c) { volume = dev.readVolume() ?? c; speakers.matchVolume(volume) } else { volume = dev.readVolume() ?? volume }
    }

    // plugins
    @Published var availableEffects: [PluginInfo] = [] { didSet { effectGroups = Dictionary(grouping: availableEffects, by: \.manufacturer).map { (maker: $0.key, effects: $0.value) }.sorted { $0.maker < $1.maker } } }
    /// Installed effects grouped by manufacturer, computed once instead of on every redraw.
    private(set) var effectGroups: [(maker: String, effects: [PluginInfo])] = []
    @Published var hosted: [HostedPlugin] = []
    @Published var pluginError: String?
    private var pluginWindows: [UUID: NSWindow] = [:]

    // diagnostics
    @Published var diagSteps: [DiagStep] = []
    @Published var diagRunning = false
    @Published var diagHog = false
    @Published var diagInteger = false
    @Published var diagRates = false
    @Published var diagSeconds = 2.0
    private var lastReport: DiagReport?

    let player = Player()
    let library = LibraryModel()
    let deepDive = DeepDiveModel()
    let social = SocialModel()
    let remote = RemoteModel()
    let system = SystemModel()
    let headphones = HeadphoneModel()
    let gear = GearStore()
    let effects = EffectsModel()
    private var albumKeyCache: (item: UUID, text: String, key: String?)?
    @Published var visualizerEnabled = true { didSet { defaults.set(visualizerEnabled, forKey: "aureon.visualizer"); updateAnalysisActivity() } }
    private var lastQueueRev = -1
    private var cancellables = Set<AnyCancellable>()
    private var trackCache: [UUID: TrackDTO] = [:]
    private var notInLibrary = Set<UUID>()
    private var lastDeepDiveID: UUID?
    private let defaults = UserDefaults.standard
    private var volumeDevice: OutputDevice?
    private var volumeWatch: VolumeWatch?
    private var watchedVolume: AudioDeviceID?
    private var timer: Timer?
    private var persistWork: DispatchWorkItem?
    private var started = false

    init() {
        if let d = defaults.data(forKey: "aureon.settings"), var s = try? JSONDecoder().decode(PlaybackSettings.self, from: d) { s.dsp = DSPSettings(); settings = s; player.settings = s }
        dspModel.apply = { [unowned self] d in self.settings.dsp = d }
        dspModel.captureHosted = { [unowned self] in self.capturePlugins() }
        dspModel.restoreHosted = { [unowned self] saved in await self.restorePlugins(saved); self.dspModel.markPluginsClean() }
        dspModel.pluginCount = { [unowned self] in self.hosted.count }
        cloud.library = library
        lms.library = library
        bridge.library = library
        cast.onRouteChange = { [unowned self] in self.restartInPlace() }
        zone.onRouteChange = { [unowned self] in self.restartInPlace() }
        speakers.onRouteChange = { [unowned self] in self.restartInPlace() }
        zone.cast = cast
        cast.willConnect = { [unowned self] in
            guard self.zone.isActive else { return true }
            guard askToProceed(title: "A multi-room zone is playing", message: "Casting to a single speaker and a zone cannot both use the output. Stop the zone and cast?", proceed: "Stop zone and cast") else { return false }
            self.zone.stop(); return true
        }
        rip.onFinished = { [unowned self] folder in self.library.importOnce(folder) }
        exclusive = defaults.bool(forKey: "aureon.exclusive")
        followRate = defaults.object(forKey: "aureon.followRate") as? Bool ?? true
        // property observers do not run inside init, so the theme is resolved explicitly
        let envTheme = ProcessInfo.processInfo.environment["AUREON_THEME"].map { Theme.named($0) }
        let start = Self.startingTheme(defaults: defaults, environmentTheme: envTheme)
        themeFamily = start.family
        if start.pureBlack, !look.pureBlack { look.pureBlack = true }
        let mode = start.mode
        appearance = mode; observeSystemAppearance()
        resolveTheme()
        restoringBackdrop = true; backdrop = savedBackdrop(for: Self.backdropKey(theme)); restoringBackdrop = false
        fetchMissingArt = defaults.object(forKey: "aureon.fetchArt") as? Bool ?? true
        volumeLimit = defaults.object(forKey: "aureon.volumeLimit") as? Float ?? 1
        if ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil && ProcessInfo.processInfo.environment["AUREON_TESTING"] == nil {
            shuffle = ShuffleMode(rawValue: defaults.string(forKey: "aureon.shuffle") ?? "") ?? .off
            repeatMode = RepeatMode(rawValue: defaults.integer(forKey: "aureon.repeat")) ?? .off
            player.repeatMode = repeatMode
        }
        LibraryModelBridge.shared.model = library
        if let d = defaults.data(forKey: "aureon.viewOptions"), let v = try? JSONDecoder().decode([String: ViewOptions].self, from: d) { viewOptions = v }
        syncOutput = defaults.object(forKey: "aureon.syncOutput") as? Bool ?? true
        refreshDevices()
        var systemOutput = addr(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &systemOutput, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.systemOutputChanged() }
        }
        var deviceList = addr(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &deviceList, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshDevices() }
        }
        availableEffects = DSPChain.availableEffects()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [player] _ in
            player.stop()      // restores the device clock and releases exclusive access
            PodcastShelf.shared.flush()
        }
        visualizerEnabled = defaults.object(forKey: "aureon.visualizer") as? Bool ?? true
        PerformanceProfile.warmUp()
        library.onAdd = { [weak self] t, p in self?.addTracks(t, play: p) }
        library.onReplace = { [weak self] t in self?.replaceQueue(with: t) }
        albumArt.store = library.store; albumArt.fetcher = artFetcher
        collections.attach(library.store)
        albumArt.fetchOnline = { [weak self] in (self?.fetchMissingArt ?? false) && ProcessInfo.processInfo.environment["AUREON_OFFLINE"] == nil }
        artistArt.store = library.store
        artistArt.fetchOnline = { [weak self] in (self?.fetchMissingArt ?? false) && ProcessInfo.processInfo.environment["AUREON_OFFLINE"] == nil }
        radio.onPlay = { [weak self] st in self?.play(station: st) }
        podcasts.onPlay = { [weak self] path in self?.playEpisode(path) }
        PodcastRegistry.shared.onSaved = { [weak self] in Task { @MainActor in self?.trimEpisodes() } }
        // history: every page change, library selection and radio/podcast sub-page is a step that Back and Forward can retrace
        navigator.restore = { [weak self] p in
            guard let self else { return }
            self.tab = p.tab
            if p.tab == .search { self.searchText = p.search ?? "" }
            if self.library.selectedID != p.library { self.library.selectedID = p.library }
            if let r = p.radio, r != self.radio.navKey { self.radio.restore(r) }
            if let q = p.podcast, q != self.podcasts.navKey { self.podcasts.restore(q) }
        }
        library.$selectedID.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { guard let self else { return }; self.navigator.visit(self.place) } }.store(in: &cancellables)
        radio.$navKey.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { guard let self else { return }; self.navigator.visit(self.place) } }.store(in: &cancellables)
        podcasts.$navKey.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { guard let self else { return }; self.navigator.visit(self.place) } }.store(in: &cancellables)
        remote.makeController = { [unowned self] in self.makeRemoteController() }
        network.attach(self)
        social.$settings.map { ($0.remoteEnabled, $0.remotePort, $0.remoteName) }.removeDuplicates { $0 == $1 }
            .sink { [weak self] enabled, port, name in self?.applyRemote(enabled, port, name) }.store(in: &cancellables)
        system.objectWillChange.sink { [weak self] in DispatchQueue.main.async { self?.syncRemoteOptions() } }.store(in: &cancellables)
        updateAnalysisActivity()
        midi.resolver = MIDIBinder(dj: dj, dsp: dspModel, transport: self)
        if ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil && ProcessInfo.processInfo.environment["AUREON_TESTING"] == nil { midi.start() }
        if ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil { dspModel.startUp() }
    }

    /// Answer to the "unsaved DSP settings" question.
    func resolveDSPPrompt(save: Bool) {
        if save { saveDSP() }
        else { dspModel.acknowledgeUnsaved() }                  // keep them for this session
        showDSPPrompt = false
        if let t = pendingTab { pendingTab = nil; tab = t }
    }

    func cancelDSPPrompt() { showDSPPrompt = false; pendingTab = nil }

    /// Saves the DSP state into the active profile, asking for a name when there is none yet.
    @discardableResult
    func saveDSP() -> Bool {
        if dspModel.active != nil { dspModel.save(); return true }
        guard let name = promptForText(title: "Save DSP settings", message: "Give this set of EQ and plug-in settings a name.", placeholder: "For example: Headphones", confirm: "Save") else { return false }
        dspModel.saveAs(name)
        return true
    }

    private func persist() {
        if ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil { return }     // snapshots never touch saved settings
        var s = settings; s.dsp = DSPSettings()                  // DSP settings live in profiles and are saved on purpose
        persistWork?.cancel()
        let work = DispatchWorkItem { [defaults] in if let d = try? JSONEncoder().encode(s) { defaults.set(d, forKey: "aureon.settings") } }
        persistWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    var current: QueueItem? { started ? items.first { $0.id == status.trackID } : nil }
    /// What the player view shows: the audible track, else the one that will start, else the first in the queue.
    /// A song restored at launch, ready at the place it was left; Play starts it from there.
    @Published var pendingResume: PendingResume?
    /// The card that offers to continue (Resume: Ask me).
    @Published var resumeOffer: PendingResume?
    private var sessionRestored = false
    private var sessionTicks = 0
    private var lastSessionSignature: SessionSignature?
    private struct SessionSignature: Equatable { var count: Int; var track: UUID?; var tab: Tab; var section: SettingsSection; var selected: String? }

    var focusItem: QueueItem? { current ?? items.first { $0.id == status.trackID } ?? items.first { $0.id == pendingResume?.id } ?? items.first }
    var isActive: Bool { started && !status.finished }
    var isDoP: Bool { status.info?.isDoP ?? false }

    // MARK: devices

    /// Reads the outputs again; runs by itself whenever one is plugged in or removed. When the output in use is gone, the queue stays where it is, on
    /// another output and paused: music should not come out of the speakers because a headphone cable was pulled.
    func refreshDevices() {
        let found = listOutputDevices()
        let before = devices.map(\.uid), inUse = selectedDevice?.uid ?? ""
        if found != devices { devices = found }
        let next = Self.output(inUse: deviceID, present: found.map(\.id), systemDefault: OutputDevice()?.id)
        if next != deviceID {
            outputLost = deviceID != 0
            deviceID = next
            if outputLost {
                outputLost = false
                if zone.sinkFactory == nil, cast.sinkFactory == nil { restartInPlace(paused: true) }      // rooms and Cast speakers play on
            }
        }
        // a DAC that was unplugged comes back: the music moves to it, playing or paused as it is
        if profilesReady, zone.sinkFactory == nil, cast.sinkFactory == nil,
           let uid = DACProfiles.returning(before: before, found: found.map(\.uid), inUse: inUse, profiles: profiles), let d = found.first(where: { $0.uid == uid }) { deviceID = d.id }
        bindVolumeDevice()
    }

    /// Picks an output by hand. Rooms, Cast and a speaker group play instead of the chosen output, so picking one ends them.
    func chooseOutput(_ id: AudioDeviceID) {
        guard let d = devices.first(where: { $0.id == id }) else { refreshDevices(); return }
        var routed = cast.sinkFactory != nil
        cast.disconnect(quiet: true)
        if zone.sinkFactory != nil { zone.stop(); routed = true }
        if speakers.setup.enabled, !speakers.setup.members.contains(where: { $0.uid == d.uid }) { speakers.setup.enabled = false }
        if deviceID != id { deviceID = id } else if routed { restartInPlace() }
        // exclusive access keeps other sounds off this output, so the Mac stays on its own
        if syncOutput, !exclusive, ProcessInfo.processInfo.environment["AUREON_TESTING"] == nil { _ = setValue(AudioObjectID(kAudioObjectSystemObject), addr(kAudioHardwarePropertyDefaultOutputDevice), id) }
    }

    private func systemOutputChanged() {
        systemOutputWork?.cancel()
        // several changes come at once when something is plugged in or pulled out: only where they end counts
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.followSystemOutput() } }
        systemOutputWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func followSystemOutput() {
        refreshDevices()             // an output that is gone pauses the music there, before anything is followed
        guard let system = OutputDevice()?.id,
              Self.follows(system: system, inUse: deviceID, present: devices.map(\.id), sync: syncOutput, routed: zone.sinkFactory != nil || cast.sinkFactory != nil,
                           tookOver: exclusive && Date().timeIntervalSince(lastExclusiveStart) < 3) else { return }
        deviceID = system
    }

    /// Whether a new system output is somebody's choice. Taking an output for ourselves makes the system move off it, which is not (`tookOver`).
    nonisolated static func follows(system: AudioDeviceID, inUse: AudioDeviceID, present: [AudioDeviceID], sync: Bool, routed: Bool, tookOver: Bool) -> Bool {
        sync && !routed && !tookOver && system != inUse && present.contains(system)
    }

    // MARK: one profile per output

    private var currentProfile: DACProfile {
        var p = DACProfile()
        p.exclusive = exclusive; p.followRate = followRate; p.volumeLimit = volumeLimit
        p.dsd = settings.dsd; p.dsdOutput = settings.dsdOutput; p.upsampling = settings.upsampling; p.headphoneEQ = settings.rt.headphoneEQ
        return p
    }

    /// Starts using the profiles, once the output of the last session is chosen. The first time, the output in use gets the settings as they are.
    private func beginProfiles() {
        guard sessionMemoryOn, !profilesReady else { return }
        profiles = DACProfiles.load(defaults); profilesReady = true
        if profiles.isEmpty { keepProfile() } else { loadProfile() }
    }

    /// Notes a change in the profile of the output in use.
    private func keepProfile() {
        guard profilesReady, !loadingProfile, let d = selectedDevice, !d.uid.isEmpty else { return }
        var p = currentProfile
        p.takesOver = profiles[d.uid]?.takesOver ?? d.isPluggedIn
        guard profiles[d.uid] != p else { return }
        profiles[d.uid] = p
        DACProfiles.save(profiles, defaults)
    }

    /// Aureon's headphone EQ off for one output, whether or not it is the one in use.
    func turnOffHeadphoneEQ(output uid: String) {
        if selectedDevice?.uid == uid { settings.rt.headphoneEQ.enabled = false; return }
        guard profiles[uid] != nil else { return }
        profiles[uid]?.headphoneEQ.enabled = false
        DACProfiles.save(profiles, defaults)
    }

    /// Puts the settings of the output in use in place; one that is new starts with the settings as they are, without DoP.
    private func loadProfile() {
        guard profilesReady, let d = selectedDevice, !d.uid.isEmpty else { return }
        let p = profiles[d.uid] ?? currentProfile.fresh(external: d.isPluggedIn)
        loadingProfile = true; skipRules = true
        exclusive = p.exclusive; followRate = p.followRate; volumeLimit = p.volumeLimit
        var s = settings
        s.dsd = p.dsd; s.dsdOutput = p.dsdOutput; s.upsampling = p.upsampling; s.rt.headphoneEQ = p.headphoneEQ
        settings = s
        loadingProfile = false; skipRules = false
        if profiles[d.uid] != p { profiles[d.uid] = p; DACProfiles.save(profiles, defaults) }
    }

    /// Whether the music moves to the output in use whenever it is plugged in.
    var outputTakesOver: Bool {
        get { selectedDevice.flatMap { profiles[$0.uid]?.takesOver } ?? false }
        set {
            guard let uid = selectedDevice?.uid, profiles[uid] != nil else { return }
            profiles[uid]?.takesOver = newValue
            DACProfiles.save(profiles, defaults)
        }
    }

    /// The output to use: the current one while it is there, else the system's, else any.
    nonisolated static func output(inUse: AudioDeviceID, present: [AudioDeviceID], systemDefault: AudioDeviceID?) -> AudioDeviceID {
        if inUse != 0, present.contains(inUse) { return inUse }
        if let d = systemDefault, present.contains(d) { return d }
        return present.first ?? 0
    }

    private func bindVolumeDevice() {
        volumeDevice = OutputDevice(id: deviceID == 0 ? nil : deviceID)
        let v = volumeDevice?.readVolume()
        hasVolume = v != nil
        volume = v ?? 0
        guard watchedVolume != volumeDevice?.id else { return }
        watchedVolume = volumeDevice?.id
        volumeWatch = volumeDevice.map { d in VolumeWatch(d, queue: .main) { [weak self] in MainActor.assumeIsolated { self?.volumeMoved() } } }
    }

    /// The volume keys or Control Center moved the output's volume: the slider shows it.
    private func volumeMoved() {
        guard hasVolume, let v = volumeDevice?.readVolume(), v != volume else { return }
        volume = v
    }

    var selectedDevice: OutputDeviceInfo? { devices.first { $0.id == deviceID } }

    // MARK: queue

    /// Adds files or folders to the queue; `play` starts the first of them at once (used by drag and drop).
    func add(urls: [URL], play start: Bool = false) {
        var found: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                let files = (e?.allObjects as? [URL] ?? []).filter { audioExtensions.contains($0.pathExtension.lowercased()) }
                found += files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            } else if audioExtensions.contains(u.pathExtension.lowercased()) {
                found.append(u)
            }
        }
        guard !found.isEmpty else { return }
        let entries = player.append(found.map(\.path))      // the engine reconciles this live, even while playing
        let byHand = !start && !items.isEmpty       // what starts an empty queue is the queue, not an addition to it
        let new = zip(entries, found).map { QueueItem(id: $0.id, url: $1, title: $1.deletingPathExtension().lastPathComponent, queued: byHand) }
        items += new
        for n in new.prefix(3) { requestMetadata(n.id) }
        originalOrder += new.map(\.id)
        if shuffle != .off && !start { reshuffle(keeping: nil) }
        if start, let first = new.first { play(first.id) }
    }

    /// "Add Music…" in the File menu: folders join the library, single files join the queue and start when nothing is playing.
    func addMusic(_ urls: [URL]) {
        var files: [URL] = []
        for u in urls {
            var folder: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &folder), folder.boolValue { library.addFolder(u) } else { files.append(u) }
        }
        let before = items.count
        add(urls: files)
        if items.count > before, !isActive, !djMode { play(items[before].id) }
    }

    /// A dropped playlist, when nothing playable came with it.
    static func listToImport(_ urls: [URL]) -> URL? {
        var folder: ObjCBool = false
        let playable = urls.contains { audioExtensions.contains($0.pathExtension.lowercased()) || (FileManager.default.fileExists(atPath: $0.path, isDirectory: &folder) && folder.boolValue) }
        return playable ? nil : urls.first { ["m3u", "m3u8", "csv", "xml", "json", "txt"].contains($0.pathExtension.lowercased()) }
    }

    /// Files or folders dropped on the window: the DJ console loads them on its decks; anywhere else the first one starts playing at once
    /// and the rest join the queue behind it.
    func handleDrop(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if djMode { dj.loadDropped(urls); return }
        if let list = Self.listToImport(urls) {
            AddonNav.shared.importFile = list
            AddonNav.shared.open(.playlistImport, self)
            return
        }
        let before = items.count
        add(urls: urls, play: true)
        if items.count == before { return }
        withAnimation(.easeOut(duration: 0.2)) { showDropToast = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { withAnimation(.easeOut(duration: 0.3)) { self.showDropToast = false } }
    }

    /// Live radio: the queue becomes this one station.
    func play(station: RadioStation) {
        let kept = Self.handAdded(items, playing: current?.id ?? pendingResume?.id)
        clear()
        guard let url = URL(string: station.url) else { return }
        let entries = player.append([station.url])
        var item = QueueItem(id: entries[0].id, url: url, title: station.name)
        item.artist = "Internet radio"; item.album = station.country ?? ""; item.genre = station.tags.first ?? ""
        item.isStream = true; item.station = station; item.locked = true
        item.artSource = station.favicon.map { .remote($0) } ?? .none
        items = [item]; lastQueueRev = player.queueRevision
        keep(kept, after: item.id)
        play(item.id)
        if let f = station.favicon { Task { if let img = await RemoteImages.shared.image(f, maxPixel: 128), let i = items.firstIndex(where: { $0.id == item.id }) { items[i].thumb = img } } }
        Task { await radio.directory.registerClick(station) }
    }

    /// A podcast episode replaces the queue.
    func playEpisode(_ path: String) {
        let kept = Self.handAdded(items, playing: current?.id ?? pendingResume?.id)
        clear()
        let entries = player.append([path])
        let item = QueueItem(id: entries[0].id, url: URL(fileURLWithPath: path, isDirectory: false), title: "Episode", remotePath: path).dressed()
        items = [item]; lastQueueRev = player.queueRevision
        keep(kept, after: item.id)
        play(item.id)
    }

    /// What to show for the current item: for radio the title comes from the stream's own metadata.
    var focusDisplay: (title: String, artist: String, detail: String)? {
        guard let it = focusItem else { return nil }
        guard it.isStream else { return (it.title, it.artist, [it.album, it.year.map(String.init), it.genre].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")) }
        let live = status.trackID == it.id ? status.live : nil
        let title = live?.title ?? it.title
        let station = live?.station ?? it.title
        let detail = ["Live radio", it.album.isEmpty ? nil : it.album, live?.bitrate.map { "\($0) kbps" }].compactMap { $0 }.joined(separator: "  ·  ")
        return (title, live?.title != nil ? station : "Internet radio", detail)
    }

    /// "Play": replace the queue with these tracks and start the first.
    func replaceQueue(with tracks: [TrackDTO]) {
        guard !tracks.isEmpty else { return }
        let kept = Self.handAdded(items, playing: current?.id ?? pendingResume?.id)
        clear()
        addTracks(tracks, play: true, keeping: kept)
    }

    /// The queue becomes these files and plays `start`, or the first of them.
    func replaceQueue(files: [URL], start: URL? = nil) {
        let found = files.filter { audioExtensions.contains($0.pathExtension.lowercased()) }
        guard !found.isEmpty else { return }
        let kept = Self.handAdded(items, playing: current?.id ?? pendingResume?.id)
        clear()
        let entries = player.append(found.map(\.path))
        items = zip(entries, found).map { QueueItem(id: $0.id, url: $1, title: $1.deletingPathExtension().lastPathComponent) }
        lastQueueRev = player.queueRevision
        originalOrder = items.map(\.id)
        for n in items.prefix(3) { requestMetadata(n.id) }
        guard let first = items.first(where: { $0.url == start }) ?? items.first else { return }
        keep(kept, after: first.id)
        if shuffle != .off { reshuffle(keeping: first.id) }
        play(first.id)
    }

    /// The songs that stay when something else is played.
    nonisolated static func handAdded(_ items: [QueueItem], playing: UUID?) -> [QueueItem] { items.filter { $0.queued && $0.id != playing } }

    /// Puts them right after the song that is about to start, in a queue that was just made.
    private func keep(_ kept: [QueueItem], after id: UUID) {
        guard !kept.isEmpty, let i = items.firstIndex(where: { $0.id == id }) else { return }
        player.insert(kept.map { QueueEntry(id: $0.id, path: $0.path) }, at: i + 1)
        items.insert(contentsOf: kept, at: i + 1); lastQueueRev = player.queueRevision
        originalOrder = items.map(\.id)
    }

    func clear() { leaveEpisode(); player.stop(); player.clearQueue(); started = false; items = []; originalOrder = []; metaQueue = []; metaSeen = []; resetStatus() }

    /// Clear queue, as the person asks for it: it can be taken back for a few seconds.
    func clearQueue() {
        guard !items.isEmpty else { return }
        let live = started && (status.state == .playing || status.state == .paused)
        let station = focusItem?.isStream == true       // live: there is no place to go back to
        let record = ClearedQueue(items: items, originalOrder: originalOrder, current: focusItem?.id,
                                  position: station ? 0 : live ? status.position : (pendingResume?.position ?? 0),
                                  duration: station ? 0 : live ? status.duration : (pendingResume?.duration ?? 0))
        pendingResume = nil; resumeOffer = nil
        clear()
        cleared = record
        show(Notice(title: "Queue cleared", undo: true), for: 8)
    }

    /// The songs and the place come back, paused.
    func undoClear() {
        guard let c = cleared, items.isEmpty else { return }
        dismissNotice()
        player.insert(c.items.map { QueueEntry(id: $0.id, path: $0.station?.url ?? $0.path) }, at: 0)
        items = c.items; originalOrder = c.originalOrder; lastQueueRev = player.queueRevision
        guard let item = items.first(where: { $0.id == c.current }) else { return }
        pendingResume = PendingResume(id: item.id, position: c.position, duration: c.duration, title: item.title, artist: item.artist)
        progress.update(position: c.position, duration: c.duration)
        requestMetadata(item.id, urgent: true)
    }

    private func show(_ n: Notice, for seconds: Double) {
        noticeEnd?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { notice = n }
        let end = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.dismissNotice() } }
        noticeEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: end)
    }

    private func dismissNotice() {
        noticeEnd?.cancel(); noticeEnd = nil; cleared = nil
        withAnimation(.easeOut(duration: 0.3)) { notice = nil }
    }

    private func reportFailures() {
        let failures = player.takeFailures()
        guard !failures.isEmpty else { return }
        let named = failures.map { f in (name: items.first { $0.id == f.id }?.title ?? ((f.path as NSString).lastPathComponent as NSString).deletingPathExtension, reason: f.reason) }
        cleared = nil
        show(Notice.failure(named, after: notice), for: 5)
    }

    private func resetStatus() { status = PlayerStatus(); progress.update(position: 0, duration: 0); objectWillChange.send() }

    func remove(ids: Set<UUID>) { player.remove(ids: ids); items.removeAll { ids.contains($0.id) } }
    func remove(at offsets: IndexSet) { remove(ids: Set(offsets.map { items[$0].id })) }
    func move(from: IndexSet, to: Int) { player.move(from: from, to: to); items.move(fromOffsets: from, toOffset: to) }
    /// Puts a song where another one is; the ones between make room.
    func moveInQueue(_ id: UUID, onto target: UUID) {
        guard id != target, let from = items.firstIndex(where: { $0.id == id }), let to = items.firstIndex(where: { $0.id == target }) else { return }
        move(from: IndexSet(integer: from), to: to > from ? to + 1 : to)
    }
    func moveInQueue(_ id: UUID, by step: Int) {
        guard let i = items.firstIndex(where: { $0.id == id }), items.indices.contains(i + step) else { return }
        moveInQueue(id, onto: items[i + step].id)
    }

    /// Reads tags and the embedded cover with Aureon's own parsers (AVFoundation fills gaps), then looks for a cover online when the file has none.
    private func loadMetadata(_ id: UUID) async {
        guard let item = items.first(where: { $0.id == id }), !item.locked, !item.isStream else { return }
        let tags = await MetadataEngine.load(path: item.path)
        let path = item.path
        let thumb = await Task.detached(priority: .utility) { () -> NSImage? in
            guard let pic = tags.picture else { return nil }
            // the cover is in hand now: keep it, so Now Playing and its colours never need to read this file's tags again
            if let s = ArtCache.Source.localFile(path), case .miss = ArtCache.shared.lookup(s) { ArtCache.shared.store(s, data: pic.data) }
            return ImageTools.nsImage(pic.data, maxPixel: 128)
        }.value
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        if let t = tags.title, !t.isEmpty { items[i].title = t }
        items[i].artist = tags.displayArtist ?? ""; items[i].albumArtist = tags.albumArtist ?? ""
        items[i].album = tags.album ?? ""; items[i].composer = tags.composer ?? ""; items[i].genre = tags.genre ?? ""
        items[i].year = tags.year; items[i].trackNumber = tags.trackNumber; items[i].trackTotal = tags.trackTotal
        if tags.picture != nil, let thumb { items[i].thumb = thumb; items[i].artSource = .embedded }
        else { items[i].artSource = .none }
        if items[i].artSource == .none { await fetchOnlineArt(id) }
    }

    private func fetchOnlineArt(_ id: UUID) async {
        guard fetchMissingArt, let i = items.firstIndex(where: { $0.id == id }), !items[i].album.isEmpty,
              ProcessInfo.processInfo.environment["AUREON_OFFLINE"] == nil else { return }
        let artist = items[i].albumArtist.isEmpty ? items[i].artist : items[i].albumArtist, album = items[i].album
        guard let data = await artFetcher.cover(artist: artist, album: album) else { return }
        let thumb = await Task.detached(priority: .utility) { ImageTools.nsImage(data, maxPixel: 128) }.value
        // every queued track of the same album shares the cover
        for k in items.indices where items[k].artSource == .none && items[k].album == album && (items[k].albumArtist.isEmpty ? items[k].artist : items[k].albumArtist) == artist {
            items[k].thumb = thumb; items[k].artSource = .fetched
        }
    }

    /// Runs the online lookup for tracks that were queued while the setting was off.
    func lookUpMissingArtwork() {
        for id in items.filter({ $0.artSource == .none }).map(\.id) { Task { await fetchOnlineArt(id) } }
    }

    // MARK: hero art

    private func refreshHero() {
        guard let item = focusItem, item.artSource != .unknown else {
            if focusItem == nil, hero.token != "" { hero = HeroArt(); heroLoading = "" }
            return
        }
        let token = "\(item.id.uuidString)|\(item.artSource)"
        guard token != hero.token, token != heroLoading else { return }
        heroLoading = token
        let path = item.path, source = item.artSource
        let artist = item.albumArtist.isEmpty ? item.artist : item.albumArtist, album = item.album
        let seed = album.isEmpty ? item.title : album
        let fetcher = artFetcher
        let cacheSource: ArtCache.Source? = switch source {
        case .embedded: ArtCache.Source.localFile(path)
        case .fetched: ArtCache.Source.fetched(artist: artist, album: album)
        case .remote(let u): ArtCache.Source.url(u)
        default: nil
        }
        let image: @Sendable (CGImage) -> NSImage = { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        Task {
            // From the cache this is one small JPEG and the stored palette (no tag parsing, no colour maths). Otherwise the cover is read, stored for
            // next time and its colours worked out, all off the main thread. Either way the interface keeps showing the previous look until the result
            // is there and then fades the new colours in, so changing track never waits for them.
            var result: (NSImage?, ArtPalette)? = await Task.detached(priority: .userInitiated) { () -> (NSImage?, ArtPalette)? in
                guard let s = cacheSource, let l = ArtCache.shared.loaded(s) else { return nil }
                return (image(l.picture), l.palette)
            }.value
            if result == nil {
                let data: Data? = switch source {
                case .embedded: await MetadataEngine.artwork(path: path)
                case .fetched: await fetcher.cached(artist: artist, album: album)
                case .remote(let u): await RemoteImageStore.shared.data(u)
                default: nil
                }
                result = await Task.detached(priority: .userInitiated) { () -> (NSImage?, ArtPalette) in
                    guard let data else { return (nil, ArtPalette.fallback(seed: seed)) }
                    if let s = cacheSource, let l = ArtCache.shared.ingest(s, data: data) { return (image(l.picture), l.palette) }
                    guard let cg = ImageTools.cgImage(data, maxPixel: ArtCache.largePixels) else { return (nil, ArtPalette.fallback(seed: seed)) }
                    return (image(cg), ArtPalette.extract(from: cg))
                }.value
            }
            guard heroLoading == token, let result else { return }
            withAnimation(.smooth(duration: 0.9)) { hero = HeroArt(token: token, image: result.0, palette: result.1) }
        }
    }

    private func analyzeIfNeeded(_ id: UUID?) {
        guard let id, let i = items.firstIndex(where: { $0.id == id }), items[i].analysis == nil, !items[i].analyzing, !items[i].isDSD, !items[i].isStream, !PodcastPath.isPodcast(items[i].path) else { return }
        items[i].analyzing = true
        let path = items[i].path
        Task.detached(priority: .utility) {
            let a = analyzeTrack(path: path)
            await MainActor.run { [weak self] in
                guard let self, let k = self.items.firstIndex(where: { $0.id == id }) else { return }
                self.items[k].analysis = a; self.items[k].analyzing = false
            }
        }
    }

    // MARK: transport

    var options: PlayerOptions {
        var o = PlayerOptions(); o.hog = exclusive; o.rateSwitch = followRate; o.deviceID = deviceID == 0 ? nil : deviceID
        o.tuning = system.quietMode ? system.quiet : nil
        if let f = zone.sinkFactory ?? cast.sinkFactory ?? speakers.sinkFactory(primary: deviceID, ceiling: volumeLimit) { o.sinkFactory = f }
        o.promoteEngineThread = system.promoteEngine
        if ProcessInfo.processInfo.environment["AUREON_NULLSINK"] != nil { o.sinkFactory = { _ in NullSink() } }
        o.ioCycleUsage = system.useCycleUsage ? Float(system.cycleUsage) : nil
        if ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil { dj.outputFactory = { core in let p = PullOutput(core: core, speed: 1); p.keep = false; return p } }      // snapshots make no sound
        return o
    }

    func play(_ id: UUID, at seconds: Double = 0, paused: Bool = false) {
        pendingResume = nil; resumeOffer = nil
        requestMetadata(id, urgent: true)
        if isActive && seconds == 0 { player.send(paused ? .jump(id) : .play(id)); return }
        started = true
        resetStatus()
        syncRemoteOptions()
        var o = options; o.startPaused = paused
        if o.hog { lastExclusiveStart = Date() }
        // an episode starts where it was left
        let from = seconds > 0 ? seconds : items.first { $0.id == id }.map { PodcastShelf.shared.resumePoint($0.path) } ?? 0
        lastStart = (id, from, paused)
        player.start(startID: id, startSeconds: from, options: o)
    }

    func togglePlay() {
        if isActive { player.send(.togglePause) }
        else if let p = pendingResume, items.contains(where: { $0.id == p.id }) { play(p.id, at: p.position) }
        else if let first = (current ?? items.first(where: { $0.id == status.trackID }) ?? items.first) { play(first.id) }
    }

    /// Device / exclusive / rate-follow changes need the device re-negotiated: resume at the same spot.
    func restartInPlace(paused: Bool = false, retry: Bool = false) {
        if isActive, let id = status.trackID, status.state != .idle { play(id, at: max(status.position, 0.0001), paused: paused || status.state == .paused) }
        // a song that is still opening has no place yet: the change counts for it too
        else if isActive || retry, let s = lastStart, items.contains(where: { $0.id == s.id }) { play(s.id, at: max(s.seconds, 0.0001), paused: paused || s.paused) }
    }

    private func tick() {
        let s = player.status
        // playback can also be started by a remote app: follow the engine, not just our own buttons
        let running = player.isRunning
        if running != started { started = running }
        if started || s.finished {
            let structural = !status.sameStructure(as: s)
            status = s
            if s.trackID != nil { lastStart = nil }
            progress.update(position: s.position, duration: s.duration)
            if structural { objectWillChange.send() }
        }
        if player.queueRevision != lastQueueRev { reconcileItems() }
        reportFailures()
        if cleared != nil, !items.isEmpty { dismissNotice() }       // something new is queued: taking the old queue back would throw it away
        refreshHero()
        followAlbumEffects()
        countPlay()
        trackEpisode()
        let episode = current.map { PodcastPath.isPodcast($0.path) } ?? false        // not a song: stays out of the listening history
        let heard = current.flatMap { $0.isStream || episode ? nil : $0 }
        PlayLog.shared.feed(id: heard?.id, path: heard?.path ?? "", title: heard?.title ?? "", artist: heard?.artist ?? "", album: heard?.album ?? "", duration: status.duration, playing: status.state == .playing)
        rememberSessionIfChanged()
        if started, s.trackID != metaFor { metaFor = s.trackID; if let id = s.trackID, let i = items.firstIndex(where: { $0.id == id }) { if items[i].queued { items[i].queued = false }; if !items[i].isStream { playedLog.note(path: items[i].path, title: items[i].title, artist: items[i].artist, album: items[i].album) }; requestMetadata(id, urgent: true); for k in 1...Self.artworkLookahead where i + k < items.count { requestMetadata(items[i + k].id) } } }
        if started, s.state == .playing || s.state == .paused { analyzeIfNeeded(s.trackID) }
        if started && s.trackID != lastDeepDiveID && tab == .deepDive { loadDeepDiveForCurrent() }
        let playing = started && s.state == .playing
        social.update(started && !episode ? nowPlayingInfo() : nil, position: s.position, playing: playing)
        SystemFeatures.tick(self)
    }

    // MARK: effects

    func editEffects(_ change: (inout EffectsSettings) -> Void) {
        var e = settings.rt.effects
        change(&e)
        settings.rt.effects = e
    }

    /// A setup that was chosen before needs no question when it comes back.
    private func putEffects(_ e: EffectsSettings) {
        guard settings.rt.effects != e else { return }
        skipRules = true; settings.rt.effects = e; skipRules = false
    }

    private func followAlbumEffects() {
        if let e = effects.follow(albumKey(of: focusItem)) { putEffects(e) }
    }

    private func albumKey(of item: QueueItem?) -> String? {
        guard let item, !item.isStream, !PodcastPath.isPodcast(item.path) else { return nil }
        let artist = item.albumArtist.isEmpty ? item.artist : item.albumArtist
        let text = artist + "\n" + item.album
        if let c = albumKeyCache, c.item == item.id, c.text == text { return c.key }
        let store = library.store
        let key = EffectsBook.albumKey(releaseID: store?.track(path: item.path)?.releaseID, artist: artist, album: item.album)
        if store != nil { albumKeyCache = (item.id, text, key) }
        return key
    }

    func setEffectsForAlbumOnly(_ on: Bool) {
        effects.cancelPending()
        putEffects(effects.setOnly(on, current: settings.rt.effects))
    }

    func choosePreset(_ p: EffectsPreset) {
        replaceEffects("Preset: \(p.name)") { $0 = p.setup }
    }

    func turnAllEffectsOff() {
        replaceEffects("All effects off") { $0.allOff() }
    }

    /// A change of the whole setup, which can be taken back for a few seconds.
    private func replaceEffects(_ title: String, _ change: (inout EffectsSettings) -> Void) {
        effects.cancelPending()
        let old = EffectsModel.Undo(setup: settings.rt.effects, slot: effects.slot)
        editEffects(change)
        if settings.rt.effects != old.setup { show(Notice(title: title, undo: true, effects: old), for: 8) }
    }

    func undoEffects(_ u: EffectsModel.Undo) {
        dismissNotice()
        putEffects(effects.restore(u))
    }

    /// Takes a song out of Liked Songs, which can be taken back for a few seconds.
    func unlike(_ t: TrackDTO) {
        guard collections.isLiked(t.path) else { return }
        collections.toggleLike(path: t.path)
        show(Notice(title: "Removed from Liked Songs", detail: t.title, undo: true, unliked: t), for: 8)
    }

    func undoUnlike(_ t: TrackDTO) {
        dismissNotice()
        collections.restoreLike(t)
    }

    // MARK: queue sync, now playing

    /// The engine's queue is the truth (a remote app may have edited it): bring the visible list in line.
    private func reconcileItems() {
        lastQueueRev = player.queueRevision
        let q = player.queue
        guard q.map(\.id) != items.map(\.id) else { return }
        var byID: [UUID: QueueItem] = [:]
        for i in items { byID[i.id] = i }
        let known = library.store?.tracks(paths: q.map(\.path)) ?? [:]
        var fresh: [UUID] = []
        items = q.map { e in
            if let i = byID[e.id] { return i }
            fresh.append(e.id)
            let url = URL(fileURLWithPath: e.path, isDirectory: false)
            let remote = RemoteMedia.isRemote(e.path) ? e.path : nil
            if let t = known[e.path] { return QueueItem(id: e.id, url: url, title: t.title, artist: t.artistLine, album: t.releaseTitle ?? "", remotePath: remote).dressed() }
            return QueueItem(id: e.id, url: url, title: url.deletingPathExtension().lastPathComponent, remotePath: remote)
        }
        _ = fresh                                   // covers load as their rows appear (see requestMetadata)
    }

    // MARK: remembering the session

    private var sessionMemoryOn: Bool {
        let e = ProcessInfo.processInfo.environment
        return e["AUREON_SNAPSHOT"] == nil && e["AUREON_TESTING"] == nil
    }

    /// Writes what Aureon should come back to (cheap, and only when something changed or every five seconds while it plays).
    func saveSession(force: Bool = false) {
        guard force || sessionMemoryOn, sessionRestored else { return }
        currentSessionRecord().save(defaults)
        defaults.set(items.filter(\.queued).map(\.path), forKey: Self.queuedKey)
    }
    private static let queuedKey = "aureon.queuedPaths"

    /// The session as it is now.
    func currentSessionRecord() -> SessionRecord {
        let cur = focusItem, idx = cur.flatMap { c in items.firstIndex { $0.id == c.id } }
        let live = started && (status.state == .playing || status.state == .paused)
        let pos = live ? status.position : (pendingResume?.position ?? 0), dur = live ? status.duration : (pendingResume?.duration ?? 0)
        return SessionRecord.make(items: items.map { ($0.path, $0.isStream) }, currentID: idx, position: pos, duration: dur, tab: tab, section: settingsSection,
                                  selectedID: library.selectedID, deviceUID: selectedDevice?.uid.isEmpty == false ? selectedDevice?.uid : nil,
                                  scroll: look.memory.rememberPage ? ScrollMemory.shared.all : [:], now: Date().timeIntervalSince1970)
    }

    private func rememberSessionIfChanged() {
        guard sessionMemoryOn, sessionRestored else { return }
        sessionTicks &+= 1
        let sig = SessionSignature(count: items.count, track: status.trackID, tab: tab, section: settingsSection, selected: library.selectedID)
        if sig != lastSessionSignature || (started && sessionTicks % 50 == 0) { lastSessionSignature = sig; saveSession() }
    }

    /// At launch: brings back the queue, the song and its place, the page and the output, as far as the settings say. Called once.
    func restoreSession() {
        guard !sessionRestored else { return }
        defer { sessionRestored = true; if sessionMemoryOn { tidyPodcasts() } }
        guard sessionMemoryOn else { return }
        guard let plan = SessionPlan.restore(SessionRecord.load(defaults), memory: look.memory, exists: { FileManager.default.fileExists(atPath: $0) }) else { beginProfiles(); return }
        apply(plan)
    }

    /// Carries out a restore: the output, the page, the queue (not started) and the song, ready at its place, or playing from it.
    func apply(_ plan: SessionRestore) {
        ScrollMemory.shared.all = plan.scroll
        if let uid = plan.deviceUID, let d = devices.first(where: { $0.uid == uid }), d.id != deviceID { deviceID = d.id }
        beginProfiles()
        if let t = plan.tab { if t == .cloud { go(.tab(t)) } else { tab = t } }
        if plan.tab != nil { settingsSection = plan.section; if let id = plan.selectedID, tab != .settings { library.selectedID = id } }
        guard !plan.paths.isEmpty else { return }
        let known = library.store?.tracks(paths: plan.paths) ?? [:]
        let entries = player.append(plan.paths)
        items = zip(entries, plan.paths).map { e, p in
            let url = URL(fileURLWithPath: p, isDirectory: false), remote = RemoteMedia.isRemote(p) ? p : nil
            if let t = known[p] { return QueueItem(id: e.id, url: url, title: t.title, artist: t.artistLine, album: t.releaseTitle ?? "", remotePath: remote).dressed() }
            return QueueItem(id: e.id, url: url, title: url.deletingPathExtension().lastPathComponent, remotePath: remote)
        }
        lastQueueRev = player.queueRevision
        originalOrder = items.map(\.id)
        if sessionMemoryOn {
            let byHand = Set(defaults.stringArray(forKey: Self.queuedKey) ?? [])
            for k in items.indices where k != plan.current && byHand.contains(items[k].path) { items[k].queued = true }
        }
        guard let i = plan.current, items.indices.contains(i) else { return }
        let item = items[i]
        let pending = PendingResume(id: item.id, position: plan.position, duration: plan.duration, title: item.title, artist: item.artist)
        requestMetadata(item.id, urgent: true)
        if plan.autoplay { play(item.id, at: plan.position); return }
        pendingResume = pending
        progress.update(position: plan.position, duration: plan.duration)
        if plan.offer { resumeOffer = pending }
    }

    /// The card's "Continue": plays from where it was left.
    func acceptResumeOffer() { if let p = resumeOffer { resumeOffer = nil; if items.contains(where: { $0.id == p.id }) { play(p.id, at: p.position) } } }
    /// The card's "Start fresh": the restored queue is put away.
    func declineResumeOffer() { resumeOffer = nil; pendingResume = nil; clear(); library.selectedID = nil; saveSession(force: true) }

    /// Adds library tracks to the queue (and optionally starts the first).
    func addTracks(_ tracks: [TrackDTO], play start: Bool, keeping kept: [QueueItem] = []) {
        guard !tracks.isEmpty else { return }
        let entries = player.append(tracks.map(\.path))
        var new = zip(entries, tracks).map { QueueItem(id: $0.id, url: URL(fileURLWithPath: $1.path, isDirectory: false), title: $1.title, artist: $1.artistLine, album: $1.releaseTitle ?? "", remotePath: RemoteMedia.isRemote($1.path) ? $1.path : nil).dressed() }
        if !start { for k in new.indices { new[k].queued = true } }
        items += new; lastQueueRev = player.queueRevision
        for n in new.prefix(3) { requestMetadata(n.id) }
        originalOrder += new.map(\.id)
        if let first = new.first { keep(kept, after: first.id) }
        if shuffle != .off { reshuffle(keeping: start ? new.first?.id : nil) }
        if start, let first = new.first { play(first.id) }
    }

    /// How much of a list goes into the queue when one song is clicked: a little history for Previous, plenty ahead. A whole library is never queued.
    nonisolated static let queueWindow = (before: 30, after: 470)
    nonisolated static func queueRange(count: Int, index: Int) -> Range<Int> {
        max(0, index - queueWindow.before)..<min(count, index + queueWindow.after + 1)
    }

    /// Replaces the queue with songs from `tracks` around `index` and starts the one at `index`. While something is playing the engine just jumps
    /// to the new queue (the output device is not torn down), so changing songs quickly stays instant.
    func play(tracks: [TrackDTO], at index: Int) {
        guard tracks.indices.contains(index) else { return }
        let range = Self.queueRange(count: tracks.count, index: index)
        let slice = Array(tracks[range]), start = index - range.lowerBound
        func item(_ e: QueueEntry, _ t: TrackDTO) -> QueueItem { QueueItem(id: e.id, url: URL(fileURLWithPath: t.path, isDirectory: false), title: t.title, artist: t.artistLine, album: t.releaseTitle ?? "", remotePath: RemoteMedia.isRemote(t.path) ? t.path : nil).dressed() }
        let kept = Self.handAdded(items, playing: current?.id ?? pendingResume?.id)
        if isActive {
            let entries = player.replace(with: slice.map(\.path), startAt: start)
            items = zip(entries, slice).map(item)
            lastQueueRev = player.queueRevision
            originalOrder = items.map(\.id)
            let first = items[start].id
            keep(kept, after: first)
            if shuffle != .off { reshuffle(keeping: first) }
            requestMetadata(first, urgent: true)
            for k in 1...Self.artworkLookahead where start + k < items.count { requestMetadata(items[start + k].id) }
            return
        }
        clear()
        let entries = player.append(slice.map(\.path))
        items = zip(entries, slice).map(item)
        lastQueueRev = player.queueRevision
        originalOrder = items.map(\.id)
        let first = items[start].id
        keep(kept, after: first)
        if shuffle != .off { reshuffle(keeping: first) }
        play(first)
    }

    // MARK: lazy tags and covers

    /// Reads a queued song's tags and cover when it is about to matter (playing soon, or its row is on screen), at most three at a time.
    /// How many of the songs after the current one have their tags and cover read ahead of time (one at a time, off the main thread, three at once at most).
    nonisolated static let artworkLookahead = 10

    /// Asks for the tags and covers of the songs that come next, so the lists on Now Playing (Up next, the neighbours of the carousel, the shelf) have
    /// their pictures by the time they are drawn. Cheap to call again: a song already asked for is not asked twice.
    func prefetchUpcomingArtwork(limit: Int = PlayerModel.artworkLookahead) {
        for it in NPQueue.upNext(items, current: current?.id ?? focusItem?.id, limit: limit) { requestMetadata(it.id) }
    }

    /// Which songs have been asked for (for tests).
    var artworkRequested: Set<UUID> { metaSeen }

    func requestMetadata(_ id: UUID, urgent: Bool = false) {
        if let i = items.firstIndex(where: { $0.id == id }), PodcastPath.isPodcast(items[i].path) {       // its name comes from the shelf, only the cover is fetched
            if items[i].thumb == nil, metaSeen.insert(id).inserted { loadEpisodeCover(id) }
            return
        }
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].artSource == .unknown, !items[i].locked, !items[i].isStream else { return }
        if metaSeen.contains(id) {
            if urgent, let k = metaQueue.firstIndex(of: id) { metaQueue.remove(at: k); metaQueue.insert(id, at: 0) }
            return
        }
        metaSeen.insert(id)
        if urgent { metaQueue.insert(id, at: 0) } else { metaQueue.append(id) }
        pumpMetadata()
    }

    private func pumpMetadata() {
        while metaRunning < 3, !metaQueue.isEmpty {
            let id = metaQueue.removeFirst()
            metaRunning += 1
            Task { await loadMetadata(id); metaRunning -= 1; pumpMetadata() }
        }
    }

    /// Queues songs right after the one that is playing.
    func playNext(_ tracks: [TrackDTO]) {
        guard !tracks.isEmpty else { return }
        let at = (items.firstIndex { $0.id == focusItem?.id } ?? -1) + 1          // a queue restored at launch has a song waiting, though nothing plays yet
        let entries = player.insert(tracks.map(\.path), at: at)
        var new = zip(entries, tracks).map { QueueItem(id: $0.id, url: URL(fileURLWithPath: $1.path, isDirectory: false), title: $1.title, artist: $1.artistLine, album: $1.releaseTitle ?? "", remotePath: RemoteMedia.isRemote($1.path) ? $1.path : nil).dressed() }
        for k in new.indices { new[k].queued = true }
        items.insert(contentsOf: new, at: min(at, items.count)); lastQueueRev = player.queueRevision
        originalOrder += new.map(\.id)
        for n in new.prefix(3) { requestMetadata(n.id) }
    }

    // MARK: shuffle

    /// Turns shuffle on, off or switches between normal and smart.
    private func applyShuffle(from old: ShuffleMode) {
        if shuffle == .off {
            let order = Shuffler.restore(current: items.map(\.id), original: originalOrder)
            player.setOrder(order)
            return
        }
        if old == .off { originalOrder = items.map(\.id) }
        reshuffle(keeping: nil)
    }

    /// Shuffles what is still to come; the playing song and everything already played stay where they are. `keeping` forces one song to be first of the rest.
    private func reshuffle(keeping first: UUID?) {
        let ids = items.map(\.id)
        guard ids.count > 1 else { return }
        let curID = first ?? (isActive ? status.trackID : nil)
        let curIndex = curID.flatMap { ids.firstIndex(of: $0) } ?? -1
        let head = first != nil ? [] : Array(ids[0..<max(0, curIndex)])               // played songs
        let cur = first ?? (curIndex >= 0 ? ids[curIndex] : nil)
        var rest = ids.filter { !head.contains($0) && $0 != cur }
        // songs added by hand are not shuffled: they come next, in their own order
        let byHand = Set(items.filter(\.queued).map(\.id))
        let waiting = cur == nil ? [] : rest.filter(byHand.contains)
        if !waiting.isEmpty { rest.removeAll(where: byHand.contains) }
        let ahead = head + (cur.map { [$0] } ?? []) + waiting
        let others = rest
        let mode = shuffle
        switch mode {
        case .off: return
        case .normal:
            var rng = SystemRandomNumberGenerator()
            player.setOrder(ahead + Shuffler.normal(others, using: &rng))
        case .smart:
            let paths = Dictionary(items.map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a })
            let store = library.store
            let wanted = Set(ids)
            Task {
                let order: [UUID] = await Task.detached(priority: .userInitiated) {
                    let known = store?.tracks(paths: Array(paths.values)) ?? [:]
                    func cand(_ id: UUID) -> ShuffleCandidate {
                        let path = paths[id] ?? ""
                        let t = known[path]
                        return ShuffleCandidate(id: id, path: path, artist: LibraryStore.fold(t?.primaryArtistLine.split(separator: ",").first.map(String.init) ?? ""), album: t?.releaseID ?? "", genres: t?.genres ?? [], year: t?.year,
                                                liked: t?.isLiked ?? false, playCount: t?.playCount ?? 0, lastPlayedAt: t?.lastPlayedAt, analysis: AnalysisCache.shared.cached(path: path))
                    }
                    var rng = SystemRandomNumberGenerator()
                    return ahead + Shuffler.smart(others.map(cand), start: cur.map(cand), using: &rng).filter { $0 != cur }
                }.value
                // apply only if the queue is still the one we shuffled and balanced shuffle is still on
                guard shuffle == mode, Set(items.map(\.id)) == wanted else { return }
                player.setOrder(order)
            }
        }
    }

    /// Counts a play once a song has been heard for ten seconds (feeds Balanced Shuffle and “most played”).
    private func countPlay() {
        guard started, status.state == .playing, status.position > 10, let id = status.trackID, countedPlay != id, let item = items.first(where: { $0.id == id }), !item.isStream else { return }
        countedPlay = id
        library.store?.recordPlay(path: item.path)
    }

    func nowPlayingInfo() -> NowPlayingInfo? {
        guard started, status.state == .playing || status.state == .paused, let item = items.first(where: { $0.id == status.trackID }), let raw = status.sourceInfo else { return nil }
        var lib = trackCache[item.id]
        if lib == nil && !notInLibrary.contains(item.id) {
            lib = library.store?.track(path: item.path)
            if let l = lib { trackCache[item.id] = l } else { notInLibrary.insert(item.id) }
        }
        var n = NowPlayingInfo(id: item.id.uuidString, title: lib?.title ?? item.title, artist: lib?.artistLine ?? item.artist, album: lib?.releaseTitle ?? item.album)
        n.duration = status.duration; n.codec = raw.codec; n.bitDepth = raw.sourceBits; n.sampleRate = raw.sampleRate
        n.mbRecordingID = lib?.mbRecordingID; n.trackNumber = lib?.trackNumber
        if deepDive.loadedKey == item.id.uuidString { n.coverURL = deepDive.coverURL }
        return n
    }

    func loadDeepDiveForCurrent(force: Bool = false) {
        if ProcessInfo.processInfo.environment["AUREON_DEMO"] != nil { return }          // demo mode keeps its sample data
        guard let item = current else { deepDive.reset(); lastDeepDiveID = nil; return }
        lastDeepDiveID = item.id
        var mbid = library.store?.track(path: item.path)?.mbRecordingID
        if mbid == nil { mbid = TagReader.read(path: item.path).first("MUSICBRAINZ_TRACKID").flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces))?.uuidString.lowercased() } }
        deepDive.load(path: item.path, recordingID: mbid, key: item.id.uuidString, acoustID: social.settings.acoustIDKey, fpcalc: social.settings.fpcalcPath, force: force)
    }

    /// The analyser runs on Now Playing, wherever the front panel shows its meters, for the notch glow and the full-screen looks.
    func updateAnalysisActivity() { player.analysis.setActive((tab == .player || PlayerBar.shape(theme, layout.bar) == .frontPanel) && visualizerEnabled || notchGlowListens || fullScreenOpen || fullScreenPreview) }

    // MARK: remote control

    private func makeRemoteController() -> RemoteController {
        let name = social.settings.remoteName.isEmpty ? (Host.current().localizedName ?? "Aureon") : social.settings.remoteName
        return RemoteController(player: player, library: library.store ?? (try! LibraryStore()), options: options, name: name, allowedRoots: library.folders)
    }

    private func applyRemote(_ enabled: Bool, _ port: Int, _ name: String) {
        if ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil { return }
        if enabled { remote.start(port: UInt16(clamping: port), name: name) } else { remote.stop() }
    }

    func syncRemoteOptions() { remote.controller?.playerOptions = options }

    // MARK: plugins

    func addPlugin(_ info: PluginInfo) {
        Task {
            do {
                let unit = try await DSPChain.instantiate(info)
                hosted.append(HostedPlugin(info: info, unit: unit))
                observeParameters(of: hosted[hosted.count - 1])
                settings.dsp.enabled = true; dspModel.draft.enabled = true
                dspModel.notePluginsChanged()
                player.setPlugins(hosted.map(\.unit))
                pluginError = nil
            } catch { pluginError = "Could not load \(info.name): \(error.localizedDescription)" }
        }
    }

    func removePlugin(_ id: UUID) {
        pluginWindows[id]?.close(); pluginWindows[id] = nil
        if let h = hosted.first(where: { $0.id == id }), let t = parameterTokens[id] { h.unit.auAudioUnit.parameterTree?.removeParameterObserver(t); parameterTokens[id] = nil }
        hosted.removeAll { $0.id == id }
        dspModel.notePluginsChanged()
        player.setPlugins(hosted.map(\.unit))
    }

    /// Notices when the user turns a knob inside a plug-in's own window, so the profile knows it has unsaved changes.
    func observeParameters(of p: HostedPlugin) {
        guard let tree = p.unit.auAudioUnit.parameterTree else { return }
        parameterTokens[p.id] = tree.token(byAddingParameterObserver: { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.dspModel.notePluginsChanged() } }
        })
    }

    func movePlugin(from: IndexSet, to: Int) { hosted.move(fromOffsets: from, toOffset: to); dspModel.notePluginsChanged(); player.setPlugins(hosted.map(\.unit)) }

    /// Opens a plug-in's own window. The window can be resized; a plug-in whose view is bigger than the screen (or than the window) scrolls.
    func openPluginUI(_ p: HostedPlugin) {
        if let w = pluginWindows[p.id] { w.makeKeyAndOrderFront(nil); return }
        let title = "\(p.info.manufacturer) \(p.info.name)"
        p.unit.auAudioUnit.requestViewController { [weak self] vc in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let w: NSWindow
                    if let vc { w = PluginWindowFactory.window(title: title, custom: vc) }
                    else {
                        // No custom UI (typical for AUv2): the system's generic parameter view, which lists every parameter and scrolls
                        let generic = AUGenericView(audioUnit: p.unit.audioUnit)
                        generic.showsExpertParameters = true
                        w = PluginWindowFactory.window(title: title, generic: generic)
                    }
                    w.makeKeyAndOrderFront(nil)
                    self.pluginWindows[p.id] = w
                }
            }
        }
    }

    // MARK: diagnostics

    func runDiagnostics() {
        guard !diagRunning else { return }
        diagRunning = true; diagSteps = []
        var o = DiagOptions()
        o.deviceID = deviceID == 0 ? nil : deviceID
        o.testHog = diagHog || diagInteger; o.testIntegerFormats = diagInteger; o.testRates = diagRates; o.ioSeconds = diagSeconds
        // Playback holds the device; diagnostics that change device state need it idle.
        if isActive && (o.testHog || o.testRates) { player.stop(); started = false }
        Task.detached {
            let report = HardwareDiagnostics.run(o) { step in
                DispatchQueue.main.async { MainActor.assumeIsolated { self.diagSteps.append(step) } }
            }
            await MainActor.run { self.lastReport = report; self.diagRunning = false }
        }
    }

    func exportDiagnostics() {
        guard let r = lastReport else { return }
        let p = NSSavePanel(); p.nameFieldStringValue = "aureon-diagnostics.json"; p.allowedContentTypes = [.json]
        if p.runModal() == .OK, let url = p.url {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
            try? enc.encode(r).write(to: url)
        }
    }
}
