import SwiftUI

/// Setting up Jellyfin and Plex servers, and browsing what is on them.
@MainActor
final class MediaServerModel: ObservableObject {
    static let shared = MediaServerModel()

    @Published private(set) var servers: [MediaServerProfile] = []
    @Published var draft: MediaServerProfile?
    @Published var secret = ""                          // Jellyfin: password. Plex: token.
    @Published private(set) var testing = false
    @Published private(set) var testResult: String?
    @Published private(set) var testOK = false
    @Published private(set) var importing: String?
    @Published private(set) var progress: (done: Int, total: Int) = (0, 0)
    @Published private(set) var report: String?
    @Published private(set) var reportIsError = false

    // browsing
    @Published private(set) var browsing: MediaServerProfile?
    @Published var kind = MediaGroup.Kind.artist { didSet { if kind != oldValue { stack = []; searchText = ""; load() } } }
    @Published var searchText = ""
    @Published private(set) var stack: [MediaGroup] = []
    @Published private(set) var groups: [MediaGroup] = []
    @Published private(set) var tracks: [MediaTrack] = []
    @Published private(set) var loading = false
    @Published private(set) var browseError: String?

    let registry = MediaServerRegistry.shared
    private var cancelFlag = RipModel.Atomic2()
    private var generation = 0

    private init() { servers = MediaServerRegistry.shared.profiles }

    func reload() { servers = registry.profiles }

    // MARK: editing

    func new(_ kind: MediaServerKind) { var p = MediaServerProfile(); p.kind = kind; draft = p; secret = ""; testResult = nil }
    func edit(_ p: MediaServerProfile) { draft = p; secret = ""; testResult = nil }
    func cancelEdit() { draft = nil; secret = ""; testResult = nil }

    /// A stored token is reused only while the address and the user name stay as they were, so it is never sent to another server.
    private func keepsSignIn(_ d: MediaServerProfile) -> Bool {
        guard let old = registry.profile(d.id) else { return false }
        return old.url == d.url && old.username == d.username && registry.secrets.has(old.secretAccount)
    }

    var problem: String? {
        guard let d = draft else { return nil }
        if d.name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give this server a name." }
        if d.url.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter the server address." }
        do { _ = try MediaServerAddress.url(d.url) } catch MediaServerError.insecure { return MediaServerError.insecure.errorDescription } catch { return "The address should look like https://music.example.com or http://192.168.1.20:8096" }
        if d.kind == .jellyfin, d.username.isEmpty { return "Enter the user name." }
        if secret.isEmpty && !keepsSignIn(d) { return d.kind == .jellyfin ? "Enter the password." : "Enter the access token." }
        return nil
    }

    /// Signs in (Jellyfin) or checks the token (Plex), then saves. Nothing is saved when the server refuses.
    func save() {
        guard let current = draft, problem == nil, !testing else { return }
        let typed = secret, registry = registry, keep = keepsSignIn(current) && typed.isEmpty
        testing = true; testResult = nil
        Task {
            var d = current
            do {
                var token: String?
                if !keep {
                    switch d.kind {
                    case .jellyfin:
                        let r = try await JellyfinClient.signIn(urlString: d.url, username: d.username, password: typed, device: registry.deviceID, http: registry.http)
                        token = r.token; d.userID = r.userID
                    case .plex:
                        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                        _ = try await PlexClient(urlString: d.url, token: t, device: registry.deviceID, http: registry.http).ping()
                        token = t
                    }
                }
                // the form may have been closed while the server was answering
                if self.draft?.id == d.id {
                    registry.save(d, token: token)
                    self.draft = nil; self.secret = ""; self.reload()
                }
            } catch { self.testOK = false; self.testResult = error.localizedDescription }
            self.testing = false
        }
    }

    func test(_ p: MediaServerProfile) {
        guard !testing else { return }
        testing = true; report = nil
        let registry = registry
        Task {
            do { let s = try await registry.client(for: p).ping(); self.reportIsError = false; self.report = "Connected to \(s)." }
            catch { self.reportIsError = true; self.report = error.localizedDescription }
            self.testing = false
        }
    }

    // MARK: importing

    func importServer(_ p: MediaServerProfile, library: LibraryModel) {
        guard importing == nil, let store = library.store else { return }
        importing = p.id; report = nil; progress = (0, 0); cancelFlag.value = false
        let reg = registry, flag = cancelFlag
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let r = try MediaServerImporter.run(profile: p, registry: reg, store: store, progress: { d, t in Task { @MainActor in self?.progress = (d, t) } }, cancelled: { flag.value })
                _ = store.normalizeArtists()
                await MainActor.run {
                    guard let self else { return }
                    self.importing = nil; self.reportIsError = false
                    self.report = flag.value ? "Stopped after \(r.songs) tracks." : "\(r.songs) tracks" + (r.removed > 0 ? ", \(r.removed) removed" : "") + (r.skipped > 0 ? "; \(r.skipped) left out (a format that cannot be streamed)" : "") + "."
                    library.refresh(); library.onLibraryChanged?()
                }
            } catch { await MainActor.run { self?.importing = nil; self?.reportIsError = true; self?.report = error.localizedDescription } }
        }
    }

    func cancelImport() { cancelFlag.value = true }

    func remove(_ p: MediaServerProfile, library: LibraryModel) {
        guard importing == nil else { return }
        if let store = library.store { _ = store.removeTracks(under: p.kind.scheme + p.id, keeping: []) }
        if browsing?.id == p.id { close() }
        registry.remove(p); reload()
        library.refresh(); library.onLibraryChanged?()
    }

    // MARK: browsing

    func browse(_ p: MediaServerProfile) { browsing = p; stack = []; searchText = ""; if kind == .artist { load() } else { kind = .artist } }
    func close() { generation += 1; browsing = nil; groups = []; tracks = []; stack = []; loading = false; browseError = nil }
    func open(_ g: MediaGroup) { stack.append(g); load() }
    func back() { if !stack.isEmpty { stack.removeLast(); load() } }

    /// Loads what the current place shows: a search, an artist's albums, an album or playlist, or the top list.
    func load() {
        guard let p = browsing else { return }
        generation += 1
        let mine = generation, registry = registry, open = stack.last, kind = kind
        let query = stack.isEmpty ? searchText.trimmingCharacters(in: .whitespaces) : ""
        loading = true; browseError = nil; groups = []; tracks = []
        Task {
            do {
                let client = try registry.client(for: p)
                var found = MediaSearch()
                if let open {
                    if open.kind == .artist { found.groups = try await client.albums(ofArtist: open.id) }
                    else { found.tracks = try await client.tracks(in: open) }
                } else if !query.isEmpty { found = try await client.search(query) }
                else { found.groups = try await client.groups(kind) }
                guard mine == self.generation else { return }
                self.groups = found.groups; self.tracks = found.tracks
            } catch {
                guard mine == self.generation else { return }
                self.browseError = error.localizedDescription
            }
            self.loading = false
        }
    }

    /// Plays the shown list from `first` on. The tracks played are added to the library.
    func play(from first: MediaTrack, player: PlayerModel) {
        guard let p = browsing, let store = player.library.store, let i = tracks.firstIndex(where: { $0.id == first.id }) else { return }
        let paths = MediaServerImporter.add(Array(tracks[i...].prefix(500)), profile: p, registry: registry, store: store)
        let found = store.tracks(paths: paths)
        let list = paths.compactMap { found[$0] }
        guard !list.isEmpty else { return }
        player.replaceQueue(with: list)
        player.library.refresh(); player.library.onLibraryChanged?()
    }
}

/// The server cards on the Cloud page.
struct MediaServerSection: View {
    @ObservedObject private var s = MediaServerModel.shared
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let d = s.draft { editor(d) }
            ForEach(s.servers) { card($0) }
            addCard
            if s.browsing != nil { MediaServerBrowser() }
        }
        .onAppear { s.reload() }
    }

    private var addCard: some View {
        Card(title: "Jellyfin and Plex", subtitle: "Music from your own media server") {
            HStack(spacing: 12) {
                RuleButton(title: "Add Jellyfin…", symbol: "plus") { s.new(.jellyfin) }
                RuleButton(title: "Add Plex…", symbol: "plus") { s.new(.plex) }
            }
            if let r = s.report { Note(text: r, color: s.reportIsError ? .red : .green) }
            Note(text: "Aureon plays the original files and never asks the server to transcode. Formats it cannot stream, such as Ogg, Opus, WMA and DSD, are left out.")
        }
    }

    private func card(_ p: MediaServerProfile) -> some View {
        Card(title: p.name, subtitle: "\(p.kind.title) · \(p.url)") {
            HStack(spacing: 12) {
                if s.importing == p.id {
                    ProgressView(value: Double(s.progress.done), total: Double(max(1, s.progress.total))).frame(width: 180)
                    Text("\(s.progress.done) of \(s.progress.total) tracks").font(Typo.caption).monospacedDigit().foregroundStyle(Brand.inkSecondary)
                    RuleButton(title: "Stop", symbol: "stop.fill") { s.cancelImport() }
                } else {
                    RuleButton(title: "Browse", symbol: "music.note.list", filled: true) { s.browse(p) }
                    RuleButton(title: "Add to library", symbol: "arrow.down.doc") { s.importServer(p, library: m.library) }.disabled(s.importing != nil)
                    RuleButton(title: "Test", symbol: "bolt.horizontal") { s.test(p) }.disabled(s.testing)
                    RuleButton(title: "Edit", symbol: "pencil") { s.edit(p) }.disabled(s.importing != nil)
                    RuleButton(title: "Remove", symbol: "trash") { s.remove(p, library: m.library) }.disabled(s.importing != nil)
                }
            }
        }
    }

    private func editor(_ d: MediaServerProfile) -> some View {
        let bind = Binding<MediaServerProfile>(get: { s.draft ?? d }, set: { s.draft = $0 })
        return Card(title: "\(d.kind.title) server", subtitle: nil) {
            field("Name") { TextField("Home server", text: bind.name) }
            field("Address") { TextField(d.kind == .jellyfin ? "http://192.168.1.20:8096" : "http://192.168.1.20:32400", text: bind.url) }
            if d.kind == .jellyfin {
                field("User name") { TextField("user", text: bind.username) }
                field("Password") { SecureField("password", text: $s.secret) }
                Note(text: "The password is used once to sign in and is not kept. The access token the server returns is stored in the macOS Keychain.")
            } else {
                field("Token") { SecureField("X-Plex-Token", text: $s.secret) }
                Note(text: "Plex shows the token in the XML of any library item (“Get Info”, then “View XML”). It is stored in the macOS Keychain.")
            }
            if let p = s.problem { Note(text: p, color: Brand.caution) }
            HStack(spacing: 12) {
                RuleButton(title: d.kind == .jellyfin ? "Sign in and save" : "Check and save", symbol: "checkmark", filled: true) { s.save() }.disabled(s.problem != nil || s.testing)
                RuleButton(title: "Cancel", symbol: "xmark") { s.cancelEdit() }
                if s.testing { ProgressView().controlSize(.small) }
            }
            if let t = s.testResult { Note(text: t, color: s.testOK ? .green : .red) }
        }
    }

    private func field<F: View>(_ label: String, @ViewBuilder _ input: () -> F) -> some View {
        HStack { Text(label).frame(width: 110, alignment: .leading); input().textFieldStyle(.plain).ruleField() }
    }
}

/// Artists, albums, playlists and search on one server.
struct MediaServerBrowser: View {
    @ObservedObject private var s = MediaServerModel.shared
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        Card(title: s.stack.last?.name ?? s.browsing?.name ?? "", subtitle: "Tracks you play are added to your library") {
            controls
            if s.loading { ProgressView().controlSize(.small) }
            if let e = s.browseError { Note(text: e, color: .red) }
            if !s.loading && s.browseError == nil && s.groups.isEmpty && s.tracks.isEmpty { Note(text: "Nothing here.") }
            list
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if !s.stack.isEmpty { RuleButton(title: "Back", symbol: "chevron.left") { s.back() } }
            else {
                SegmentedChoice(selection: $s.kind, items: [MediaGroup.Kind.artist, .album, .playlist], label: { $0 == .artist ? "Artists" : ($0 == .album ? "Albums" : "Playlists") }, singleLine: true)
                    .frame(width: 300)
                TextField("Search this server", text: $s.searchText).textFieldStyle(.plain).ruleField().onSubmit { s.load() }
                RuleButton(title: "Search", symbol: "magnifyingglass") { s.load() }
            }
            Spacer(minLength: 0)
            RuleButton(title: "Close", symbol: "xmark") { s.close() }
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(s.groups, id: \.rowID) { groupRow($0) }
                ForEach(Array(s.tracks.enumerated()), id: \.offset) { _, t in trackRow(t) }
            }
        }
        .frame(height: s.groups.isEmpty && s.tracks.isEmpty ? 0 : 380)
    }

    private func groupRow(_ g: MediaGroup) -> some View {
        Button { s.open(g) } label: {
            HStack(spacing: 10) {
                Image(systemName: g.kind == .artist ? "music.mic" : (g.kind == .album ? "square.stack" : "music.note.list")).frame(width: 20).foregroundStyle(Brand.inkSecondary)
                Text(g.name).lineLimit(1)
                Spacer()
                Text(g.detail).font(Typo.caption).foregroundStyle(Brand.inkSecondary).lineLimit(1)
            }
            .padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func trackRow(_ t: MediaTrack) -> some View {
        Button { s.play(from: t, player: m) } label: {
            HStack(spacing: 10) {
                Image(systemName: "play.fill").frame(width: 20).foregroundStyle(Brand.inkSecondary)
                Text(t.title).lineLimit(1)
                Text(t.artist ?? "").foregroundStyle(Brand.inkSecondary).lineLimit(1)
                Spacer()
                Text(t.isPlayable ? t.suffix.uppercased() : "\(t.suffix.uppercased()), cannot be streamed").font(Typo.caption).foregroundStyle(Brand.inkSecondary)
                Text(String(format: "%d:%02d", Int(t.duration) / 60, Int(t.duration) % 60)).font(Typo.caption).monospacedDigit().foregroundStyle(Brand.inkSecondary)
            }
            .padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!t.isPlayable)
    }
}

private extension MediaGroup {
    var rowID: String { kind.rawValue + id }
}
