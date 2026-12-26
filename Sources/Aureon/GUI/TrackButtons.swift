import SwiftUI
import UniformTypeIdentifiers

// What every list of songs shares: the two buttons on a song (add to the queue, add to a playlist) and putting rows in order by dragging them.

/// Add to the queue and add to a playlist, on any song.
struct TrackButtons: View {
    @EnvironmentObject var m: PlayerModel
    let path: String
    /// Saves looking the song up when the row already has it.
    var track: TrackDTO? = nil
    /// Off in the queue itself.
    var queue = true
    var size: CGFloat = 14
    /// The colour on a surface that does not follow the theme, like the album card of the shelf.
    var ink: Color? = nil
    @StateObject private var open = Box(false)
    @StateObject private var added = Box(false)

    nonisolated static let hit: CGFloat = 26
    nonisolated static let width: CGFloat = 52

    var body: some View {
        HStack(spacing: 0) {
            if queue {
                Button { addToQueue() } label: { Image(systemName: added.v ? "checkmark" : "text.badge.plus") }
                    .help(added.v ? "Added to the queue" : "Add to queue").accessibilityLabel("Add to queue").layoutProbe("song.queue")
            }
            Button { open.v = true } label: { Image(systemName: "plus.circle") }
                .help("Add to a playlist").accessibilityLabel("Add to a playlist").layoutProbe("song.playlist")
                .windowPopover(isPresented: Binding(get: { open.v }, set: { open.v = $0 }), edge: .leading) { PlaylistPicker(path: path) }
        }
        .buttonStyle(TrackButtonStyle(size: size, ink: ink))
    }

    private func addToQueue() {
        m.addToQueue(path: path, track: track)
        added.v = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [added] in added.v = false }
    }
}

private struct TrackButtonStyle: ButtonStyle {
    let size: CGFloat
    let ink: Color?
    func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration, size: size, ink: ink) }
    private struct Inner: View {
        let configuration: Configuration
        let size: CGFloat
        let ink: Color?
        @StateObject private var hover = Box(false)
        var body: some View {
            let strong = ink ?? Brand.ink, lit = hover.v || configuration.isPressed
            configuration.label.font(Typo.sans(size, .regular))
                .foregroundStyle(lit ? strong : (ink?.opacity(0.8) ?? Brand.inkSecondary))
                .frame(width: TrackButtons.hit, height: TrackButtons.hit)
                .background(Circle().fill(strong.opacity(lit ? 0.1 : 0)))
                .contentShape(Circle())
                .onHover { hover.v = $0 }
        }
    }
}

extension PlayerModel {
    /// Adds one song to the end of the queue, whether or not it is in the library.
    func addToQueue(path: String, track: TrackDTO? = nil) {
        if let t = track ?? (PodcastPath.isPodcast(path) ? PodcastShelf.shared.track(path) : library.store?.track(path: path)) { addTracks([t], play: false) }
        else if !path.contains("://") { add(urls: [URL(fileURLWithPath: path)]) }
    }
}

/// New Playlist and every playlist, for a menu. The songs are read when one is chosen.
struct PlaylistChoiceItems: View {
    @EnvironmentObject var c: CollectionsModel
    let tracks: () -> [TrackDTO]

    var body: some View {
        Button("New Playlist…") {
            let songs = tracks()
            guard let first = songs.first else { return }
            if let name = promptForText(title: "New Playlist", message: songs.count == 1 ? "“\(first.title)” will be added to it." : "\(songs.count) songs will be added to it.", placeholder: "Playlist name", confirm: "Create") { c.create(name: name, with: songs) }
        }
        if !c.playlists.isEmpty { Divider() }
        ForEach(c.playlists) { p in Button(p.name) { c.add(tracks(), to: p.id) } }
    }
}

/// Adds a whole album, artist or list to a playlist: the round button of an album page, or the pill beside Play and Shuffle.
struct AddAllToPlaylist: View {
    let tracks: [TrackDTO]
    var round = false

    var body: some View {
        let menu = Menu { PlaylistChoiceItems { tracks } } label: {
            Image(systemName: "plus.circle")
        }
        .menuStyle(.button).menuIndicator(.hidden)
        Group {
            if round { menu.buttonStyle(RoundIconStyle(size: 44)) } else { menu.buttonStyle(RuleButtonStyle()) }
        }
        .fixedSize().disabled(tracks.isEmpty).help("Add to a playlist").accessibilityLabel("Add to a playlist")
    }
}

// MARK: - Dragging rows

/// Nothing outside the app offers this type, so files dropped on a row still reach the window.
private let rowDrag = UTType.json

extension View {
    /// The row can be dragged to another place in its list; `move` runs each time it passes over another row.
    func reorders<ID: Hashable>(_ id: ID, dragged: Box<ID?>, move: @escaping (ID) -> Void) -> some View {
        onDrag {
            dragged.v = id
            return NSItemProvider(item: Data("{}".utf8) as NSData, typeIdentifier: rowDrag.identifier)
        }
        .onDrop(of: [rowDrag], delegate: ArrangeDrop(target: id, dragged: Binding(get: { dragged.v }, set: { dragged.v = $0 }), move: move))
    }
}

struct ArrangeDrop<Item: Hashable>: DropDelegate {
    let target: Item
    @Binding var dragged: Item?
    let move: (Item) -> Void
    func validateDrop(info: DropInfo) -> Bool { dragged != nil }
    func dropEntered(info: DropInfo) { if let d = dragged, d != target { move(d) } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragged = nil; return true }
}
