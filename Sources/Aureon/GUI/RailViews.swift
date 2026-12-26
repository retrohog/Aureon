import SwiftUI
import UniformTypeIdentifiers

// The rail down the left: what the person put there, each a symbol or a small picture over its name. It scrolls when it is long, can be
// reordered by dragging, and the button under it opens the editor.

struct PulseRail: View {
    @EnvironmentObject var m: PlayerModel
    var wide = false
    var body: some View { RailColumn(wide: wide, lib: m.library, collections: m.collections) }
}

/// What the pinned albums and artists are looked up again for.
private struct RailLookup: Equatable {
    var ids: [String]
    var revision: Int64
    var releases: Int
}

private struct RailColumn: View {
    @EnvironmentObject var m: PlayerModel
    let wide: Bool
    @ObservedObject var lib: LibraryModel
    @ObservedObject var collections: CollectionsModel
    @ObservedObject private var smart = SmartPlaylistStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var albums: [String: ReleaseDTO] = [:]
    @State private var gone: Set<String> = []          // pinned albums and artists the library no longer has
    @State private var viewport: CGFloat = 0
    @State private var content: CGRect = .zero
    @State private var dragged: String?
    @State private var editing = false

    private var visible: [RailEntry] {
        m.rail.visible(playlists: Set(collections.playlists.map(\.id)), smartPlaylists: Set(smart.list.map { $0.id.uuidString }), gone: gone)
    }

    /// In the Paper theme the wide sidebar is a card on the window.
    private var card: Bool { wide && m.theme.hasCapsuleBar }

    var body: some View {
        VStack(spacing: 0) {
            scroller
            if !wide { editButton }
        }
        .padding(.top, card ? 10 : 4).padding(.bottom, card ? 6 : 0)
        .background { if card { RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Brand.panel2) } }
        .padding(m.layout.sidebarRight ? .trailing : .leading, card ? 16 : 0).padding(m.layout.sidebarRight ? .leading : .trailing, card ? 8 : 0)
        .padding(.top, card ? 4 : 0)
        .frame(width: wide ? WindowLayout.wideWidth : Metrics.railWidth)
        .accessibilityElement(children: .contain)
        .task(id: lookup) { await lookUp() }
    }

    private var scroller: some View {
        ScrollView(.vertical, showsIndicators: false) {
            Group { if wide { groups } else { items } }
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("rail.scroll")) }) { content = $0 }
        }
        .coordinateSpace(name: "rail.scroll")
        .scrollBounceBasedOnSize()
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { viewport = $0 }
        .mask { RailFade(top: content.minY < -0.5, bottom: content.maxY > viewport + 0.5) }
    }

    private var items: some View {
        let list = visible
        let selected = RailLayout.selected(in: list, on: m.railScreen)?.id
        return VStack(spacing: 3) {
            ForEach(list) { e in row(e, in: list, on: e.id == selected) }
        }
    }

    /// The pages of the library, always at the top of the wide sidebar.
    private static let libraryPages: [RailEntry] = [.page(.albums), .page(.artists), .page(.songs)]

    private var groups: some View {
        let list = visible, fixed = Self.libraryPages
        let pins = list.filter(\.isItem)
        let more = list.filter { e in !e.isItem && e.id != RailEntry.destination(.library).id && e.id != RailEntry.destination(.home).id && !fixed.contains { $0.id == e.id } }
        let selected = RailLayout.selected(in: [.destination(.home)] + fixed + pins + more, on: m.railScreen)?.id
        return VStack(alignment: .leading, spacing: 2) {
            plain(.destination(.home), on: selected)
            RailItem(entry: RailEntry(kind: .page, ref: Tab.player.rawValue), title: "Now Playing", on: false, album: nil, wide: true) { withAnimation(Motion.page) { m.go(.tab(.player)) } }
            heading("Library")
            ForEach(fixed) { plain($0, on: selected) }
            HStack(alignment: .bottom, spacing: 0) { heading("Your pins"); Spacer(minLength: 4); editButton.padding(.trailing, 6) }
            if pins.isEmpty { Text("Playlists, albums and artists you pin are listed here.").font(Typo.sans(12)).foregroundStyle(Brand.inkTertiary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10).padding(.bottom, 4) }
            ForEach(pins) { row($0, in: pins, on: $0.id == selected) }
            if !more.isEmpty { heading("More"); ForEach(more) { row($0, in: more, on: $0.id == selected) } }
        }
        .padding(.horizontal, 8).padding(.bottom, 8)
    }

    private func heading(_ s: String) -> some View {
        Text(s).font(Typo.sans(12, .medium)).foregroundStyle(Brand.inkTertiary).padding(.leading, 10).padding(.top, 14).padding(.bottom, 4)
    }

    private func plain(_ e: RailEntry, on selected: String?) -> some View {
        RailItem(entry: e, title: title(e), on: e.id == selected, album: nil, wide: true, count: count(e)) { withAnimation(Motion.page) { m.open(rail: e) } }
    }

    private func count(_ e: RailEntry) -> Int? {
        guard m.layout.counts, e.kind == .page else { return nil }
        switch Tab(rawValue: e.ref) {
        case .albums?: return lib.stats.releases
        case .artists?: return lib.stats.artists
        case .songs?: return lib.stats.tracks
        default: return nil
        }
    }

    private func row(_ e: RailEntry, in list: [RailEntry], on: Bool) -> some View {
        RailItem(entry: e, title: title(e), on: on, album: albums[e.ref], wide: wide) {
            withAnimation(Motion.page) { m.open(rail: e) }
        }
        .contextMenu { menu(e, in: list) }
        .onDrag {
            dragged = e.id
            return NSItemProvider(object: e.id as NSString)
        }
        .onDrop(of: [UTType.text], delegate: RailDrop(target: e.id, dragged: $dragged, model: m, animation: reduceMotion ? nil : Motion.glide))
    }

    /// Moving here goes past the neighbour that is on screen, not one that is hidden.
    @ViewBuilder private func menu(_ e: RailEntry, in list: [RailEntry]) -> some View {
        let i = list.firstIndex { $0.id == e.id } ?? 0
        Button("Move up") { if i > 0 { m.rail.move(e.id, to: list[i - 1].id, after: false) } }.disabled(i == 0)
        Button("Move down") { if i + 1 < list.count { m.rail.move(e.id, to: list[i + 1].id, after: true) } }.disabled(i + 1 >= list.count)
        Button("Remove from side rail") { m.rail.remove(e.id) }
        Divider()
        Button("Edit side rail…") { editing = true }
    }

    private var editButton: some View {
        Button { editing.toggle() } label: { Image(systemName: "plus") }
            .buttonStyle(RoundIconStyle(on: editing, size: 26))
            .help("Edit side rail").accessibilityLabel("Edit side rail").accessibilityValue(editing ? "Open" : "Closed")
            .layoutProbe("rail.edit")
            .windowPopover(isPresented: $editing, edge: .trailing) { RailEditor(popover: true).environmentObject(m) }
            .padding(.vertical, 2)
    }

    /// The name as it is now (a playlist may have been renamed since it was pinned).
    private func title(_ e: RailEntry) -> String {
        switch e.kind {
        case .playlist: collections.playlists.first { $0.id == e.ref }?.name ?? e.name
        case .smartPlaylist: smart.list.first { $0.id.uuidString == e.ref }?.name ?? e.name
        case .album: albums[e.ref]?.title ?? e.name
        default: e.title
        }
    }

    private var lookup: RailLookup {
        RailLookup(ids: m.rail.entries.filter { $0.kind == .album || $0.kind == .artist }.map(\.id), revision: lib.stats.revision, releases: lib.stats.releases)
    }

    @MainActor private func lookUp() async {
        let wanted = m.rail.entries.filter { $0.kind == .album || $0.kind == .artist }
        guard !wanted.isEmpty, let store = lib.store else { albums = [:]; gone = []; return }
        let result = await Task.detached(priority: .userInitiated) { () -> (found: [String: ReleaseDTO], gone: Set<String>) in
            var found: [String: ReleaseDTO] = [:], gone = Set<String>()
            for e in wanted {
                if e.kind == .artist { if !store.hasParty(id: e.ref) { gone.insert(e.id) } }
                else if let a = store.release(id: e.ref) { found[e.ref] = a }
                else { gone.insert(e.id) }
            }
            return (found, gone)
        }.value
        albums = result.found; gone = result.gone
    }
}

/// Soft edges where there is more of the rail above or below.
private struct RailFade: View {
    let top: Bool
    let bottom: Bool
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [top ? .clear : .black, .black], startPoint: .top, endPoint: .bottom).frame(height: 16)
            Color.black
            LinearGradient(colors: [.black, bottom ? .clear : .black], startPoint: .top, endPoint: .bottom).frame(height: 16)
        }
    }
}

private struct RailDrop: DropDelegate {
    let target: String
    @Binding var dragged: String?
    let model: PlayerModel
    let animation: Animation?

    func validateDrop(info: DropInfo) -> Bool { dragged != nil }
    func dropEntered(info: DropInfo) {
        guard let id = dragged, id != target else { return }
        MainActor.assumeIsolated { withAnimation(animation) { model.rail.drag(id, onto: target) } }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragged = nil; return true }
}

private struct RailItem: View {
    @EnvironmentObject var m: PlayerModel
    let entry: RailEntry
    let title: String
    let on: Bool
    let album: ReleaseDTO?
    var wide = false
    var count: Int? = nil
    let action: () -> Void
    @StateObject private var hover = Box(false)

    private var raised: Bool { wide && on && m.theme.hasCapsuleBar }
    private var playing: Bool { entry.kind == .station && m.isActive && m.current?.station?.id == entry.ref }

    var body: some View {
        Button(action: action) {
            label
                .foregroundStyle(on || hover.v ? Brand.ink : Brand.inkSecondary)
                .frame(width: wide ? nil : 60, height: wide ? 38 : 48)          // the seven default ones still fit the smallest window
                .background(RoundedRectangle(cornerRadius: Metrics.radius(12), style: .continuous).fill(raised ? Brand.tile : on ? Brand.panel2 : Brand.ink.opacity(hover.v ? 0.06 : 0))
                    .shadow(color: .black.opacity(raised ? 0.1 : 0), radius: 4, y: 2))
                .contentShape(RoundedRectangle(cornerRadius: Metrics.radius(12), style: .continuous))
        }
        .buttonStyle(.plain).onHover { hover.v = $0 }
        .animation(Motion.touch, value: hover.v)
        .animation(TabMotion.animation, value: on)
        .help(title)
        .accessibilityLabel(title).accessibilityValue(spokenValue).layoutProbe("rail.\(entry.probeName)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var spokenValue: String {
        if !entry.isItem { return "" }
        return playing ? entry.kindName + ", playing" : entry.kindName
    }

    @ViewBuilder private var label: some View {
        if wide {
            HStack(spacing: 10) {
                picture.scaleEffect(entry.isItem ? 0.87 : 0.85).frame(width: 28).foregroundStyle(raised ? Brand.accentText : on || hover.v ? Brand.ink : Brand.inkSecondary)
                Text(title).font(Typo.sans(14, on ? .medium : .regular)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if let count, count > 0 { Text(count.formatted()).font(Typo.sans(12)).monospacedDigit().foregroundStyle(Brand.inkTertiary) }
            }
            .padding(.horizontal, 8)
        } else {
            VStack(spacing: entry.isItem ? 2 : 3) {
                picture
                Text(title).font(Typo.sans(11, on ? .medium : .regular)).lineLimit(1).truncationMode(.tail)
            }
        }
    }

    @ViewBuilder private var picture: some View {
        if entry.isItem {
            RailArt(entry: entry, title: title, album: album)
                .frame(width: 30, height: 30)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Brand.accent, lineWidth: playing ? 1.5 : 0))
        } else if entry.kind == .destination && entry.ref == RailDestination.soulseek.rawValue {
            SoulseekMark(size: 22).frame(height: 24)
        } else {
            Image(systemName: entry.icon).font(Typo.sans(20, .regular)).frame(height: 24)
        }
    }
}

/// The small picture of a pinned item: its cover, portrait or logo, else a tile with a symbol.
private struct RailArt: View {
    let entry: RailEntry
    let title: String
    let album: ReleaseDTO?

    var body: some View {
        switch entry.kind {
        case .album: RailCover(title: title, album: album)
        case .artist: RailPortrait(id: entry.ref, name: title)
        case .station:
            RemoteImage(url: entry.station?.favicon, seed: title, corner: 6, maxPixel: 96, symbol: entry.icon)
        default: tile
        }
    }

    private var tile: some View {
        let pal = ArtPalette.fallback(seed: title)
        return ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(LinearGradient(colors: [pal.grid[0].color, pal.grid[8].color], startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: entry.icon).font(Typo.sans(14, .regular)).foregroundStyle(Brand.inkSecondary)
        }
    }
}

private struct RailCover: View {
    @EnvironmentObject var art: AlbumArt
    let title: String
    let album: ReleaseDTO?

    var body: some View {
        let missing = album.map { art.info[$0.id] == nil } ?? false
        CoverView(image: album.flatMap { art.info[$0.id]?.image }, palette: ArtPalette.fallback(seed: title), corner: 6)
            .task(id: missing) { if missing, let album { art.load(album) } }
    }
}

private struct RailPortrait: View {
    @EnvironmentObject var art: ArtistArt
    let id: String
    let name: String

    var body: some View {
        Avatar(name: name, image: art.info[id]?.image, size: 30)
            .onAppear { art.load(id: id, name: name) }
    }
}

/// "Pin to side rail", for the right-click menu of anything that can sit on the rail.
struct RailPinButton: View {
    @EnvironmentObject var m: PlayerModel
    let entry: RailEntry
    var body: some View {
        Button(m.rail.contains(entry) ? "Unpin from side rail" : "Pin to side rail") { m.togglePin(entry) }
    }
}

// MARK: - Editor

/// What is on the rail and what can be added: the popover of the rail's button, and a card in Settings → Pages.
struct RailEditor: View {
    var popover: Bool
    @EnvironmentObject var m: PlayerModel
    var body: some View { RailEditorBody(popover: popover, collections: m.collections, radio: m.radio) }
}

private struct RailEditorGroup: Identifiable {
    var id: String
    var entries: [RailEntry]
}

private struct RailEditorBody: View {
    var popover: Bool
    @EnvironmentObject var m: PlayerModel
    @ObservedObject var collections: CollectionsModel
    @ObservedObject var radio: RadioModel
    @ObservedObject private var smart = SmartPlaylistStore.shared
    @StateObject private var query = Box("")

    var body: some View {
        if popover {
            ScrollView(.vertical) { content.padding(16) }.frame(width: 320, height: 400)
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            if popover { Text("Side rail").font(Typo.serif(18, .regular)) }
            current
            additions
            Button("Reset to default") { m.rail.reset() }.padding(.top, 8)
        }
    }

    private var current: some View {
        let list = m.rail.entries
        return VStack(alignment: .leading, spacing: 4) {
            heading("On the rail")
            if list.isEmpty { Note(text: "The rail is empty. Add something below.") }
            ForEach(list) { e in
                currentRow(e, first: e.id == list.first?.id, last: e.id == list.last?.id)
            }
        }
    }

    private func currentRow(_ e: RailEntry, first: Bool, last: Bool) -> some View {
        let name = title(e)
        return HStack(spacing: 10) {
            Image(systemName: e.icon).frame(width: 20).foregroundStyle(Brand.accent).accessibilityHidden(true)
            Text(name).lineLimit(1)
            Spacer(minLength: 8)
            Button { m.rail.move(e.id, by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(first).help("Move up").accessibilityLabel("Move \(name) up")
            Button { m.rail.move(e.id, by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(last).help("Move down").accessibilityLabel("Move \(name) down")
            Button { m.rail.remove(e.id) } label: { Image(systemName: "minus.circle") }
                .help("Remove from side rail").accessibilityLabel("Remove \(name) from side rail")
        }
        .buttonStyle(.borderless)
    }

    private var additions: some View {
        let all = groups
        let q = query.v.trimmingCharacters(in: .whitespaces)
        let shown = all.map { g in RailEditorGroup(id: g.id, entries: g.entries.filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) }) }
        let long = all.reduce(0) { $0 + $1.entries.count } > 10
        return VStack(alignment: .leading, spacing: 4) {
            if long {
                TextField("Find something to add", text: $query.v).textFieldStyle(.plain).ruleField()
                    .accessibilityLabel("Find something to add").padding(.top, 8)
            }
            ForEach(shown.filter { !$0.entries.isEmpty }) { g in
                heading("Add · " + g.id)
                ForEach(g.entries) { e in addRow(e) }
            }
        }
    }

    private func addRow(_ e: RailEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: e.icon).frame(width: 20).foregroundStyle(Brand.inkSecondary).accessibilityHidden(true)
            Text(e.title).lineLimit(1)
            Spacer(minLength: 8)
            Button { m.rail.add(e) } label: { Image(systemName: "plus.circle") }
                .buttonStyle(.borderless).help("Add to side rail").accessibilityLabel("Add \(e.title) to side rail")
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(Typo.caption.weight(.semibold)).foregroundStyle(Brand.inkSecondary).padding(.top, 8)
            .accessibilityAddTraits(.isHeader)
    }

    private var groups: [RailEditorGroup] {
        var pages: [RailEntry] = RailEntry.destinations.map { RailEntry.destination($0) }
        pages += RailEntry.pages.map { RailEntry.page($0) }
        pages.append(.dj)
        var lists: [RailEntry] = collections.playlists.map { RailEntry.playlist(id: $0.id, name: $0.name) }
        lists += smart.list.map { RailEntry.smart($0) }
        var seen = Set<String>()
        let stations = (radio.favorites + radio.custom).filter { seen.insert($0.id).inserted }.map { RailEntry.station($0) }
        let settings = SettingsSection.allCases.map { RailEntry.settings($0) }
        let all = [RailEditorGroup(id: "Pages", entries: pages), RailEditorGroup(id: "Playlists", entries: lists),
                   RailEditorGroup(id: "Stations", entries: stations), RailEditorGroup(id: "Settings", entries: settings)]
        return all.map { g in RailEditorGroup(id: g.id, entries: g.entries.filter { !m.rail.contains($0) }) }
    }

    private func title(_ e: RailEntry) -> String {
        switch e.kind {
        case .playlist: collections.playlists.first { $0.id == e.ref }?.name ?? e.name + " (not found)"
        case .smartPlaylist: smart.list.first { $0.id.uuidString == e.ref }?.name ?? e.name + " (not found)"
        default: e.title
        }
    }
}
