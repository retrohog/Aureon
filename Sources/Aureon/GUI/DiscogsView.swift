import SwiftUI

@MainActor
final class DiscogsModel: ObservableObject {
    static let shared = DiscogsModel()

    @Published var tokenDraft = ""
    @Published private(set) var hasToken = false
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var album = ""             // the album the results belong to
    @Published private(set) var pressings: [DiscogsPressing]?
    @Published private(set) var release: DiscogsRelease?

    var secrets: SecretStore = KeychainSecretStore()
    private var generation = 0

    private init() { hasToken = secrets.has(DiscogsClient.tokenAccount) }

    static func key(artist: String, album: String) -> String { artist + "\n" + album }

    func saveToken() {
        let t = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        secrets.set(t, for: DiscogsClient.tokenAccount)
        tokenDraft = ""; hasToken = true; error = nil
    }

    func forgetToken() {
        secrets.set(nil, for: DiscogsClient.tokenAccount)
        hasToken = false; pressings = nil; release = nil; error = nil
    }

    func lookUp(artist: String, album name: String) {
        let key = Self.key(artist: artist, album: name)
        run { client in
            let found = try await client.pressings(artist: artist, album: name)
            return { m in m.album = key; m.pressings = found; m.release = nil }
        }
    }

    func open(_ p: DiscogsPressing) {
        run { client in
            let r = try await client.release(id: p.id)
            return { m in m.release = r }
        }
    }

    func closeRelease() { release = nil }

    private func run(_ work: @escaping @Sendable (DiscogsClient) async throws -> @MainActor @Sendable (DiscogsModel) -> Void) {
        guard let token = secrets.get(DiscogsClient.tokenAccount), !token.isEmpty else { hasToken = false; return }
        generation += 1
        let mine = generation, client = DiscogsClient(token: token)
        loading = true; error = nil
        Task {
            do {
                let apply = try await work(client)
                guard mine == self.generation else { return }
                apply(self)
            } catch {
                guard mine == self.generation else { return }
                self.error = error.localizedDescription
            }
            self.loading = false
        }
    }
}

/// Pressings of the current album, shown under Deep Dive.
struct DiscogsCard: View {
    let artist: String
    let album: String
    @ObservedObject private var d = DiscogsModel.shared

    private var mine: Bool { d.album == DiscogsModel.key(artist: artist, album: album) }

    var body: some View {
        Card(title: "Pressings", subtitle: "Release details from Discogs") {
            if d.hasToken { lookUp } else { tokenEntry }
            if d.loading { ProgressView().controlSize(.small) }
            if let e = d.error { Note(text: e, color: .red) }
            if mine, let r = d.release { detail(r) }
            else if mine, let list = d.pressings { results(list) }
            Note(text: "Data provided by Discogs. Nothing is written to your files.")
        }
    }

    private var tokenEntry: some View {
        VStack(alignment: .leading, spacing: 10) {
            Note(text: "Enter your own personal access token (Discogs, Settings, Developers). It is stored in the macOS Keychain.")
            HStack(spacing: 12) {
                SecureField("personal access token", text: $d.tokenDraft).textFieldStyle(.plain).ruleField()
                RuleButton(title: "Save", symbol: "checkmark", filled: true) { d.saveToken() }.disabled(d.tokenDraft.isEmpty)
            }
        }
    }

    private var lookUp: some View {
        HStack(spacing: 12) {
            RuleButton(title: "Look up pressings", symbol: "magnifyingglass", filled: true) { d.lookUp(artist: artist, album: album) }.disabled(album.isEmpty || d.loading)
            Spacer()
            RuleButton(title: "Forget token", symbol: "key.slash") { d.forgetToken() }
        }
    }

    private func results(_ list: [DiscogsPressing]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if list.isEmpty { Note(text: "Discogs has no release by this artist with this title.") }
            ForEach(list.prefix(30)) { p in
                Button { d.open(p) } label: {
                    HStack(spacing: 10) {
                        Text([p.year, p.country].filter { !$0.isEmpty }.joined(separator: " · ")).frame(width: 110, alignment: .leading)
                        Text([p.label, p.catalogNumber].filter { !$0.isEmpty }.joined(separator: " ")).lineLimit(1)
                        Spacer()
                        Text(p.format).font(Typo.caption).foregroundStyle(Brand.inkSecondary).lineLimit(1)
                    }
                    .padding(.vertical, 5).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func detail(_ r: DiscogsRelease) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                RuleButton(title: "All pressings", symbol: "chevron.left") { d.closeRelease() }
                if let u = URL(string: "https://www.discogs.com/release/\(r.id)") { Link("Open on Discogs", destination: u).font(Typo.caption) }
            }
            Text(r.title).font(Typo.sans(15, .semibold))
            facts(r)
            if !r.notes.isEmpty { Text(r.notes).font(Typo.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            credits(r)
        }
    }

    private func facts(_ r: DiscogsRelease) -> some View {
        var rows: [(String, String)] = []
        for l in r.labels { rows.append(("Label", [l.name, l.catalogNumber].filter { !$0.isEmpty }.joined(separator: ", "))) }
        rows.append(("Country", r.country))
        rows.append(("Year", r.year.map(String.init) ?? ""))
        rows.append(("Released", r.released))
        for f in r.formats { rows.append(("Format", f)) }
        for i in r.identifiers { rows.append((i.type, i.note.isEmpty ? i.value : "\(i.value) (\(i.note))")) }
        let shown = rows.filter { !$0.1.isEmpty }
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline) {
                    Text(row.0).foregroundStyle(Brand.inkSecondary).frame(width: 140, alignment: .leading)
                    Text(row.1).textSelection(.enabled)
                }
            }
        }
    }

    private func credits(_ r: DiscogsRelease) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(r.credits.enumerated()), id: \.offset) { _, c in
                HStack(alignment: .firstTextBaseline) {
                    Text(c.name).fontWeight(.medium)
                    Spacer()
                    Text(c.tracks.isEmpty ? c.role : "\(c.role), tracks \(c.tracks)").font(Typo.caption).foregroundStyle(Brand.inkSecondary).multilineTextAlignment(.trailing)
                }
            }
        }
    }
}
