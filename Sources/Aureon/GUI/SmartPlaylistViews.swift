import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Smart playlists, plus the buttons for playlist files and CUE sheets. All of them sit on the Playlists page.

// MARK: - Smart playlists

/// The list of saved rules on the Playlists page.
struct SmartPlaylistsSection: View {
    @ObservedObject private var smart = SmartPlaylistStore.shared
    @EnvironmentObject var m: PlayerModel
    @StateObject private var editing = Box<SmartPlaylist?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Smart playlists").font(Typo.serif(22, .medium))
                Spacer(minLength: 0)
                RuleButton(title: "New Smart Playlist", symbol: "plus") { editing.v = SmartPlaylist() }
            }
            if smart.list.isEmpty { Note(text: "A smart playlist is a saved search, such as genre:jazz rate:>=96k. It fills itself each time you open it.", color: Brand.inkSecondary) }
            VStack(spacing: 0) {
                ForEach(smart.list) { p in row(p) }
            }
        }
        .sheet(item: $editing.v) { p in SmartPlaylistEditor(draft: p, store: m.library.store) { editing.v = nil } }
    }

    private func row(_ p: SmartPlaylist) -> some View {
        Button { smart.openID = p.id } label: {
            HStack(spacing: 12) {
                Image(systemName: "gearshape").font(Typo.sans(14)).foregroundStyle(Brand.inkSecondary)
                Text(p.name).font(Typo.sans(13, .semibold)).lineLimit(1)
                Text(p.query).font(Typo.mono(11)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Edit…") { editing.v = p }
            RailPinButton(entry: .smart(p))
            Button("Delete Smart Playlist", role: .destructive) { smart.delete(p.id) }
        }
    }
}

/// Create or change a rule. The count underneath follows what is typed.
struct SmartPlaylistEditor: View {
    let store: LibraryStore?
    let close: () -> Void
    @StateObject private var draft: Box<SmartPlaylist>
    @StateObject private var count = Box<Int?>(nil)

    init(draft: SmartPlaylist, store: LibraryStore?, close: @escaping () -> Void) {
        _draft = StateObject(wrappedValue: Box(draft))
        self.store = store
        self.close = close
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Smart Playlist").font(Typo.serif(22, .medium))
            TextField("Name", text: $draft.v.name)
            TextField("Rule, for example composer:bach year:..1980 -live", text: $draft.v.query).font(Typo.mono(13))
            status
            options
            buttons
        }
        .textFieldStyle(.roundedBorder)
        .padding(24).frame(width: 480)
        .task(id: draft.v.query) { await recount() }
    }

    private var status: some View {
        let problem = SmartPlaylist.check(draft.v.query).problem
        return Group {
            if let problem { Note(text: problem, color: draft.v.query.isEmpty ? Brand.inkSecondary : Brand.caution) }
            else { Note(text: countText, color: Brand.inkSecondary) }
        }
    }

    private var countText: String {
        guard let n = count.v else { return "Counting…" }
        let found = "\(n) song\(n == 1 ? "" : "s") match"
        let limit = draft.v.limit
        return limit > 0 && n > limit ? "\(found); the first \(limit) in this order are kept" : found
    }

    private var options: some View {
        HStack(spacing: 16) {
            Picker("Order", selection: $draft.v.sort) { ForEach(SmartSort.allCases, id: \.self) { Text($0.label).tag($0) } }
            Picker("Limit", selection: $draft.v.limit) {
                Text("No limit").tag(0)
                ForEach([25, 50, 100, 250, 500, 1000], id: \.self) { Text("\($0) songs").tag($0) }
            }
        }
    }

    private var buttons: some View {
        let d = draft.v
        let ready = !d.name.trimmingCharacters(in: .whitespaces).isEmpty && SmartPlaylist.check(d.query).query != nil
        return HStack(spacing: 8) {
            Spacer()
            RuleButton(title: "Cancel") { close() }
            RuleButton(title: "Save", filled: true) { save() }.disabled(!ready).opacity(ready ? 1 : 0.4)
        }
    }

    private func save() {
        var p = draft.v
        p.name = p.name.trimmingCharacters(in: .whitespaces)
        SmartPlaylistStore.shared.save(p)
        close()
    }

    @MainActor private func recount() async {
        count.v = nil
        try? await Task.sleep(nanoseconds: 250_000_000)              // wait for a pause in the typing
        guard !Task.isCancelled, let store, let q = SmartPlaylist.check(draft.v.query).query else { return }
        let n = await Task.detached(priority: .userInitiated) { store.count(matching: q) }.value
        if !Task.isCancelled { count.v = n }
    }
}

struct SmartPlaylistDetail: View {
    @EnvironmentObject var m: PlayerModel
    let playlist: SmartPlaylist
    @StateObject private var songs = Box<[TrackDTO]?>(nil)
    @StateObject private var editing = Box<SmartPlaylist?>(nil)

    var body: some View {
        PageScaffold(title: playlist.name, subtitle: subtitle, back: { SmartPlaylistStore.shared.openID = nil }, backTitle: "Playlists") {
            VStack(alignment: .leading, spacing: 24) {
                Text(playlist.query).font(Typo.mono(12)).foregroundStyle(Brand.inkSecondary)
                actions
                list
            }
        }
        .task(id: playlist) { await load() }
        .sheet(item: $editing.v) { p in SmartPlaylistEditor(draft: p, store: m.library.store) { editing.v = nil } }
    }

    private var subtitle: String {
        guard let t = songs.v else { return "Looking…" }
        let minutes = Int((t.reduce(0) { $0 + $1.duration } / 60).rounded())
        return "\(t.count) song\(t.count == 1 ? "" : "s") · \(minutes) minutes · \(playlist.sort.label)"
    }

    private var actions: some View {
        let tracks = songs.v ?? []
        return HStack(spacing: 8) {
            RuleButton(title: "Play", symbol: "play.fill", filled: true) { m.play(tracks: tracks, at: 0) }
            RuleButton(title: "Shuffle", symbol: "shuffle") { m.play(tracks: tracks.shuffled(), at: 0) }
            RuleButton(title: "Add to Queue", symbol: "text.badge.plus") { m.library.onAdd?(tracks, false) }
            RuleButton(title: "Edit", symbol: "pencil") { editing.v = playlist }
            RuleButton(title: "Delete", symbol: "trash") { confirmDelete() }
        }
    }

    @ViewBuilder private var list: some View {
        if let tracks = songs.v {
            if let problem = SmartPlaylist.check(playlist.query).problem { Note(text: problem, color: Brand.caution) }
            else if tracks.isEmpty { EmptyExplainer(icon: "gearshape", title: "Nothing matches yet", text: "Songs appear here as soon as your library has some that fit the rule.") }
            else { SongList(tracks: tracks) }
        }
    }

    @MainActor private func load() async {
        guard let store = m.library.store else { songs.v = []; return }
        let p = playlist
        let found = await Task.detached(priority: .userInitiated) { p.tracks(in: store) }.value
        if !Task.isCancelled { songs.v = found }
    }

    private func confirmDelete() {
        let a = NSAlert()
        a.messageText = "Delete “\(playlist.name)”?"; a.informativeText = "The rule is removed. The songs stay in your library."
        a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel"); a.buttons[0].hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn { SmartPlaylistStore.shared.delete(playlist.id) }
    }
}

// MARK: - Playlist files

@MainActor
enum PlaylistPanels {
    private static func types() -> [UTType] { ["m3u8", "m3u"].compactMap { UTType(filenameExtension: $0) } }

    private static func tell(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        a.runModal()
    }

    static func importPlaylist(into c: CollectionsModel) {
        let p = NSOpenPanel()
        p.allowedContentTypes = types(); p.message = "Choose a playlist (M3U or M3U8)"
        guard p.runModal() == .OK, let url = p.url, let store = c.store else { return }
        do {
            let entries = PlaylistFiles.parse(try TextFile.read(url))
            guard !entries.isEmpty else { tell("Nothing to import", "No songs are listed in this file."); return }
            var found: [String: TrackDTO] = [:]
            let match = PlaylistFiles.match(entries, folder: url.deletingLastPathComponent().path) { asked in
                let hit = store.tracks(paths: asked)
                found.merge(hit) { a, _ in a }
                return Array(hit.keys)
            }
            let tracks = match.paths.compactMap { found[$0] }
            guard !tracks.isEmpty else { tell("Nothing imported", "None of the \(match.missing) songs in this file are in your library. Add their folder first, then import again."); return }
            guard let made = c.create(name: url.deletingPathExtension().lastPathComponent, with: tracks) else { tell("Import failed", "The playlist could not be created."); return }
            c.open(made.id)
            tell("Imported “\(made.name)”", PlaylistFiles.summary(added: made.trackCount, missing: match.missing, repeated: match.repeated))
        } catch {
            tell("Could not read the file", error.localizedDescription)
        }
    }

    static func export(name: String, tracks: [TrackDTO]) {
        let p = NSSavePanel()
        p.allowedContentTypes = UTType(filenameExtension: "m3u8").map { [$0] } ?? []
        p.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".m3u8"
        let relative = NSButton(checkboxWithTitle: "Write paths relative to the playlist file", target: nil, action: nil)
        relative.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        p.accessoryView = relative
        guard p.runModal() == .OK, let url = p.url else { return }
        let folder = relative.state == .on ? realPath(url.deletingLastPathComponent()).path : nil      // library paths are stored resolved
        do { try PlaylistFiles.write(tracks, relativeTo: folder).write(to: url, atomically: true, encoding: .utf8) }
        catch { tell("Could not save the playlist", error.localizedDescription) }
    }
}

// MARK: - CUE sheets

private struct CueDocument: Identifiable {
    let id = UUID()
    let url: URL
    let sheet: CueSheet
}

/// Opens a CUE sheet and lists its tracks.
struct CueSheetButton: View {
    @EnvironmentObject var m: PlayerModel
    @StateObject private var document = Box<CueDocument?>(nil)

    var body: some View {
        RuleButton(title: "Open CUE Sheet", symbol: "opticaldisc") { choose() }
            .sheet(item: $document.v) { d in CueTrackList(model: m, url: d.url, sheet: d.sheet) { document.v = nil } }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = UTType(filenameExtension: "cue").map { [$0] } ?? []; p.message = "Choose a CUE sheet"
        guard p.runModal() == .OK, let url = p.url else { return }
        do { document.v = CueDocument(url: url, sheet: try CueSheet.parse(try TextFile.read(url))) }
        catch {
            let a = NSAlert()
            a.messageText = "Could not open the CUE sheet"; a.informativeText = error.localizedDescription
            a.runModal()
        }
    }
}

private struct CueTrackList: View {
    let model: PlayerModel
    let url: URL
    let sheet: CueSheet
    let close: () -> Void
    @StateObject private var problem = Box<String?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            ScrollView {
                LazyVStack(spacing: 0) { ForEach(sheet.tracks) { t in row(t) } }
            }
            if let p = problem.v { Note(text: p, color: Brand.caution) }
            Note(text: "Choosing a track plays the album file from that point and carries on into the next one.", color: Brand.inkSecondary)
            HStack { Spacer(); RuleButton(title: "Close") { close() } }
        }
        .padding(24).frame(width: 520, height: 520)
    }

    private var header: some View {
        let line = [sheet.performer, sheet.date, sheet.genre].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 4) {
            Text(sheet.title ?? url.deletingPathExtension().lastPathComponent).font(Typo.serif(22, .medium)).lineLimit(2)
            if !line.isEmpty { Text(line).font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary) }
        }
    }

    private func row(_ t: CueTrack) -> some View {
        Button { play(t) } label: {
            HStack(spacing: 12) {
                Text("\(t.number)").font(Typo.mono(11)).foregroundStyle(Brand.inkSecondary).frame(width: 26, alignment: .trailing)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title ?? "Track \(t.number)").font(Typo.sans(13, .medium)).lineLimit(1)
                    if let p = t.performer { Text(p).font(Typo.sans(11.5)).foregroundStyle(Brand.inkSecondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
                Text(fmtDuration(CueSheet.seconds(t.index01).rounded(.down))).font(Typo.mono(11)).foregroundStyle(Brand.inkSecondary)
            }
            .padding(.vertical, 7).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func play(_ t: CueTrack) {
        guard let audio = CueSheet.audioFile(named: t.file, beside: url) else {
            problem.v = "“\(t.file)” was not found next to the CUE sheet."
            return
        }
        problem.v = nil
        let path = realPath(audio).path
        let album = model.library.store?.track(path: path)
            ?? TrackDTO(id: path, path: path, title: sheet.title ?? audio.deletingPathExtension().lastPathComponent, duration: 0, codec: "", sampleRate: 0, bitDepth: 0,
                        channels: 0, releaseTitle: sheet.title, credits: [], genres: [])
        model.play(tracks: [album], at: 0)
        let start = CueSheet.seconds(t.index01)
        if start > 0, let first = model.items.first { model.play(first.id, at: start) }
    }
}
