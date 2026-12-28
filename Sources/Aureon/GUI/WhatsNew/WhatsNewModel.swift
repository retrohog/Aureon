import AppKit

// The short screen shown once after an update: what each version brought and when it is due.

struct WhatsNewItem {
    let symbol, name, line: String
}

@MainActor
final class WhatsNewModel: ObservableObject {
    static let shared = WhatsNewModel()
    nonisolated static let seenKey = "aureon.whatsnew.seen"
    /// Decided in `runGUI`, with the setup's flag as it was before this launch.
    nonisolated(unsafe) static var dueAtLaunch = false

    /// One list per major.minor.
    nonisolated static let news: [String: [WhatsNewItem]] = [
        "1.1": [
            WhatsNewItem(symbol: "play.display", name: "Full screen", line: "Your music fills the display. The button is in the player bar."),
            WhatsNewItem(symbol: "text.badge.plus", name: "Playlist import", line: "Paste a Spotify or Apple Music link and get the missing songs too."),
            WhatsNewItem(symbol: "quote.bubble", name: "Lyrics", line: "Big on the full screen, in the size you choose."),
            WhatsNewItem(symbol: "list.bullet", name: "Queue", line: "Songs you add stay when you play something else."),
        ],
        "1.2": [
            WhatsNewItem(symbol: "waveform.path.badge.plus", name: "Effects", line: "Reverb, echo, 8D, slowed or sped up. Keep a setup for one album."),
            WhatsNewItem(symbol: "headphones", name: "My gear", line: "Open EQ files and save an EQ into supported USB DACs."),
            WhatsNewItem(symbol: "hifispeaker.2", name: "Several speakers", line: "One volume moves them all together."),
        ],
    ]

    nonisolated static var running: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    nonisolated static func series(_ version: String) -> String? {
        guard let v = AppVersion(version) else { return nil }
        let n = v.numbers + [0]
        return "\(n[0]).\(n[1])"
    }

    /// `updating`: the setup had been done before this launch. Anyone else gets the setup instead.
    nonisolated static func isDue(running: String?, seen: String?, updating: Bool, news: Set<String>) -> Bool {
        guard updating, let now = running.flatMap(series), news.contains(now), let new = AppVersion(now) else { return false }
        guard let old = seen.flatMap(series).flatMap({ AppVersion($0) }) else { return true }
        return old < new
    }

    nonisolated static func checkAtLaunch(updating: Bool) {
        guard SetupModel.persists, let running else { return }
        let d = UserDefaults.standard
        dueAtLaunch = isDue(running: running, seen: d.string(forKey: seenKey), updating: updating, news: Set(news.keys))
        if !updating { d.set(running, forKey: seenKey) }
    }

    @Published private(set) var up = false

    func presentIfDue() {
        if Self.dueAtLaunch { present() }
    }

    func present() { up = true }

    func close() { up = false }

    /// Written once the screen has really been in front of somebody.
    func seen() {
        Self.dueAtLaunch = false
        if SetupModel.persists, let running = Self.running { UserDefaults.standard.set(running, forKey: Self.seenKey) }
    }

    /// The running version's list; asked for from the menu in a version without one, the newest.
    var items: [WhatsNewItem] {
        if let s = Self.running.flatMap(Self.series), let list = Self.news[s] { return list }
        return Self.news.max { $0.key.compare($1.key, options: .numeric) == .orderedAscending }?.value ?? []
    }

    func openAllChanges() {
        let page = "https://github.com/retrohog/Aureon/releases" + (Self.running.map { "/tag/v" + $0 } ?? "")
        if let url = URL(string: page) { NSWorkspace.shared.open(url) }
    }
}
