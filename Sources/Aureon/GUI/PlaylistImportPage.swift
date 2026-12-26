import SwiftUI
import AppKit
import UniformTypeIdentifiers

// A playlist from another service, matched against the library before it is made. The matching itself is in Library/PlaylistImport.swift.

enum ImportFilter { case all, check, missing }

/// Shared, so a trip to the Soulseek page and back finds the import as it was left.
@MainActor
final class PlaylistImportModel: ObservableObject {
    static let shared = PlaylistImportModel()

    /// `made` is the playlist this became.
    struct Entry { var result: ImportResult; let from: String; var made: String? = nil }
    private struct Source { var playlist: ImportedPlaylist; var from: String; var hits: [Int: TrackDTO] }
    private struct Shelved { let revision: Int64; let index: PlaylistImport.Index; let byPath: [String: TrackDTO] }
    private struct Matched { var entries: [Entry]; var tracks: [String: TrackDTO]; var releases: [String: ReleaseDTO]; var library: Shelved }

    @Published var entries: [Entry] = []
    @Published var current = 0
    @Published var filter = ImportFilter.all
    @Published private(set) var busy: String?
    @Published var error: String?
    /// A playlist opened from its own page, shown in place of the file.
    @Published var shown: Entry?
    private(set) var tracks: [String: TrackDTO] = [:]
    private(set) var releases: [String: ReleaseDTO] = [:]
    private var library: Shelved?
    private var run = 0
    private var fetching: Task<Void, Never>?

    var entry: Entry? { shown ?? (entries.indices.contains(current) ? entries[current] : nil) }

    /// Shows a playlist that still waits for songs, also after a restart.
    func show(playlist id: String, name: String, store: LibraryStore?) {
        if let i = entries.firstIndex(where: { $0.made == id }) { shown = nil; current = i; filter = .all; return }
        guard let store, let fill = FillStoreAdapter(store).fills()[id] else { return }
        learn(fill.lines.compactMap { $0 }, store: store)
        let waiting = Dictionary(fill.songs.map { ($0.at, $0) }, uniquingKeysWith: { a, _ in a })
        let lines = fill.lines.enumerated().map { i, path -> ImportResult.Line in
            if let s = waiting[i] { return .init(song: ImportedSong(title: s.title, artist: s.artist, album: s.album, seconds: s.seconds), status: .missing, path: nil) }
            guard let path, let t = tracks[path] else { return .init(song: ImportedSong(title: ""), status: .exact, path: nil) }
            return .init(song: ImportedSong(title: t.title, artist: t.artistLine), status: .exact, path: path)
        }
        filter = .all
        shown = Entry(result: ImportResult(name: name, lines: lines), from: "", made: id)
    }

    /// Songs and albums for files the matching did not see.
    func learn(_ paths: [String], store: LibraryStore?) {
        guard let store else { return }
        for (path, t) in store.tracks(paths: paths.filter { tracks[$0] == nil }) {
            tracks[path] = t
            if let id = t.releaseID, releases[id] == nil { releases[id] = store.release(id: id) }
        }
    }

    func made(_ playlist: String) { if entries.indices.contains(current) { entries[current].made = playlist } }

    func load(_ urls: [URL], pasted: String? = nil, store: LibraryStore?) {
        guard let store else { error = "The library could not be opened."; return }
        fetching?.cancel(); fetching = nil
        run += 1
        let turn = run
        error = nil; shown = nil
        if urls.isEmpty, let pasted, let links = PlaylistLinks.links(in: pasted) { follow(links, store: store, turn: turn); return }
        busy = "Reading the file…"
        Task {
            let read = await Task.detached(priority: .userInitiated) { PlaylistImportModel.read(urls, pasted: pasted, store: store) }.value
            guard turn == run else { return }
            error = read.problem
            await show(read.sources, store: store, turn: turn)
        }
    }

    private func follow(_ links: [PlaylistLink], store: LibraryStore, turn: Int) {
        let songs = links.filter(\.isTrack).count
        busy = songs > 0 ? "Reading song 1 of \(min(songs, PlaylistLinks.maxSongLinks))…" : "Reading the playlist…"
        fetching = Task {
            let read = await PlaylistLinks.read(links, progress: { done, total in await self.progress(done, total, turn: turn) })
            guard turn == run else { return }
            fetching = nil
            let message = read.messages.isEmpty ? nil : read.messages.joined(separator: " ")
            await show(read.lists.map { Source(playlist: $0.playlist, from: $0.from, hits: [:]) }, store: store, turn: turn)
            guard turn == run else { return }
            error = message
        }
    }

    private func progress(_ done: Int, _ total: Int, turn: Int) {
        if turn == run { busy = "Reading song \(min(done + 1, total)) of \(total)…" }
    }

    private func show(_ sources: [Source], store: LibraryStore, turn: Int) async {
        guard !sources.isEmpty else { busy = nil; return }
        let kept = library
        let count = sources.reduce(0) { $0 + $1.playlist.songs.count }
        busy = "Matching \(count) song\(count == 1 ? "" : "s")…"
        let done = await Task.detached(priority: .userInitiated) { PlaylistImportModel.match(sources, store: store, kept: kept) }.value
        guard turn == run else { return }
        tracks = done.tracks; releases = done.releases; library = done.library
        current = 0; filter = .all; busy = nil
        entries = done.entries
    }

    /// Stops a link being read; an import already on the page stays.
    func leave() {
        guard let fetching else { return }
        fetching.cancel(); self.fetching = nil
        run += 1
        busy = nil
    }

    private nonisolated static func read(_ urls: [URL], pasted: String?, store: LibraryStore) -> (sources: [Source], problem: String?) {
        var out: [Source] = [], problem: String?
        func add(_ data: Data, name: String, file: URL?) throws {
            let lists = try PlaylistImport.read(data, name: name)
            let from = PlaylistImportPage.source(data) ?? file?.lastPathComponent ?? "a pasted list"
            let hits = file.map { lists.count == 1 ? pathHits(data, songs: lists[0].songs.count, folder: $0.deletingLastPathComponent().path, store: store) : [:] } ?? [:]
            out += lists.map { Source(playlist: $0, from: from, hits: hits) }
        }
        do { if let pasted { try add(Data(pasted.utf8), name: "Pasted list", file: nil) } }
        catch { problem = sentence(error) }
        for url in urls {
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: PlaylistImport.maxBytes + 1) ?? Data()
                guard data.count <= PlaylistImport.maxBytes else { throw AureonError.message("\(url.lastPathComponent) is too large") }
                try add(data, name: url.deletingPathExtension().lastPathComponent, file: url)
            } catch { problem = sentence(error) }
        }
        return (out, problem)
    }

    private nonisolated static func sentence(_ error: Error) -> String {
        let text = error.localizedDescription
        return text.hasSuffix(".") ? text : text + "."
    }

    /// Lines of an M3U file that name a file the library holds, by their place in the list.
    private nonisolated static func pathHits(_ data: Data, songs: Int, folder: String, store: LibraryStore) -> [Int: TrackDTO] {
        guard data.count <= TextFile.maxBytes else { return [:] }
        let text = TextFile.decode(data)
        guard !text.drop(while: { $0.isWhitespace }).hasPrefix("<") else { return [:] }
        let lines = PlaylistFiles.parse(text)
        guard lines.count == songs else { return [:] }
        var found: [String: TrackDTO] = [:]
        _ = PlaylistFiles.match(lines, folder: folder) { asked in
            let hit = store.tracks(paths: asked)
            found.merge(hit) { a, _ in a }
            return Array(hit.keys)
        }
        var out: [Int: TrackDTO] = [:]
        for (i, line) in lines.enumerated() {
            if let path = PlaylistFiles.match([line], folder: folder, lookup: { asked in asked.filter { found[$0] != nil } }).paths.first { out[i] = found[path] }
        }
        return out
    }

    private nonisolated static func match(_ sources: [Source], store: LibraryStore, kept: Shelved?) -> Matched {
        let revision = store.revision
        let library: Shelved
        if let kept, kept.revision == revision { library = kept }
        else {
            var all: [TrackDTO] = [], offset = 0
            while true { let page = store.allTracks(offset: offset, limit: 2000); all += page; if page.count < 2000 { break }; offset += 2000 }
            library = Shelved(revision: revision, index: PlaylistImport.Index(all), byPath: Dictionary(all.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a }))
        }
        var entries: [Entry] = [], tracks: [String: TrackDTO] = [:], releases: [String: ReleaseDTO] = [:]
        for source in sources {
            var result = library.index.match(source.playlist)
            for (i, t) in source.hits where result.lines.indices.contains(i) {
                result.lines[i].status = .exact; result.lines[i].path = t.path; tracks[t.path] = t
            }
            for line in result.lines {
                if let p = line.path, tracks[p] == nil { tracks[p] = library.byPath[p] }
            }
            entries.append(Entry(result: result, from: source.from))
        }
        for id in Set(tracks.values.compactMap(\.releaseID)) { releases[id] = store.release(id: id) }
        return Matched(entries: entries, tracks: tracks, releases: releases, library: library)
    }

    /// A person's choice for one line: another song, or nothing.
    func pick(_ track: TrackDTO?, line: Int, store: LibraryStore?) {
        guard entries.indices.contains(current), entries[current].result.lines.indices.contains(line) else { return }
        if let t = track {
            tracks[t.path] = t
            if let id = t.releaseID, releases[id] == nil { releases[id] = store?.release(id: id) }
            entries[current].result.lines[line].status = .exact
        }
        entries[current].result.lines[line].path = track?.path
    }

    func release(_ path: String?) -> ReleaseDTO? { path.flatMap { tracks[$0]?.releaseID }.flatMap { releases[$0] } }
}

struct PlaylistImportPage: View {
    @EnvironmentObject var m: PlayerModel
    @ObservedObject private var model = PlaylistImportModel.shared
    @ObservedObject private var nav = AddonNav.shared
    @ObservedObject private var fill = PlaylistFillModel.shared
    @StateObject private var dropping = Box(false)
    @StateObject private var typed = Box("")

    static let works = "Spotify data export or CSV, Apple Music and iTunes library XML, CSV, M3U, a Spotify or Apple Music link, or a pasted list of “Artist - Title” lines."

    /// The service a file came from, when its content says so.
    nonisolated static func source(_ data: Data) -> String? {
        if data.starts(with: Array("bplist".utf8)) { return "Apple Music" }
        let head = TextFile.decode(Data(data.prefix(4000)))
        let start = head.drop { $0.isWhitespace }
        if start.hasPrefix("<") { return "Apple Music" }
        if start.hasPrefix("{") || head.contains("spotify:track:") || head.contains("Spotify URI") { return "Spotify" }
        return nil
    }

    /// What a different recording is called in the list.
    nonisolated static func versionNote(title: String, album: String) -> String {
        let live = album.lowercased().split(whereSeparator: { !$0.isLetter }).contains("live")
        return PlaylistImport.title(title).version.isEmpty && !live ? "Studio version found" : "Another version found"
    }

    var body: some View {
        GeometryReader { g in
            content(width: g.size.width / max(1, CGFloat(Look.current.textScale)))
                .frame(width: g.size.width, height: g.size.height)
        }
        .background(Brand.sheet)
        .overlay(RoundedRectangle(cornerRadius: Metrics.panelRadius, style: .continuous).strokeBorder(Brand.accent, lineWidth: 2).opacity(dropping.v ? 1 : 0).allowsHitTesting(false))
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            if !files.isEmpty { model.load(files, store: m.library.store) }
            return !files.isEmpty
        } isTargeted: { dropping.v = $0 }
        .onAppear { takeFile() }
        .onChangeCompat(of: nav.importFile) { takeFile() }
        .onChangeCompat(of: fill.arrived) { model.learn(fill.arrived.values.flatMap(\.values), store: m.library.store) }
        .onDisappear { model.leave(); model.shown = nil }
    }

    @ViewBuilder private func content(width: CGFloat) -> some View {
        if let entry = model.entry {
            if width < 860 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) { summary(entry); status; card(entry, narrow: true, scrolls: false); strip }
                        .padding(20)
                }
            } else {
                HStack(alignment: .top, spacing: 44) {
                    ScrollView { summary(entry).padding(.vertical, 28) }.frame(width: 300)
                    VStack(alignment: .leading, spacing: 14) {
                        status
                        card(entry, narrow: width < 1000, scrolls: true)
                        strip
                    }
                    .padding(.vertical, 28)
                }
                .padding(.horizontal, 28)
            }
        } else {
            empty
        }
    }

    private func card(_ entry: PlaylistImportModel.Entry, narrow: Bool, scrolls: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let id = entry.made { ImportProgress(playlist: id, songs: shownLines(entry).count) }
            filters(entry)
            if scrolls { ScrollView { songs(entry, narrow: narrow) } } else { songs(entry, narrow: narrow) }
        }
        .padding(22)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Brand.panel2.opacity(0.35)))
    }

    @ViewBuilder private var status: some View {
        if let busy = model.busy {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(busy).font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary) }
        }
        if let error = model.error { Note(text: error, color: Brand.caution) }
    }

    private var empty: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: "folder.badge.plus").font(Typo.sans(32, .light)).foregroundStyle(Brand.inkSecondary).accessibilityHidden(true)
                Text("Drop a playlist file here").font(Typo.serif(22, .medium)).foregroundStyle(Brand.ink)
                Text(Self.works).font(Typo.sans(14)).foregroundStyle(Brand.inkSecondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) { chooseButton.buttonStyle(.solid); pasteButton.buttonStyle(.rule) }
                linkField
                status
            }
            .padding(36).frame(maxWidth: 620)
            .background(dashed)
            .padding(28).frame(maxWidth: .infinity)
        }
        .overlay(alignment: .topTrailing) { closeButton.padding(16) }
    }

    private var linkField: some View {
        HStack(spacing: 8) {
            TextField("Paste a Spotify or Apple Music link", text: $typed.v)
                .textFieldStyle(.plain).font(Typo.sans(14)).foregroundStyle(Brand.ink)
                .padding(.horizontal, 16).frame(height: Metrics.pillHeight)
                .background(Capsule().fill(Brand.panel2))
                .onSubmit { follow(typed.v) }
                // a link that arrives in one piece was pasted, and starts by itself
                .onChangeCompat(of: typed.v) { old, new in if new.count - old.count > 8, PlaylistLinks.links(in: new) != nil { follow(new) } }
            Button("Import") { follow(typed.v) }.buttonStyle(.rule).disabled(typed.v.isEmpty || model.busy != nil)
        }
    }

    private func follow(_ text: String) {
        guard model.busy == nil, !text.isEmpty else { return }
        guard PlaylistLinks.links(in: text) != nil else { model.error = "That is not a Spotify or Apple Music link."; return }
        model.load([], pasted: text, store: m.library.store)
    }

    private var closeButton: some View {
        Button { AddonNav.shared.page = nil } label: { Image(systemName: "xmark") }.buttonStyle(IconButtonStyle())
            .help("Close. The import is kept until you open another file").accessibilityLabel("Close the import")
    }

    private var dashed: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Brand.ink.opacity(0.25), style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
    }

    private var chooseButton: some View {
        Button("Choose a file") { choose() }.help("Choose a playlist file")
    }

    private var pasteButton: some View {
        Button("Paste a link or list") { paste() }.help("Read the playlist link or the list of songs on the clipboard")
    }

    private var strip: some View {
        let words = Text("Drop another file here. Spotify, Apple Music, CSV and M3U files work, or paste a link or list.")
            .font(Typo.sans(14)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Image(systemName: "folder.badge.plus").font(Typo.sans(18)).foregroundStyle(Brand.inkSecondary).accessibilityHidden(true)
                words.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) { chooseButton; pasteButton }.buttonStyle(.rule).controlSize(.small)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(dashed)
    }

    // MARK: the playlist

    private func summary(_ entry: PlaylistImportModel.Entry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ImportCollage(releases: covers(entry.result))
            if model.shown == nil, model.entries.count > 1 { playlistMenu.padding(.top, 16) }
            title(entry)
            Text(subtitle(entry)).font(Typo.sans(14.5)).foregroundStyle(Brand.inkSecondary).padding(.top, 4)
            if let id = entry.made { opened(id) } else { offers(entry.result) }
        }
        .frame(maxWidth: 300, alignment: .leading)
    }

    @ViewBuilder private func title(_ entry: PlaylistImportModel.Entry) -> some View {
        if entry.made == nil {
            TextField("Playlist name", text: name).textFieldStyle(.plain).font(Typo.serif(34, .medium)).foregroundStyle(Brand.ink)
                .padding(.top, 20).accessibilityLabel("Playlist name").help("The name the new playlist will have")
        } else {
            Text(entry.result.name).font(Typo.serif(34, .medium)).foregroundStyle(Brand.ink).lineLimit(2).padding(.top, 20)
        }
    }

    private func subtitle(_ entry: PlaylistImportModel.Entry) -> String {
        let n = shownLines(entry).count
        return "\(n) song\(n == 1 ? "" : "s")" + (entry.from.isEmpty ? "" : ", from \(entry.from)")
    }

    @ViewBuilder private func offers(_ result: ImportResult) -> some View {
        let ready = result.paths.count, gone = !result.missing.isEmpty
        Button { make(result, download: gone) } label: {
            Text(gone ? "Import and download missing" : "Make playlist with \(ready) song\(ready == 1 ? "" : "s")").font(Typo.sans(15, .medium)).frame(maxWidth: .infinity, minHeight: 46)
        }
        .buttonStyle(.solid).disabled((ready == 0 && !gone) || model.busy != nil).padding(.top, 20)
        .help(gone ? "Make the playlist and get the missing songs from Soulseek" : ready == 0 ? "No songs to put in a playlist" : "Make the playlist and open it")
        if gone {
            Button { make(result, download: false) } label: {
                Text("Import only").font(Typo.sans(14, .medium)).foregroundStyle(Brand.inkSecondary).frame(maxWidth: .infinity, minHeight: 40).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(model.busy != nil).padding(.top, 6)
            .help("Make the playlist now and get the missing songs later")
            Button("Save the missing list") { saveMissing(result) }.buttonStyle(.rule).controlSize(.small).frame(maxWidth: .infinity).padding(.top, 6)
                .help("Save the songs that were not found as a CSV file")
        }
    }

    @ViewBuilder private func opened(_ id: String) -> some View {
        Button { open(id) } label: { Text("Open playlist").font(Typo.sans(15, .medium)).frame(maxWidth: .infinity, minHeight: 46) }
            .buttonStyle(.solid).padding(.top, 20)
        ImportSignIn(playlist: id).padding(.top, 12)
    }

    private var playlistMenu: some View {
        Menu("Playlist \(model.current + 1) of \(model.entries.count)") {
            ForEach(model.entries.indices, id: \.self) { i in
                Button(model.entries[i].result.name) { model.current = i; model.filter = .all }
            }
        }
        .fixedSize().help("Choose another playlist from this file")
    }

    private var name: Binding<String> {
        Binding(get: { model.entry?.result.name ?? "" },
                set: { if model.entries.indices.contains(model.current) { model.entries[model.current].result.name = $0 } })
    }

    private func covers(_ result: ImportResult) -> [ReleaseDTO] {
        var out: [ReleaseDTO] = [], seen = Set<String>()
        for line in result.lines {
            if let r = model.release(line.path), seen.insert(r.id).inserted { out.append(r); if out.count == 4 { break } }
        }
        return out
    }

    // MARK: the songs

    private func shownLines(_ entry: PlaylistImportModel.Entry) -> [Int] {
        entry.result.lines.indices.filter { !entry.result.lines[$0].song.title.isEmpty }
    }

    /// Still not in the library, counting what arrived since the playlist was made.
    private func gone(_ line: ImportResult.Line, made: String?) -> Bool {
        line.status == .missing && arrival(line, made: made) == nil
    }

    private func arrival(_ line: ImportResult.Line, made: String?) -> String? {
        made.flatMap { fill.arrived[$0]?[key(line.song)] }
    }

    private func key(_ s: ImportedSong) -> String { FillSong(title: s.title, artist: s.artist, at: 0).key }

    private func filters(_ entry: PlaylistImportModel.Entry) -> some View {
        let lines = entry.result.lines
        let check = lines.filter { $0.status == .likely || $0.status == .otherVersion }.count
        let missing = lines.filter { gone($0, made: entry.made) }.count
        return HStack(spacing: 4) {
            pill("All", .all)
            pill("To check, \(check)", .check)
            pill("Not found, \(missing)", .missing)
            Spacer(minLength: 0)
            closeButton
        }
    }

    private func pill(_ title: String, _ filter: ImportFilter) -> some View {
        let on = model.filter == filter
        return Button { model.filter = filter } label: {
            Text(title).font(Typo.sans(13.5, on ? .medium : .regular)).lineLimit(1).foregroundStyle(on ? Brand.sheet : Brand.ink)
                .padding(.horizontal, 15).frame(minHeight: 34)
                .background(Capsule().fill(on ? Brand.ink : Color.clear)).contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? [.isSelected] : [])
        .help("Show these songs")
    }

    private func songs(_ entry: PlaylistImportModel.Entry, narrow: Bool) -> some View {
        let lines = entry.result.lines, filter = model.filter
        let shown = shownLines(entry).filter { i in
            switch filter {
            case .all: return true
            case .check: return lines[i].status == .likely || lines[i].status == .otherVersion
            case .missing: return gone(lines[i], made: entry.made)
            }
        }
        let rows = entry.made.flatMap { fill.cards[$0]?.rows } ?? []
        let live = Dictionary(rows.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        return LazyVStack(spacing: 0) {
            ForEach(shown, id: \.self) { i in row(entry, i, live: live, narrow: narrow) }
        }
        .id(model.current)
    }

    private func row(_ entry: PlaylistImportModel.Entry, _ i: Int, live: [String: PlaylistFillModel.Row], narrow: Bool) -> some View {
        let line = entry.result.lines[i]
        let path = line.path ?? arrival(line, made: entry.made)
        let waiting = entry.made != nil && path == nil && line.status == .missing ? live[key(line.song)] : nil
        return ImportRow(number: i + 1, line: line, note: note(line), release: model.release(path), narrow: narrow, made: entry.made, live: waiting,
                         arrived: line.path == nil && path != nil, store: m.library.store,
                         pick: { model.pick($0, line: i, store: m.library.store) }, find: { find(line.song) })
    }

    private func note(_ line: ImportResult.Line) -> String {
        if line.status == .missing { return "Not found" }
        guard let path = line.path else { return "Left out" }
        switch line.status {
        case .exact: return "In your library"
        case .likely: return "Likely match"
        default: return Self.versionNote(title: model.tracks[path]?.title ?? "", album: model.tracks[path]?.releaseTitle ?? "")
        }
    }

    // MARK: actions

    private func takeFile() {
        guard let url = nav.importFile else { return }
        nav.importFile = nil
        model.load([url], store: m.library.store)
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = ["json", "xml", "plist", "csv", "tsv", "txt", "m3u", "m3u8"].compactMap { UTType(filenameExtension: $0) }
        p.allowsMultipleSelection = true
        p.message = "Choose a playlist file"
        guard p.runModal() == .OK else { return }
        model.load(p.urls, store: m.library.store)
    }

    private func paste() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            model.error = "Copy a playlist link or a list of songs first, then choose Paste a link or list."
            return
        }
        model.load([], pasted: text, store: m.library.store)
    }

    private func saveMissing(_ result: ImportResult) {
        let p = NSSavePanel()
        p.allowedContentTypes = [.commaSeparatedText]
        p.nameFieldStringValue = result.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + " missing.csv"
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try result.missingCSV.write(to: url, atomically: true, encoding: .utf8) }
        catch { model.error = "The list could not be saved." }
    }

    /// A second import of the same list gets its own name.
    nonisolated static func freeName(_ wanted: String, taken: Set<String>) -> String {
        let base = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = base.isEmpty ? "Imported playlist" : base
        var out = name, n = 2
        while taken.contains(out) { out = "\(name) \(n)"; n += 1 }
        return out
    }

    private func make(_ result: ImportResult, download: Bool) {
        let found = result.paths.compactMap { model.tracks[$0] }
        let title = Self.freeName(result.name, taken: Set(m.collections.playlists.map(\.name)))
        guard !found.isEmpty || !result.missing.isEmpty, let made = m.collections.create(name: title, with: found) else {
            model.error = "The playlist could not be created."
            return
        }
        guard !result.missing.isEmpty else { open(made.id); return }
        model.made(made.id)
        PlaylistFillModel.shared.add(PlaylistFill.make(result.lines.map { ($0.song, $0.path, $0.status == .missing) }, on: download), playlist: made.id)
    }

    private func open(_ id: String) {
        m.go(.tab(.playlists))
        m.collections.open(id)
        AddonNav.shared.page = nil
    }

    private func find(_ song: ImportedSong) {
        let s = SoulseekModel.shared
        s.query = PlaylistImport.searchText(song)
        s.page = .search
        if s.isConnected { s.search() }
        AddonNav.shared.page = nil
        m.go(.tab(.soulseek))
    }
}

// MARK: - Pieces

private enum ImportTint {
    static let exact = Look.color(hex: "5E9C76") ?? RGB(0.37, 0.61, 0.46)
    static let likely = Look.color(hex: "E3B341") ?? RGB(0.89, 0.7, 0.25)
    static let other = Look.color(hex: "C98B2B") ?? RGB(0.79, 0.55, 0.17)
    static let missing = Look.color(hex: "FF5A36") ?? RGB(1, 0.35, 0.21)

    static func of(_ s: ImportResult.Status) -> RGB {
        switch s { case .exact: return exact; case .likely: return likely; case .otherVersion: return other; case .missing: return missing }
    }

    /// The tint as text on its own pale fill, readable on light and dark themes.
    static func text(_ tint: RGB) -> Color {
        let theme = Theme.current
        let page = theme.hasCapsuleBar ? theme.cardRGB : theme.canvasRGB
        return WCAG.fit(tint, against: page.mixed(with: tint, 0.2), minimum: 4.5, towardWhite: !theme.isLight).color
    }
}

private struct ImportCollage: View {
    let releases: [ReleaseDTO]
    @EnvironmentObject var art: AlbumArt

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 0) { ForEach(0..<2, id: \.self) { column in cell(row * 2 + column) } }
            }
        }
        .frame(width: 260, height: 260)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityHidden(true)
    }

    @ViewBuilder private func cell(_ i: Int) -> some View {
        if i < releases.count {
            CoverView(image: art.info[releases[i].id]?.image, palette: .neutral, corner: 0)
                .frame(width: 130, height: 130)
                .onAppear { art.load(releases[i]) }
        } else {
            Image(systemName: "music.note").font(Typo.sans(28)).foregroundStyle(Brand.inkSecondary)
                .frame(width: 130, height: 130).background(Brand.panel2)
        }
    }
}

/// How far the missing songs are, with Pause and Resume.
private struct ImportProgress: View {
    let playlist: String
    let songs: Int
    @ObservedObject var fill = PlaylistFillModel.shared

    var body: some View {
        let card = fill.cards[playlist]
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(card?.line ?? "All \(songs) songs ready").font(Typo.sans(20, .medium)).foregroundStyle(Brand.ink)
                Spacer(minLength: 0)
                if let card { FillPauseButton(playlist: playlist, on: card.on) }
            }
            ImportBar(value: card.map { Double($0.ready) / Double(max(1, $0.total)) } ?? 1).frame(height: 6)
        }
    }
}

struct FillPauseButton: View {
    let playlist: String
    let on: Bool

    var body: some View {
        RuleButton(title: on ? "Pause" : "Resume", symbol: on ? "pause.fill" : "play.fill") { PlaylistFillModel.shared.setOn(!on, playlist: playlist) }
            .help(on ? "Start no more downloads for this playlist" : "Download the missing songs")
    }
}

private struct ImportBar: View {
    let value: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Brand.ink.opacity(0.1))
                Capsule().fill(Brand.accent).frame(width: g.size.width * CGFloat(min(1, max(0, value))))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Where a song still to come stands.
struct FillStateView: View {
    let playlist: String
    let row: PlaylistFillModel.Row

    var body: some View {
        if let percent = row.percent {
            VStack(alignment: .leading, spacing: 6) {
                Text(row.state).font(Typo.sans(12.5)).monospacedDigit().foregroundStyle(Brand.ink).lineLimit(1).minimumScaleFactor(0.8)
                ImportBar(value: Double(percent) / 100).frame(height: 4)
            }
            .frame(width: 200)
        } else if row.lost {
            HStack(spacing: 8) {
                FillTag(text: row.state, tint: ImportTint.missing)
                RuleButton(title: "Try again") { PlaylistFillModel.shared.retry(playlist: playlist, at: row.id) }
            }
        } else {
            FillTag(text: row.state)
        }
    }
}

private struct FillTag: View {
    let text: String
    var tint: RGB? = nil

    var body: some View {
        Text(text).font(Typo.sans(13, .medium)).lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(tint.map(ImportTint.text) ?? Brand.inkSecondary)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(tint.map { $0.color.opacity(0.2) } ?? Brand.panel2))
    }
}

/// Shown while songs wait and Soulseek is not there to give them.
private struct ImportSignIn: View {
    let playlist: String
    @ObservedObject var fill = PlaylistFillModel.shared
    @ObservedObject var slsk = SoulseekModel.shared
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        if fill.cards[playlist] != nil, !slsk.isConnected {
            VStack(alignment: .leading, spacing: 8) {
                Note(text: "Sign in to Soulseek to get the missing songs.", color: Brand.caution)
                Button("Open Soulseek") { slsk.page = .connection; AddonNav.shared.page = nil; m.go(.tab(.soulseek)) }.buttonStyle(.rule).controlSize(.small)
            }
        }
    }
}

private struct ImportRow: View {
    let number: Int
    let line: ImportResult.Line
    let note: String
    let release: ReleaseDTO?
    let narrow: Bool
    let made: String?
    let live: PlaylistFillModel.Row?
    let arrived: Bool
    let store: LibraryStore?
    let pick: (TrackDTO?) -> Void
    let find: () -> Void
    @EnvironmentObject var art: AlbumArt
    @StateObject private var changing = Box(false)

    var body: some View {
        let scale = max(1, CGFloat(Look.current.textScale))
        return HStack(spacing: narrow ? 10 : 16) {
            Text("\(number)").font(Typo.sans(13)).monospacedDigit().foregroundStyle(Brand.inkSecondary).frame(width: 30 * scale)
            cover
            VStack(alignment: .leading, spacing: 2) {
                Text(line.song.title).font(Typo.sans(15, .medium)).foregroundStyle(Brand.ink).lineLimit(1)
                Text(line.song.artist).font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            state.fixedSize()
        }
        .frame(height: 60 * scale)
        .overlay(alignment: .top) { Brand.rule.frame(height: 1) }
        .help(line.song.artist.isEmpty ? line.song.title : line.song.title + ", " + line.song.artist)
    }

    @ViewBuilder private var cover: some View {
        if let release {
            CoverView(image: art.info[release.id]?.image, palette: .neutral, corner: 10)
                .frame(width: 42, height: 42)
                .onAppear { art.load(release) }
                .accessibilityHidden(true)
        } else {
            Image(systemName: "music.note").font(Typo.sans(16)).foregroundStyle(Brand.inkSecondary)
                .frame(width: 42, height: 42)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.panel2))
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var state: some View {
        if let made {
            if let live { FillStateView(playlist: made, row: live) }
            else if line.status == .missing && !arrived { FillTag(text: "Missing", tint: ImportTint.missing) }
            else if line.path == nil && !arrived { FillTag(text: "Left out") }
            else { FillTag(text: "In library", tint: ImportTint.exact) }
        } else {
            before
        }
    }

    @ViewBuilder private var before: some View {
        if line.status == .missing {
            HStack(spacing: 8) {
                FillTag(text: "Missing", tint: ImportTint.missing)
                RuleButton(title: "Find it", action: find).help("Search for this song on Soulseek").accessibilityLabel("Find \(line.song.title) on Soulseek")
            }
        } else if line.status == .exact, line.path != nil {
            FillTag(text: "In library", tint: ImportTint.exact)
        } else {
            Button { changing.v = true } label: {
                FillTag(text: line.path == nil ? "Left out" : "Check", tint: line.path == nil ? nil : ImportTint.of(line.status))
            }
            .buttonStyle(.plain)
            .help(note + ". Pick another song or leave it out").accessibilityLabel("Change the match for \(line.song.title)")
            .popover(isPresented: $changing.v, arrowEdge: .leading) {
                ImportPicker(title: line.song.title, store: store) { changing.v = false; pick($0) }
            }
        }
    }
}

/// Searches the library for the song a line should be.
private struct ImportPicker: View {
    let store: LibraryStore?
    let pick: (TrackDTO?) -> Void
    @StateObject private var query: Box<String>
    @StateObject private var found = Box<[TrackDTO]>([])

    init(title: String, store: LibraryStore?, pick: @escaping (TrackDTO?) -> Void) {
        self.store = store; self.pick = pick
        _query = StateObject(wrappedValue: Box(title))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search your library", text: $query.v).textFieldStyle(.roundedBorder).accessibilityLabel("Search your library")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(found.v) { t in row(t) }
                }
                if found.v.isEmpty { Note(text: "No songs match.", color: Brand.inkSecondary) }
            }
            .frame(height: 220)
            Button("Leave it out") { pick(nil) }.buttonStyle(.rule).controlSize(.small).help("Do not add a song for this line")
        }
        .padding(14).frame(width: 320)
        .task(id: query.v) {
            guard let store else { return }
            let q = query.v
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return }
            let hits = await Task.detached(priority: .userInitiated) { store.search(q, limit: 30).tracks }.value
            if !Task.isCancelled { found.v = hits }
        }
    }

    private func row(_ t: TrackDTO) -> some View {
        Button { pick(t) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title).font(Typo.sans(13, .medium)).lineLimit(1)
                Text([t.artistLine, t.releaseTitle ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(Typo.sans(11.5)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
