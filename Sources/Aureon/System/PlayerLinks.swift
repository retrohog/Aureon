import Foundation

// aureon:// links, for the "Open URLs" action of Apple's Shortcuts, for scripts and for launchers. They do what the buttons on screen do and nothing more.

enum PlayerLink: Equatable {
    case toggle, resume, pause, next, previous
    case playlist(String), find(String)
    /// Minutes until the music pauses; 0 turns the timer off.
    case sleep(Int)

    /// aureon://toggle, resume, pause, next, previous, playlist?name=…, play?name=…, sleep?minutes=…
    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "aureon", let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func value(_ key: String) -> String? {
            guard let v = c.queryItems?.first(where: { $0.name == key })?.value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty, v.count <= 200 else { return nil }
            return v
        }
        switch c.host?.lowercased() {
        case "toggle": self = .toggle
        case "resume": self = .resume
        case "pause": self = .pause
        case "next": self = .next
        case "previous": self = .previous
        case "playlist":
            guard let n = value("name") else { return nil }
            self = .playlist(n)
        case "play":
            guard let n = value("name") else { return nil }
            self = .find(n)
        case "sleep":
            guard let m = value("minutes").flatMap({ Int($0) }), (0...600).contains(m) else { return nil }
            self = .sleep(m)
        default: return nil
        }
    }

    /// The index of the best name: the same one, else one that starts with the words, else one that contains them. Case and accents do not matter.
    static func best(_ query: String, in names: [String]) -> Int? {
        func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines) }
        let q = fold(query)
        guard !q.isEmpty else { return nil }
        let folded = names.map(fold)
        return folded.firstIndex(of: q) ?? folded.firstIndex { $0.hasPrefix(q) } ?? folded.firstIndex { $0.contains(q) }
    }

    @MainActor func run(_ m: PlayerModel) {
        guard !m.djMode else { return }
        switch self {
        case .toggle: SystemActions.toggle()
        case .resume: SystemActions.play()
        case .pause: SystemActions.pause()
        case .next: SystemActions.next()
        case .previous: SystemActions.previous()
        case .sleep(let n): if n == 0 { SleepTimer.shared.cancel(m) } else { SleepTimer.shared.start(.minutes(n), m) }
        case .playlist(let name):
            guard let store = m.library.store else { return }
            let lists = store.playlists()
            guard let i = Self.best(name, in: lists.map(\.name)) else { return }
            Self.play(store.playlistTracks(id: lists[i].id), m)
        case .find(let name):
            guard let store = m.library.store else { return }
            let found = store.search(name, limit: 50)
            if let i = Self.best(name, in: found.releases.map(\.title)) { Self.play(store.tracks(releaseID: found.releases[i].id), m) }
            else if let i = Self.best(name, in: found.parties.map(\.name)) { Self.play(store.tracks(partyID: found.parties[i].id, limit: 500), m) }
        }
    }

    @MainActor private static func play(_ tracks: [TrackDTO], _ m: PlayerModel) {
        if !tracks.isEmpty { m.play(tracks: tracks, at: 0) }
    }
}
