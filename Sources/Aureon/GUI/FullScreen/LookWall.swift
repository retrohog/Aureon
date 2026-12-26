import SwiftUI
import AppKit
import Combine
import QuartzCore

// Cover wall: the library's covers drifting past, each lit by its own part of the music, with the playing cover in front.

private struct WallPicture: @unchecked Sendable {
    var album: String
    var image: CGImage
}

/// Covers of up to forty albums, read a few at a time and kept for ten minutes after the full screen closes.
@MainActor
private final class WallCovers: ObservableObject {
    static let shared = WallCovers()

    @Published private(set) var covers: [WallPicture] = []
    private var task: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var watching: AnyCancellable?

    private init() {
        // the controller announces a change before making it, so it is read on the next turn of the main queue
        watching = FullScreenController.shared.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { if !FullScreenController.shared.isOpen { self?.expire() } }
        }
    }

    private func expire() {
        guard expiry == nil, task != nil else { return }
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000_000)
            if !Task.isCancelled { self?.clear() }
        }
    }

    private func clear() {
        task?.cancel()
        task = nil
        expiry = nil
        covers = []
    }

    func load(_ m: PlayerModel) {
        expiry?.cancel()
        expiry = nil
        guard task == nil, let store = m.library.store else { return }
        let fetcher = m.artFetcher, cache = m.albumArt.cache
        task = Task.detached(priority: .utility) {
            await WallCovers.read(store: store, fetcher: fetcher, cache: cache) { found in await WallCovers.shared.show(found) }
        }
    }

    private func show(_ found: [WallPicture]) {
        if Task.isCancelled { return }
        covers = found
        // too few for a wall: read again next time, the library may have grown
        if found.count <= FullScreenWall.fewest { task = nil }
    }

    /// From the cover cache or the files, four at a time; nothing is fetched online. Covers are only ever added to the end.
    private nonisolated static func read(store: LibraryStore, fetcher: ArtworkFetcher, cache: ArtCache, publish: @Sendable ([WallPicture]) async -> Void) async {
        var found: [WallPicture] = []
        var seen = Set<String>()
        var rest = store.releases(limit: 500).shuffled().prefix(200).makeIterator()
        await withTaskGroup(of: (String, WallPicture)?.self) { group in
            for _ in 0..<4 {
                if let next = rest.next() { group.addTask { await WallCovers.picture(next, store: store, fetcher: fetcher, cache: cache) } }
            }
            while let done = await group.next() {
                if Task.isCancelled { break }
                // two releases with one picture count once
                if let one = done, seen.insert(one.0).inserted {
                    found.append(one.1)
                    if found.count == FullScreenWall.early { await publish(found) }
                    if found.count >= FullScreenWall.most { break }
                }
                if let next = rest.next() { group.addTask { await WallCovers.picture(next, store: store, fetcher: fetcher, cache: cache) } }
            }
            group.cancelAll()
        }
        await publish(found)
    }

    private nonisolated static func picture(_ release: ReleaseDTO, store: LibraryStore, fetcher: ArtworkFetcher, cache: ArtCache) async -> (String, WallPicture)? {
        let info = await AlbumArt.cover(for: release, store: store, fetcher: fetcher, online: false, cache: cache)
        guard let full = info.image?.cgImage(forProposedRect: nil, context: nil, hints: nil), let image = square(full), let bytes = image.dataProvider?.data else { return nil }
        return (ArtCache.sha(bytes as Data), WallPicture(album: release.title.lowercased(), image: image))
    }
}

private func square(_ full: CGImage) -> CGImage? {
    let side = min(full.width, full.height)
    return full.cropping(to: CGRect(x: (full.width - side) / 2, y: (full.height - side) / 2, width: side, height: side))
}

/// The cover's edge light as one small picture; the compositor's scaling keeps it soft.
private func haloPicture(_ image: NSImage) -> CGImage? {
    guard let full = image.cgImage(forProposedRect: nil, context: nil, hints: nil), let cut = square(full) else { return nil }
    let n = FullScreenHalo.side, whole = FullScreenHalo.whole
    let info = CGImageAlphaInfo.premultipliedLast.rawValue, space = CGColorSpaceCreateDeviceRGB()
    guard let small = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space, bitmapInfo: info) else { return nil }
    small.interpolationQuality = .medium
    small.draw(cut, in: CGRect(x: 0, y: 0, width: n, height: n))
    guard let data = small.data else { return nil }
    let light = FullScreenHalo.pixels(Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: n * n * 4)))
    guard let big = CGContext(data: nil, width: whole, height: whole, bitsPerComponent: 8, bytesPerRow: whole * 4, space: space, bitmapInfo: info),
          let into = big.data, light.count == whole * whole * 4 else { return nil }
    light.withUnsafeBytes { into.copyMemory(from: $0.baseAddress!, byteCount: light.count) }
    return big.makeImage()
}

/// What is heard, the playing cover that is arriving, and the wall as it was before more covers came.
private final class WallState {
    let sound = FullScreenSound()
    var token = ""
    var cover: NSImage?, before: NSImage?
    var halo: CGImage?, haloBefore: CGImage?
    var changed = 0.0
    var appeared: Double?
    var covers: [WallPicture] = [], old: [WallPicture] = []
    var swapped = 0.0

    func show(_ image: NSImage?, token new: String, now: Double) {
        guard new != token else { return }
        before = cover
        haloBefore = halo
        cover = image
        halo = image.flatMap(haloPicture)
        token = new
        changed = now
    }

    func take(_ found: [WallPicture], now: Double) {
        guard found.count != covers.count else { return }
        old = found.isEmpty ? [] : covers
        covers = found
        swapped = now
    }
}

/// A soft square shadow, drawn once.
private let wallShade: CGImage? = {
    guard let c = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    c.setShadow(offset: CGSize(width: 512, height: 0), blur: 26, color: CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    c.addPath(CGPath(roundedRect: CGRect(x: 40 - 512, y: 40, width: 176, height: 176), cornerWidth: 10, cornerHeight: 10, transform: nil))
    c.fillPath()
    return c.makeImage()
}()

private let wallGround = Color(red: 0.043, green: 0.039, blue: 0.055)
/// The rows end here; below it is left for the song's name.
private let wallHigh = 760.0

private struct WallSquare {
    var image: CGImage
    var x, y, v, ring: Double
}

private struct WallRing {
    var radius, power: Double
}

private func smooth(_ x: Double) -> Double {
    let v: Double = min(1, max(0, x))
    return v * v * (3 - 2 * v)
}

struct LookWall: View {
    let s: FullScreenSample
    let colors: FullScreenColors
    @EnvironmentObject var m: PlayerModel
    @ObservedObject private var store = WallCovers.shared
    @StateObject private var state = Box(WallState())

    var body: some View {
        let now: Double = CACurrentMediaTime()
        let st = state.v
        st.sound.step(s.bands, now: now)
        st.show(m.hero.image, token: m.hero.token, now: now)
        st.take(store.covers, now: now)
        if st.appeared == nil && !store.covers.isEmpty { st.appeared = now }
        if store.covers.isEmpty { st.appeared = nil }
        let covers = st.covers, old = st.old
        let playing: String = (m.focusItem?.album ?? "").lowercased()
        let wall: [Int] = FullScreenWall.tiles(covers.map(\.album), playing: playing)
        let oldWall: [Int] = FullScreenWall.tiles(old.map(\.album), playing: playing)
        let title: String = m.focusDisplay?.title ?? ""
        return Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(wallGround))
            var g = ctx
            let scale: CGFloat = size.height / 900
            let width: Double = Double(size.width / max(0.001, scale))
            g.scaleBy(x: scale, y: scale)
            let rings = self.rings(now)
            if !wall.isEmpty {
                var w = g
                // the wall comes in gently once its covers are read
                w.opacity = smooth((now - (st.appeared ?? now)) / 1.0)
                if s.still || m.status.state != .playing { w.opacity = 1 }
                ripples(w, rings: rings, width: width)
                // the fuller wall fades in over the first one
                let fuller: Double = s.still ? 1 : smooth((now - st.swapped) / 1.2)
                if fuller < 1 && !oldWall.isEmpty { tiles(w, rings: rings, wall: oldWall, covers: old, width: width) }
                if !oldWall.isEmpty { w.opacity *= fuller }
                tiles(w, rings: rings, wall: wall, covers: covers, width: width)
            } else if st.cover != nil {
                // no wall: the cover's colours fill the screen
                let centre = CGPoint(x: width / 2, y: wallHigh / 2)
                let stops: [Gradient.Stop] = [.init(color: colors.a.mixed(with: colors.night, 0.45).color, location: 0), .init(color: colors.deep.color, location: 0.5),
                                              .init(color: colors.night.color, location: 1)]
                g.fill(Path(CGRect(x: 0, y: 0, width: width, height: 900)), with: .radialGradient(Gradient(stops: stops), center: centre, startRadius: 0, endRadius: max(700, width * 0.62)))
            }
            front(g, st: st, now: now, width: width, title: title, alone: wall.isEmpty)
        }
        .onAppear { store.load(m) }
        .onChangeCompat(of: store.covers.isEmpty) { _, empty in if empty { store.load(m) } }
    }

    private func rings(_ now: Double) -> [WallRing] {
        if s.still { return [] }
        return state.v.sound.beats.map { beat -> WallRing in
            let age: Double = now - beat.at
            let power: Double = beat.power * min(1, age * 12) * max(0, 1 - age / 1.15)
            return WallRing(radius: 150 + age * 760, power: power)
        }
    }

    private func ripples(_ g: GraphicsContext, rings: [WallRing], width: Double) {
        let light: RGB = colors.b.mixed(with: RGB(1, 1, 1), 0.3)
        let centre = CGPoint(x: width / 2, y: wallHigh / 2)
        for ring in rings where ring.power > 0 {
            let stops: [Gradient.Stop] = [.init(color: colors.b.color.opacity(0), location: 0), .init(color: light.color.opacity(0.55 * ring.power), location: 0.5),
                                          .init(color: colors.b.color.opacity(0), location: 1)]
            g.fill(Path(CGRect(x: 0, y: 0, width: width, height: wallHigh)),
                   with: .radialGradient(Gradient(stops: stops), center: centre, startRadius: max(0, ring.radius - 120), endRadius: ring.radius + 120))
        }
    }

    private func tiles(_ g: GraphicsContext, rings: [WallRing], wall: [Int], covers: [WallPicture], width: Double) {
        let sound = state.v.sound
        let rows = FullScreenWall.rows(wall.count)
        let step: Double = wallHigh / Double(rows)
        let tile: Double = step * 176 / 190
        let swell: Double = s.still ? 1 : 1 + 0.03 * sound.swell
        let cx: Double = width / 2, cy: Double = wallHigh / 2
        let top: Double = cy - Double(rows) * step / 2
        let offset: Double = s.time * 7
        let first = Int(floor(-offset / step)) - Int(width / step / 2) - 1
        let last = first + Int(ceil(width / step)) * 2 + 3
        var list: [WallSquare] = []
        for row in 0..<rows {
            for col in first...last {
                let rowY: Double = top + Double(row) * step + step / 2
                let flatX: Double = Double(col) * step + offset + step / 2
                let x: Double = cx + (flatX - cx) * swell
                if x < -step || x > width + step { continue }
                let y: Double = cy + (rowY - cy) * swell
                let which = FullScreenWall.cover(col: col, row: row, count: wall.count)
                let v: Double
                if s.still {
                    v = min(1, max(0, (sound.level - 0.2) * 0.9))
                } else {
                    let band = (which * 7 % 16) * 3
                    let heard: Double = (sound.peaks[band] + sound.peaks[band + 1] + sound.peaks[band + 2]) / 3
                    v = min(1, max(0, (heard - 0.12) / 0.36))
                }
                let far: Double = hypot(x - cx, y - cy)
                var lift: Double = 0
                for ring in rings {
                    let d: Double = (far - ring.radius) / 110
                    lift = max(lift, ring.power * exp(-d * d))
                }
                list.append(WallSquare(image: covers[wall[which]].image, x: x, y: y, v: v, ring: lift))
            }
        }
        // loud ones stand over their neighbours
        list.sort { $0.v < $1.v }
        for t in list {
            let grown: Double = s.still ? 0.94 : 0.78 + 0.27 * t.v
            let side: Double = tile * swell * (grown + 0.05 * t.ring)
            let rect = CGRect(x: t.x - side / 2, y: t.y - side / 2, width: side, height: side)
            if let shade = wallShade {
                let spread: Double = side * 256 / 176
                var under = g
                under.opacity = g.opacity * min(1, t.v * 1.3)
                under.draw(Image(decorative: shade, scale: 1), in: CGRect(x: t.x - spread / 2, y: t.y - spread / 2 + 10 * t.v, width: spread, height: spread))
            }
            let shape = Path(roundedRect: rect, cornerRadius: 7)
            var clipped = g
            clipped.clip(to: shape)
            clipped.draw(Image(decorative: t.image, scale: 1), in: rect)
            let dark: Double = 0.76 * pow(1 - t.v, 1.5) * (1 - 0.75 * t.ring)
            g.fill(shape, with: .color(wallGround.opacity(dark)))
        }
    }

    /// The playing cover stands in front, in the light of its own edges.
    private func front(_ g: GraphicsContext, st: WallState, now: Double, width: Double, title: String, alone: Bool) {
        let cx: Double = width / 2, cy: Double = wallHigh / 2
        let sound = st.sound
        var beat: Double = 0
        if !s.still, let last = sound.beats.last { beat = max(0, 1 - (now - last.at) * 4) * last.power }
        let pulse: Double = s.still ? 0 : 56 * sound.swell + 8 * beat
        let side: Double = 372 + pulse
        guard st.cover != nil || st.before != nil else {
            // no picture for this song: its name on a calm ground
            if alone && !title.isEmpty {
                g.draw(Text(title).font(Typo.face(64, .heavy)).foregroundColor(colors.c.color), at: CGPoint(x: cx, y: cy))
            }
            return
        }
        let rect = CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)
        // a new song's cover fades in over the old one
        let arrived: Double = s.still ? 1 : smooth((now - st.changed) / 0.8)
        let spread: Double = side * Double(FullScreenHalo.whole) / Double(FullScreenHalo.side)
        let around = CGRect(x: cx - spread / 2, y: cy - spread / 2, width: spread, height: spread)
        let breath: Double = s.still ? 0.62 : 0.55 + 0.2 * min(1, sound.swell)
        var light = g
        if arrived < 1, let old = st.haloBefore {
            light.opacity = breath * (1 - arrived)
            light.draw(Image(decorative: old, scale: 1), in: around)
        }
        if let halo = st.halo {
            light.opacity = breath * arrived
            light.draw(Image(decorative: halo, scale: 1), in: around)
        }
        var picture = g
        picture.clip(to: Path(roundedRect: rect, cornerRadius: 8))
        if arrived < 1, let old = st.before { paint(picture, old, rect) }
        if let new = st.cover {
            var fresh = picture
            fresh.opacity = m.status.state == .playing ? arrived : 1
            paint(fresh, new, rect)
        }
    }

    /// Fills the square, cutting only what is outside it.
    private func paint(_ g: GraphicsContext, _ image: NSImage, _ rect: CGRect) {
        let w: CGFloat = max(1, image.size.width), h: CGFloat = max(1, image.size.height)
        let k: CGFloat = max(rect.width / w, rect.height / h)
        let fill = CGRect(x: rect.midX - w * k / 2, y: rect.midY - h * k / 2, width: w * k, height: h * k)
        g.draw(Image(nsImage: image), in: fill)
    }
}
