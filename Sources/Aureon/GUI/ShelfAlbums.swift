import SwiftUI
import AppKit

// The Albums page as a shelf: every album is a coloured spine, and the one pulled out shows its cover and songs.

/// The colours a cover gives its spine and the card beside it when the record is pulled out.
struct ShelfTint: Equatable, Sendable {
    var spine: RGB, spineInk: RGB
    var ground: RGB, quiet: RGB, accent: RGB, onAccent: RGB

    /// `main` and `second` are the strongest hues of the cover, `mean` its average colour.
    init(main: RGB, second: RGB, mean: RGB) {
        let m = main.hsb, average = mean.hsb
        let plain = m.s < 0.15 || average.s < 0.16                 // black, white and grey covers keep their own tone
        spine = plain ? mean.with(brightness: min(0.95, max(0.12, average.v)))
                      : RGB(h: m.h, s: min(0.8, max(0.35, average.s * 1.2)), v: min(0.85, max(0.32, average.v * 1.35)))
        spineInk = WCAG.onColor(spine)
        ground = RGB(h: m.h, s: m.s < 0.15 ? m.s : (plain ? 0.35 : 0.7), v: 0.25)
        quiet = WCAG.fit(ground.mixed(with: RGB(1, 1, 1), 0.62), against: ground, minimum: 4.5)
        accent = WCAG.fit(second.with(saturation: min(0.5, second.hsb.s), brightness: 0.88), against: ground, minimum: 4.5)
        onAccent = WCAG.onColor(accent)
    }

    static func make(from image: CGImage) -> ShelfTint {
        let hues = BackdropRenderer.dominantHues(of: image, light: false, saturation: 1)
        return ShelfTint(main: hues[0], second: hues[1], mean: mean(of: image) ?? hues[0])
    }

    /// An album without a cover: colours that follow from its title.
    static func fallback(_ title: String) -> ShelfTint {
        let p = ArtPalette.fallback(seed: title)
        return ShelfTint(main: p.accent, second: p.accent, mean: p.grid[4])
    }

    private static func mean(of image: CGImage) -> RGB? {
        let n = 16
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var r = 0.0, g = 0.0, b = 0.0
        for i in 0..<(n * n) { r += Double(p[i * 4]); g += Double(p[i * 4 + 1]); b += Double(p[i * 4 + 2]) }
        let k = Double(n * n) * 255
        return RGB(r / k, g / k, b / k)
    }
}

enum ShelfMath {
    static let spine: CGFloat = 45
    static let card: CGFloat = 300

    /// The height of the shelf, which is also the side of the open cover: as large as the page allows with a spine still showing on either side.
    static func side(width: CGFloat, height: CGFloat) -> CGFloat {
        max(240, min(640, height - 200, width - card - 2 * spine))
    }

    /// The letter a title or name is filed under ("#" for digits and everything outside A to Z).
    static func letter(_ name: String) -> Character {
        guard let c = LibraryStore.fold(name).first, ("a"..."z").contains(c) else { return "#" }
        return Character(c.uppercased())
    }
}

/// Which record is pulled out, with its songs and large cover, and the colours of the spines seen so far. Kept by the library, so the shelf is as it was left.
@MainActor
final class ShelfModel: ObservableObject {
    struct Record { var id: String; var tracks: [TrackDTO]; var cover: NSImage? }

    @Published private(set) var open = 0
    @Published private(set) var album: ReleaseDTO?
    @Published private(set) var record: Record?
    @Published private(set) var tints: [String: ShelfTint] = [:]
    private var query: AlbumQuery?
    private var asked = Set<String>()

    func pull(_ index: Int, _ a: ReleaseDTO?) { open = index; album = a }

    /// Another order or filter is another shelf: it starts at the beginning.
    func reset(for q: AlbumQuery) {
        guard q != query else { return }
        if query != nil { open = 0; album = nil }
        query = q
    }

    /// After a page of albums has arrived: the open place takes the album that is there now.
    func refresh(from pager: AlbumPager) {
        if pager.total > 0, open >= pager.total { open = pager.total - 1; album = nil }
        if let a = pager.peek(open), a != album { album = a }
    }

    func tint(_ a: ReleaseDTO) -> ShelfTint { tints[key(a)] ?? .fallback(a.title) }

    func colour(_ a: ReleaseDTO, from image: NSImage?) {
        let k = key(a)
        guard !asked.contains(k), let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        asked.insert(k)
        Task.detached(priority: .utility) {
            let t = ShelfTint.make(from: cg)
            await MainActor.run { self.tints[k] = t }
        }
    }

    func loadRecord(store: LibraryStore?, cache: ArtCache) {
        guard let a = album, let store else { return }
        Task.detached(priority: .userInitiated) {
            let tracks = store.tracks(releaseID: a.id)
            var cover: NSImage?
            if case .hit(let h) = cache.lookup(.album(id: a.id, stamp: a.artStamp ?? 0)), let cg = cache.large(h) { cover = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }
            await MainActor.run { [cover] in if self.album?.id == a.id { self.record = Record(id: a.id, tracks: tracks, cover: cover) } }
        }
    }

    /// The album's id and the age of its files, so a new cover gets new colours.
    private func key(_ a: ReleaseDTO) -> String { "\(a.id)|\(a.artStamp ?? 0)" }
}

struct ShelfAlbums: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var art: AlbumArt
    @ObservedObject var pager: AlbumPager
    @ObservedObject var shelf: ShelfModel
    let query: AlbumQuery
    let side: CGFloat
    let openPage: (ReleaseDTO) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 14) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(0..<pager.total, id: \.self) { i in place(i).onAppear { pager.ensure(i) } }
                    }
                }
                .frame(height: side)
                .onAppear { let i = shelf.open; DispatchQueue.main.async { proxy.scrollTo(i, anchor: .center) } }
                .onChangeCompat(of: shelf.open) { _, i in
                    withAnimation(reduceMotion ? nil : Motion.glide) { proxy.scrollTo(i, anchor: .center) }
                }
            }
            .padding(.horizontal, -28)                              // the shelf runs from edge to edge, past the page's margins
            .layoutProbe("shelf")
            if query.sort == .title || query.sort == .artist { letters }
        }
        .overlay { if pager.total == 0 && pager.revision > 0 { Text("No albums").foregroundStyle(Brand.inkSecondary) } }
        .onAppear { shelf.reset(for: query); pager.configure(query); shelf.refresh(from: pager); loadRecord() }
        .onChangeCompat(of: query) { _, q in shelf.reset(for: q); pager.configure(q) }
        .onChangeCompat(of: pager.revision) { shelf.refresh(from: pager) }
        .onChangeCompat(of: shelf.album) { loadRecord() }
        .onChangeCompat(of: openHasCover) { loadRecord() }          // the large picture is in the cache once the small one has arrived
    }

    private var openHasCover: Bool { shelf.album.map { art.info[$0.id]?.image != nil } ?? false }
    private func loadRecord() { shelf.loadRecord(store: m.library.store, cache: art.cache) }

    @ViewBuilder private func place(_ i: Int) -> some View {
        if i == shelf.open {
            if let a = shelf.album ?? pager.peek(i) {
                ShelfRecord(album: a, shelf: shelf, side: side) { openPage(a) }
            } else { Brand.ink.opacity(0.06).frame(width: side + ShelfMath.card, height: side) }
        } else if let a = pager.peek(i) {
            ShelfSpine(album: a, shelf: shelf, height: side) { withAnimation(reduceMotion ? nil : Motion.glide) { shelf.pull(i, a) } }
        } else { Brand.ink.opacity(0.06).frame(width: ShelfMath.spine, height: side) }
    }

    private var letters: some View {
        let here = shelf.album.map { ShelfMath.letter(query.sort == .artist ? $0.artistNames.first ?? "" : $0.title) }
        return HStack(spacing: 0) {
            ForEach(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ"), id: \.self) { c in
                Button { jump(to: c) } label: {
                    Text(String(c)).font(Typo.sans(c == here ? 18 : 13, .medium)).foregroundStyle(c == here ? Brand.ink : Brand.inkSecondary)
                        .frame(maxWidth: .infinity).frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Go to \(String(c))")
            }
        }
    }

    private func jump(to letter: Character) {
        guard let store = m.library.store else { return }
        let q = query
        Task.detached(priority: .userInitiated) {
            let i = store.releaseOffset(q, letter: letter)
            await MainActor.run {
                guard q == pager.query, pager.total > 0 else { return }
                let at = min(i, pager.total - 1)
                shelf.pull(at, pager.peek(at))
                pager.ensure(at)
            }
        }
    }
}

/// The condensed face of the spines and the big title. It comes with macOS.
private func shelfFace(_ size: CGFloat, bold: Bool = false) -> Font { .custom(bold ? "AvenirNextCondensed-Bold" : "AvenirNextCondensed-DemiBold", fixedSize: size) }

private struct ShelfSpine: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var art: AlbumArt
    let album: ReleaseDTO
    @ObservedObject var shelf: ShelfModel
    let height: CGFloat
    let pull: () -> Void
    @StateObject private var hover = Box(false)

    var body: some View {
        let t = shelf.tint(album), artist = album.artistNames.first ?? ""
        let image = art.info[album.id]?.image
        Button(action: pull) {
            HStack(spacing: 12) {
                Text(album.title).font(shelfFace(21)).frame(maxWidth: .infinity, alignment: .leading)
                Text(artist).font(shelfFace(16)).frame(maxWidth: height * 0.36, alignment: .trailing)
            }
            .lineLimit(1).foregroundStyle(t.spineInk.color).padding(.horizontal, 22)
            .frame(width: height, height: ShelfMath.spine)
            .background(t.spine.color)
            .overlay(alignment: .top) { Color.black.opacity(0.28).frame(height: 2) }           // the right edge once turned
            .overlay(alignment: .bottom) { Color.white.opacity(0.14).frame(height: 1) }
            .brightness(hover.v ? 0.06 : 0)
            .rotationEffect(.degrees(90))
            .frame(width: ShelfMath.spine, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover.v = $0 }.animation(Motion.touch, value: hover.v)
        .help("\(album.title), \(artist)").accessibilityLabel("\(album.title), \(artist)")
        .onAppear { art.load(album); shelf.colour(album, from: image) }
        .onChangeCompat(of: image != nil) { shelf.colour(album, from: art.info[album.id]?.image) }
        .contextMenu { ShelfMenu(album: album) }
    }
}

private struct ShelfMenu: View {
    @EnvironmentObject var m: PlayerModel
    let album: ReleaseDTO
    var body: some View {
        Button("Play") { if let s = m.library.store { m.library.onReplace?(s.tracks(releaseID: album.id)) } }
        Button("Add to Queue") { if let s = m.library.store { m.library.onAdd?(s.tracks(releaseID: album.id), false) } }
        RailPinButton(entry: .album(id: album.id, name: album.title))
    }
}

/// The record that is pulled out: its cover, and a card in the cover's colour with the songs.
private struct ShelfRecord: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var art: AlbumArt
    let album: ReleaseDTO
    @ObservedObject var shelf: ShelfModel
    let side: CGFloat
    let openPage: () -> Void

    private var tracks: [TrackDTO] { shelf.record?.id == album.id ? shelf.record?.tracks ?? [] : [] }

    var body: some View {
        let small = art.info[album.id]?.image
        let t = shelf.tint(album)
        HStack(spacing: 0) {
            Button(action: openPage) {
                CoverView(image: (shelf.record?.id == album.id ? shelf.record?.cover : nil) ?? small, palette: ArtPalette.fallback(seed: album.title), corner: 0)
                    .frame(width: side, height: side).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Open the album page").accessibilityLabel("Open the page of \(album.title)")
            card(t)
        }
        .frame(height: side)
        .onAppear { art.load(album); shelf.colour(album, from: small) }
        .onChangeCompat(of: album) { _, a in art.load(a); shelf.colour(a, from: art.info[a.id]?.image) }
        .onChangeCompat(of: small != nil) { shelf.colour(album, from: art.info[album.id]?.image) }
        .contextMenu { ShelfMenu(album: album) }
        .layoutProbe("shelf.record")
    }

    private func card(_ t: ShelfTint) -> some View {
        let playing = m.isActive ? m.current?.path : nil
        return VStack(alignment: .leading, spacing: 0) {
            Text(album.title).font(shelfFace(56, bold: true)).lineLimit(2).minimumScaleFactor(0.45).layoutPriority(1)
            Text(album.artistNames.prefix(2).joined(separator: ", ")).font(Typo.sans(16, .medium)).lineLimit(1).padding(.top, 8)
            Text(meta).font(Typo.sans(13)).foregroundStyle(t.quiet.color).lineLimit(1).padding(.top, 3)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { i, song in
                        Button { m.play(tracks: tracks, at: i) } label: {
                            HStack(spacing: 10) {
                                Text(song.title).font(Typo.sans(14.5, .medium)).lineLimit(1)
                                Spacer(minLength: 0)
                                Text(fmtDuration(song.duration)).font(Typo.sans(13)).monospacedDigit().foregroundStyle(song.path == playing ? t.accent.color : t.quiet.color)
                            }
                            .foregroundStyle(song.path == playing ? t.accent.color : Color.white)
                            .frame(height: 42).contentShape(Rectangle())
                            .overlay(alignment: .top) { Color.white.opacity(0.16).frame(height: 1) }
                        }
                        .buttonStyle(.plain)
                        .contextMenu { TrackMenu(tracks: [song]) }
                    }
                }
            }
            .padding(.top, 18)
            HStack(spacing: 6) {
                Button { m.library.onReplace?(tracks) } label: {
                    Text("Play").font(Typo.sans(14.5, .medium)).foregroundStyle(t.onAccent.color).padding(.horizontal, 24).frame(height: 42).background(Capsule().fill(t.accent.color)).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                icon("shuffle", "Shuffle") { m.library.onReplace?(tracks.shuffled()) }
                icon("text.badge.plus", "Add to queue") { m.library.onAdd?(tracks, false) }
            }
            .disabled(tracks.isEmpty).padding(.top, 14)
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, 24).padding(.vertical, 22)
        .frame(width: ShelfMath.card, height: side, alignment: .topLeading)
        .background(t.ground.color)
    }

    private func icon(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(Typo.sans(16)).frame(width: 42, height: 42).contentShape(Circle()) }
            .buttonStyle(.plain).help(name).accessibilityLabel(name)
    }

    /// "1958 · 42 min · 24-bit, 192 kHz"
    private var meta: String {
        var parts = [album.year.map(String.init)].compactMap { $0 }
        let minutes = Int((tracks.reduce(0) { $0 + $1.duration } / 60).rounded())
        if minutes > 0 { parts.append("\(minutes) min") }
        if album.isDSD { parts.append("DSD") }
        else if let bits = album.maxBitDepth, let rate = album.maxSampleRate, bits > 0, rate > 0 { parts.append("\(bits)-bit, \(formatRate(rate))") }
        return parts.joined(separator: " · ")
    }
}
