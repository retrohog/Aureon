import SwiftUI
import AppKit
import ImageIO

// The covers that drift down the left side of the setup: what to show (the model), where the pictures come from, and the two columns.
// Drawn covers are there at once; well-known records looked up online and then the person's own albums take their places.

struct WallCover {
    /// In rising order of preference: a cover only ever replaces one of its own kind or a lesser one.
    enum Kind: Int, Comparable {
        case drawn, online, own
        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }
    let id: String
    let kind: Kind
    let image: CGImage
}

@MainActor
final class CoverWallModel: ObservableObject {
    nonisolated static let rows = 7
    nonisolated static let slotCount = rows * 2

    /// The covers on the wall, the left column first. No cover is on it twice.
    @Published private(set) var slots: [WallCover]
    @Published private(set) var moving = false
    /// Set once the step about music is behind.
    var ownAllowed = false
    private var spare: [WallCover]
    private var lastSlot = -1
    private var travelled = 0.0
    private var since: Date?
    private var task: Task<Void, Never>?

    init(drawn: [WallCover] = DrawnCovers.all()) {
        let mixed = drawn.shuffled()
        slots = Array(mixed.prefix(Self.slotCount))
        spare = Array(mixed.dropFirst(Self.slotCount))
    }

    nonisolated static func moves(inFront: Bool, reduceMotion: Bool) -> Bool { inFront && !reduceMotion }

    /// How long the wall has been in motion; it does not advance while it stands.
    func seconds(at date: Date) -> Double { travelled + (since.map { date.timeIntervalSince($0) } ?? 0) }

    func contains(_ id: String) -> Bool { slots.contains { $0.id == id } }

    /// Puts a cover in place of one of the least preferred on the wall; returns the one taken off, or nil when nothing changed.
    @discardableResult
    func offer(_ cover: WallCover) -> WallCover? {
        guard !contains(cover.id), let least = slots.map(\.kind).min(), cover.kind >= least else { return nil }
        let open = slots.indices.filter { slots[$0].kind == least }
        guard let i = open.filter({ $0 != lastSlot }).randomElement() ?? open.first else { return nil }
        let old = slots[i]
        slots[i] = cover
        lastSlot = i
        return old
    }

    /// Swaps in a drawn cover that is waiting, for when there is nothing better.
    private func offerSpare() {
        guard !spare.isEmpty else { return }
        let next = spare.removeFirst()
        spare.append(offer(next) ?? next)
    }

    /// Starts or stops the drifting and the changing of covers.
    func update(moving on: Bool, fetcher: ArtworkFetcher? = nil, online: Bool = false, store: LibraryStore? = nil) {
        guard on != moving else { return }
        moving = on
        if on {
            since = Date()
            task = Task(priority: .utility) { [weak self] in await self?.run(fetcher: fetcher, online: online, store: store) }
        } else {
            travelled = seconds(at: Date())
            since = nil
            task?.cancel()
            task = nil
        }
    }

    /// One cover at a time: the person's own when there is a new one, else a well-known one, else a drawn one.
    private func run(fetcher: ArtworkFetcher?, online: Bool, store: LibraryStore?) async {
        let albums = WallAlbum.all.shuffled()
        var next = 0, failures = 0, mine: [ReleaseDTO] = [], mineNext = 0, quick = true
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: quick ? 700_000_000 : 3_500_000_000)
            if Task.isCancelled { return }
            var found: WallCover?
            if ownAllowed, let store {
                if mineNext >= mine.count { mine = await WallImage.releases(store); mineNext = 0 }
                if mineNext < mine.count {
                    let r = mine[mineNext]
                    mineNext += 1
                    if !contains("own:" + r.id), let image = await WallImage.own(r, store: store, fetcher: fetcher) {
                        found = WallCover(id: "own:" + r.id, kind: .own, image: image)
                    }
                }
            }
            // offline, five misses in a row are enough: stop asking
            let wanted = slots.contains { $0.kind != .own }
            if found == nil, wanted, online, failures < 5, let fetcher {
                let album = albums[next % albums.count]
                next += 1
                if !contains(album.id) {
                    if let image = await WallImage.online(album, fetcher: fetcher) {
                        failures = 0
                        found = WallCover(id: album.id, kind: .online, image: image)
                    } else {
                        failures += 1
                    }
                }
            }
            if Task.isCancelled { return }
            if let found { offer(found) } else { offerSpare() }
            // fill the wall briskly while real covers arrive, then change one every few seconds
            quick = found != nil && slots.contains { $0.kind == .drawn }
        }
    }
}

enum WallImage {
    /// A cover decoded no larger than the wall needs.
    static func small(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 300]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Through the app's artwork lookup, which keeps what it finds in its own cache.
    static func online(_ album: WallAlbum, fetcher: ArtworkFetcher) async -> CGImage? {
        guard let data = await fetcher.cover(artist: album.artist, album: album.album) else { return nil }
        return small(data)
    }

    static func releases(_ store: LibraryStore) async -> [ReleaseDTO] {
        await Task.detached(priority: .utility) { store.releasePage(AlbumQuery(sort: .added, ascending: false), offset: 0, limit: 60) }.value
    }

    static func own(_ release: ReleaseDTO, store: LibraryStore, fetcher: ArtworkFetcher?) async -> CGImage? {
        await Task.detached(priority: .utility) {
            let info = await AlbumArt.cover(for: release, store: store, fetcher: fetcher, online: false, cache: .shared)
            return info.image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }.value
    }
}

struct CoverWallView: View {
    @ObservedObject var wall: CoverWallModel
    let ownAllowed: Bool
    @EnvironmentObject var m: PlayerModel
    @Environment(\.controlActiveState) private var activity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let pitch: CGFloat = WallTile.side + 12

    var body: some View {
        let moves = CoverWallModel.moves(inFront: activity != .inactive, reduceMotion: reduceMotion)
        return GeometryReader { geo in columns(height: geo.size.height) }
            .onAppear { wall.ownAllowed = ownAllowed; drive(moves) }
            .onChangeCompat(of: moves) { _, now in drive(now) }
            .onChangeCompat(of: ownAllowed) { _, now in wall.ownAllowed = now }
            .onDisappear { wall.update(moving: false) }
            .accessibilityHidden(true)
    }

    private func drive(_ on: Bool) {
        let online = m.fetchMissingArt && ProcessInfo.processInfo.environment["AUREON_OFFLINE"] == nil
        wall.update(moving: on, fetcher: m.artFetcher, online: online, store: m.library.store)
    }

    /// Each column repeats its covers often enough to fill the height, and wraps after one full set, so the drift never ends or jumps.
    private func columns(height: CGFloat) -> some View {
        let period = Self.pitch * CGFloat(CoverWallModel.rows)
        let copies = Int((height / period).rounded(.up)) + 1
        let left = Array(wall.slots.prefix(CoverWallModel.rows))
        let right = Array(wall.slots.dropFirst(CoverWallModel.rows))
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !wall.moving)) { timeline in
            let t = CGFloat(wall.seconds(at: timeline.date))
            HStack(alignment: .top, spacing: 12) {
                WallColumn(covers: left, copies: copies).offset(y: -(t * 13.5).truncatingRemainder(dividingBy: period))
                WallColumn(covers: right, copies: copies).offset(y: (t * 11).truncatingRemainder(dividingBy: period) - period)
            }
            .frame(width: 300, height: height, alignment: .top)
        }
        .clipped()
    }
}

private struct WallColumn: View {
    let covers: [WallCover]
    let copies: Int

    var body: some View {
        VStack(spacing: 12) {
            ForEach(0..<copies, id: \.self) { _ in
                ForEach(covers.indices, id: \.self) { WallTile(cover: covers[$0]) }
            }
        }
        .fixedSize()
    }
}

private struct WallTile: View {
    static let side: CGFloat = 150
    let cover: WallCover

    var body: some View {
        ZStack {
            Image(decorative: cover.image, scale: 1).resizable().scaledToFill()
                .frame(width: Self.side, height: Self.side)
                .id(cover.id).transition(.opacity)
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.easeInOut(duration: 1.2), value: cover.id)
    }
}
