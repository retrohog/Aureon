import SwiftUI

// The setup shown once on a fresh install: its steps, what each choice does and the flag that keeps it from coming back.

enum SetupStep: Int, CaseIterable {
    case look, music, output, nowPlaying, rail, done

    var title: String {
        switch self {
        case .look: "Make it yours"
        case .music: "Where is your music?"
        case .output: "What do you listen on?"
        case .nowPlaying: "How should a song look?"
        case .rail: "What belongs on the side?"
        case .done: "You're set"
        }
    }

    var blurb: String {
        switch self {
        case .look: "Pick a theme. You can change everything here later in Settings."
        case .music: "Aureon reads the folder in the background. Your files are never moved or changed."
        case .output: "Aureon remembers settings for each device and brings them back when you plug it in."
        case .nowPlaying: "This is the full window you get when you click the cover."
        case .rail: "Choose the buttons you want. Drag them into order later, or pin a playlist."
        case .done: "Two extras if you use them. Both can wait."
        }
    }

    var position: String { "Step \(rawValue + 1) of \(Self.allCases.count)" }
}

enum SetupTextSize: String, CaseIterable {
    case small = "Small", normal = "Normal", large = "Large"
    var scale: Double { switch self { case .small: 0.9; case .normal: 1; case .large: 1.15 } }
    static func nearest(_ scale: Double) -> SetupTextSize { allCases.min { abs($0.scale - scale) < abs($1.scale - scale) } ?? .normal }
}

@MainActor
final class SetupModel: ObservableObject {
    nonisolated static let flagKey = "aureon.setup.done"
    /// Tests and snapshots never read or write the person's own preference.
    nonisolated static var persists: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["AUREON_TESTING"] == nil && env["AUREON_SNAPSHOT"] == nil
    }
    static let shared = SetupModel(defaults: SetupModel.persists ? .standard : nil)
    /// Decided in `runGUI`, before this launch has written a preference or made the library.
    nonisolated(unsafe) static var freshAtLaunch = false

    /// A fresh install has no flag, no library and not one saved preference of ours (every earlier version saved its theme at launch).
    nonisolated static func shouldShow(done: Bool, keys: [String], libraryExists: Bool) -> Bool {
        !done && !libraryExists && !keys.contains { $0.hasPrefix("aureon.") }
    }

    nonisolated static func checkAtLaunch() {
        guard persists else { return }
        let d = UserDefaults.standard
        freshAtLaunch = shouldShow(done: d.bool(forKey: flagKey), keys: Array(d.dictionaryRepresentation().keys),
                                   libraryExists: FileManager.default.fileExists(atPath: LibraryStore.defaultURL.path))
        // after the check above, which looks for anything saved, and before the model reads its settings
        NewLook.apply(to: d)
    }

    static var musicFolder: URL? { FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first }

    let defaults: UserDefaults?
    @Published private(set) var shown = false
    @Published private(set) var step = SetupStep.look
    @Published var musicChosen = false
    @Published var serverChosen = false
    private(set) var wall: CoverWallModel?
    /// Replaceable, so tests leave the library alone.
    var addMusic: @MainActor (URL, PlayerModel) -> Void = { url, m in m.library.addFolder(url) }

    init(defaults: UserDefaults?) { self.defaults = defaults }

    func presentIfFresh(_ fresh: Bool) {
        if fresh, defaults?.bool(forKey: Self.flagKey) != true { present() }
    }

    /// Also "Run setup again". The flag is set now, so every way out (the window closing included) leaves it set.
    func present() {
        defaults?.set(true, forKey: Self.flagKey)
        step = .look
        musicChosen = false
        serverChosen = false
        if wall == nil { wall = CoverWallModel() }
        shown = true
    }

    func back() { step = SetupStep(rawValue: step.rawValue - 1) ?? step }

    func next(_ m: PlayerModel) {
        if step == .music, musicChosen, let folder = Self.musicFolder { addMusic(folder, m) }
        if let after = SetupStep(rawValue: step.rawValue + 1) { step = after } else { finish(m) }
    }

    /// Closes the setup and goes to the page that was asked for in it, if any.
    func finish(_ m: PlayerModel, then target: NavTarget? = nil) {
        let destination = target ?? (serverChosen ? .settings(.cloud) : nil)
        close()
        if let destination { m.go(destination) }
    }

    /// Skip setup: nothing more is changed.
    func close() {
        shown = false
        wall?.update(moving: false)
        wall = nil
    }
}
