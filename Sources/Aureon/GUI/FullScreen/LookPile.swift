import SwiftUI
import QuartzCore

// Cover pile: a cover drops onto the table with the beat. What has landed is kept in one picture; only the falling ones are drawn live.

private struct PilePrint {
    var k: Int
    var level: Double
    var picture: WallPicture
    var at = 0.0
}

private let pileGround = CGColor(red: 0.039, green: 0.035, blue: 0.051, alpha: 1)

private final class PileState {
    let sound = FullScreenSound()
    let front = WallFront()
    private(set) var falling: [PilePrint] = []
    private(set) var settled: CGImage?
    private var landed: [PilePrint] = []
    private var canvas: CGContext?
    private var shape = (width: 0.0, scale: 0.0)
    private var next = 0
    private var lastDrop = 0.0, lastBeat = 0.0
    private var playing = ""

    private func deal(from covers: [WallPicture], wall: [Int], level: Double) -> PilePrint {
        next += 1
        return PilePrint(k: next, level: level, picture: covers[wall[next % wall.count]])
    }

    /// `width` is in design units and `scale` the bitmap's pixels for each.
    func step(covers: [WallPicture], wall: [Int], playing now: String, width: Double, scale: Double, time: Double) {
        guard !wall.isEmpty else { return }
        var redraw = false
        if abs(shape.width - width) > 1 || abs(shape.scale - scale) > 0.01 {
            shape = (width, scale)
            canvas = CGContext(data: nil, width: max(1, Int(width * scale)), height: max(1, Int(900 * scale)), bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            canvas?.scaleBy(x: scale, y: scale)
            redraw = true
        }
        // the table starts laid, and the playing album is taken off it at a change of song
        if landed.isEmpty {
            for _ in 0..<FullScreenPile.kept { landed.append(deal(from: covers, wall: wall, level: 0.4)) }
            lastDrop = time
            redraw = true
        }
        if playing != now {
            playing = now
            for i in landed.indices where landed[i].picture.album == now {
                landed[i].picture = covers[wall[i % wall.count]]
                redraw = true
            }
            falling.removeAll { $0.picture.album == now }
        }
        let beat: Double = sound.beats.last?.at ?? 0
        let fresh = beat > lastBeat
        lastBeat = beat
        let force: Double = FullScreenWall.force(sound.level)
        if sound.level > 0.03 && FullScreenPile.due(since: time - lastDrop, beat: fresh, force: force) {
            lastDrop = time
            var drop = deal(from: covers, wall: wall, level: fresh ? force : 0)
            drop.at = time
            falling.append(drop)
        }
        var changed = false
        while let first = falling.first, time - first.at > FullScreenPile.settle {
            falling.removeFirst()
            landed.append(first)
            if landed.count > FullScreenPile.kept { landed.removeFirst() }
            if !redraw { bake(first, age: true) }
            changed = true
        }
        if redraw {
            canvas?.clear(CGRect(x: 0, y: 0, width: width, height: 900))
            for card in landed { bake(card, age: true) }
        }
        if redraw || changed { settled = canvas?.makeImage() }
    }

    /// Lays a print on the picture of the table. Each new one dims what is under it, so the old ones sink away.
    private func bake(_ card: PilePrint, age: Bool) {
        guard let c = canvas else { return }
        if age {
            c.saveGState()
            c.setBlendMode(.sourceAtop)
            c.setFillColor(pileGround.copy(alpha: 0.05) ?? pileGround)
            c.fill(CGRect(x: 0, y: 0, width: shape.width, height: 900))
            c.restoreGState()
        }
        let p = FullScreenPile.place(card.k, level: card.level)
        let side: Double = p.size
        c.saveGState()
        c.translateBy(x: shape.width / 2 + p.x * shape.width, y: 900 - p.y)
        c.rotate(by: -p.tilt)
        if let shade = wallShade {
            let spread: Double = side * 256 / 176
            c.draw(shade, in: CGRect(x: -spread / 2, y: -spread / 2 - 10, width: spread, height: spread))
        }
        let rect = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
        c.draw(card.picture.image, in: rect)
        c.setFillColor(pileGround.copy(alpha: 0.24) ?? pileGround)
        c.fill(rect)
        c.restoreGState()
    }
}

struct LookPile: View {
    let s: FullScreenSample
    let colors: FullScreenColors
    @EnvironmentObject var m: PlayerModel
    @Environment(\.displayScale) private var displayScale
    @ObservedObject private var store = WallCovers.shared
    @StateObject private var state = Box(PileState())

    var body: some View {
        GeometryReader { g in table(g.size) }
            .onAppear { store.load(m) }
            .onChangeCompat(of: store.covers.isEmpty) { _, empty in if empty { store.load(m) } }
    }

    private func table(_ size: CGSize) -> some View {
        let now: Double = CACurrentMediaTime()
        let st = state.v
        st.sound.step(s.bands, now: now)
        st.front.show(m.hero.image, token: m.hero.token, now: now)
        let covers = store.covers
        let playing: String = (m.focusItem?.album ?? "").lowercased()
        let wall: [Int] = FullScreenWall.tiles(covers.map(\.album), playing: playing)
        let scale: CGFloat = max(0.001, size.height / 900)
        let width = Double(size.width / scale)
        // the settled picture is never larger than it needs to be
        let pixels: Double = min(1.4, Double(scale * displayScale))
        st.step(covers: covers, wall: wall, playing: playing, width: width, scale: pixels, time: now)
        let title: String = m.focusDisplay?.title ?? ""
        let isPlaying = m.status.state == .playing
        return Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.039, green: 0.035, blue: 0.051)))
            var g = ctx
            g.scaleBy(x: scale, y: scale)
            if wall.isEmpty {
                if st.front.cover != nil { drawWallAlone(g, colors: colors, width: width, centreY: 450) }
            } else {
                g.glow(width / 2, 450, 900, 620, colors.deep, 0.9)
                if let settled = st.settled { g.draw(Image(decorative: settled, scale: 1), in: CGRect(x: 0, y: 0, width: width, height: 900)) }
                for card in st.falling { fall(g, card, age: now - card.at, width: width) }
            }
            st.front.draw(g, s: s, colors: colors, sound: st.sound, now: now, centre: CGPoint(x: width / 2, y: 450), base: 420,
                          title: title, alone: wall.isEmpty, playing: isPlaying)
        }
    }

    private func fall(_ ctx: GraphicsContext, _ card: PilePrint, age: Double, width: Double) {
        let p = FullScreenPile.place(card.k, level: card.level)
        let t: Double = min(1, max(0, age / (0.34 - 0.16 * card.level)))
        let down: Double = s.still ? 1 : t * t * (3 - 2 * t)
        let side: Double = p.size * (1.55 - 0.55 * down)
        let flash: Double = s.still ? 0 : card.level * exp(-age * 4)
        var g = ctx
        g.translateBy(x: width / 2 + p.x * width, y: p.y)
        if flash > 0.02 {
            let tints = [colors.a, colors.b, colors.c]
            g.glow(0, 0, side * 1.1, side * 1.1, tints[card.k % 3], 0.9 * flash)
        }
        g.rotate(by: .radians(p.tilt))
        g.opacity = s.still ? min(1, age / 0.6) : min(1, age * 12 + 0.1)
        if let shade = wallShade {
            let spread: Double = side * 256 / 176
            g.draw(Image(decorative: shade, scale: 1), in: CGRect(x: -spread / 2, y: -spread / 2 + 60 - 50 * down, width: spread, height: spread))
        }
        let rect = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
        g.draw(Image(decorative: card.picture.image, scale: 1), in: rect)
        let dim: Double = max(0, 0.24 - 0.5 * flash)
        g.fill(Path(rect), with: .color(Color(red: 0.039, green: 0.035, blue: 0.051).opacity(dim)))
    }
}
