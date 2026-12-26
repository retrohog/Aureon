import SwiftUI
import QuartzCore

// Cover hall: two walls of covers drifting closer, running back to the playing cover. Each beat sends a light down the hall.

private struct HallTile: Identifiable {
    let id: Int
    var image: CGImage?
    var shape = ProjectionTransform()
    var light = 0.0
}

private final class HallState {
    let sound = FullScreenSound()
    let front = WallFront()
    /// What hangs in each place; a place keeps its cover while more are read.
    private var hung: [Int: WallPicture] = [:]

    func picture(_ place: Int, from covers: [WallPicture], wall: [Int], playing: String) -> CGImage? {
        if let kept = hung[place], kept.album != playing { return kept.image }
        let which: Int = ((place % wall.count) + wall.count) % wall.count
        let picture = covers[wall[which]]
        hung[place] = picture
        return picture.image
    }

    /// Forgets the places that have gone past.
    func forget(before place: Int) {
        if hung.count > 80 { hung = hung.filter { $0.key >= place } }
    }
}

/// The side of the flat cover that is then laid on a wall.
private let hallSide: CGFloat = 320

struct LookHall: View {
    let s: FullScreenSample
    let colors: FullScreenColors
    @EnvironmentObject var m: PlayerModel
    @ObservedObject private var store = WallCovers.shared
    @StateObject private var state = Box(HallState())

    var body: some View {
        GeometryReader { g in hall(g.size) }
            .background(Color(red: 0.031, green: 0.027, blue: 0.043))
            .onAppear { store.load(m) }
            .onChangeCompat(of: store.covers.isEmpty) { _, empty in if empty { store.load(m) } }
    }

    private func hall(_ size: CGSize) -> some View {
        let now: Double = CACurrentMediaTime()
        let st = state.v
        st.sound.step(s.bands, now: now)
        st.front.show(m.hero.image, token: m.hero.token, now: now)
        let covers = store.covers
        let playing: String = (m.focusItem?.album ?? "").lowercased()
        let wall: [Int] = FullScreenWall.tiles(covers.map(\.album), playing: playing)
        let beats: [(age: Double, power: Double)] = s.still ? [] : st.sound.beats.map { (age: now - $0.at, power: FullScreenWall.force($0.power)) }
        let tiles: [HallTile] = wall.isEmpty ? [] : hung(size, covers: covers, wall: wall, playing: playing, beats: beats)
        let title: String = m.focusDisplay?.title ?? ""
        let isPlaying = m.status.state == .playing
        let scale: CGFloat = max(0.001, size.height / 900)
        let width = Double(size.width / scale)
        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                var g = ctx
                g.scaleBy(x: scale, y: scale)
                if wall.isEmpty {
                    if st.front.cover != nil { drawWallAlone(g, colors: colors, width: width, centreY: 450) }
                } else {
                    g.glow(width / 2, 450, 520, 420, colors.a, 0.25 + 0.45 * s.calm)
                    lights(g, width: width, beats: beats)
                }
            }
            ForEach(tiles) { tile in
                if let image = tile.image {
                    Image(decorative: image, scale: 1).resizable().frame(width: hallSide, height: hallSide)
                        .projectionEffect(tile.shape).opacity(tile.light)
                }
            }
            Canvas { ctx, _ in
                var g = ctx
                g.scaleBy(x: scale, y: scale)
                st.front.draw(g, s: s, colors: colors, sound: st.sound, now: now, centre: CGPoint(x: width / 2, y: 450), base: 390,
                              title: title, alone: wall.isEmpty, playing: isPlaying)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    }

    /// The light running down the floor and the ceiling.
    private func lights(_ g: GraphicsContext, width: Double, beats: [(age: Double, power: Double)]) {
        let cx: Double = width / 2, half: Double = width / 2 + 40
        for beat in beats where beat.age < 2 && beat.power > 0 {
            let at: Double = 1 + beat.age * 2.3
            let near: Double = at - 0.16, far: Double = at + 0.16
            for side in [1.0, -1.0] {
                var band = Path()
                band.move(to: CGPoint(x: cx - half / near, y: 450 + side * 470 / near))
                band.addLine(to: CGPoint(x: cx + half / near, y: 450 + side * 470 / near))
                band.addLine(to: CGPoint(x: cx + half / far, y: 450 + side * 470 / far))
                band.addLine(to: CGPoint(x: cx - half / far, y: 450 + side * 470 / far))
                band.closeSubpath()
                let tint: RGB = side > 0 ? colors.b : colors.c
                g.fill(band, with: .color(tint.color.opacity(0.42 * beat.power / at)))
            }
        }
    }

    private func hung(_ size: CGSize, covers: [WallPicture], wall: [Int], playing: String, beats: [(age: Double, power: Double)]) -> [HallTile] {
        let st = state.v
        let move: Double = s.time * 0.09
        let first = Int(floor(move / FullScreenHall.step))
        let slide: Double = move - Double(first) * FullScreenHall.step
        let scale: Double = Double(size.height) / 900
        let cx: Double = Double(size.width) / 2, cy: Double = Double(size.height) / 2
        let force: Double = FullScreenWall.force(st.sound.level)
        st.forget(before: first * 4)
        var tiles: [HallTile] = []
        tiles.reserveCapacity(FullScreenHall.deep * 4)
        // the far ones first, so the near ones lie over them
        for i in stride(from: FullScreenHall.deep - 1, through: 0, by: -1) {
            let z: Double = 0.72 + Double(i) * FullScreenHall.step - slide
            let lit: Double = FullScreenHall.lit(z, beats: beats)
            let id = first + i
            for n in 0..<4 {
                let left = n < 2, row = n % 2
                let band: Int = (((id * 7 + row * 3 + (left ? 0 : 11)) % 46) + 46) % 46
                let heard: Double = s.still ? 0 : min(1, max(0, (s.bands[band] - 0.2) / 0.6)) * force
                let v: Double = min(1, max(0, 0.2 + 0.25 * s.calm + 0.9 * lit + 0.35 * heard))
                let out: Double = 0.13 * heard + 0.05 * lit
                let dark: Double = min(1, max(0, (1 - v) * 0.85 + (z - 1) * 0.09))
                let m = FullScreenHall.shape(z: z, left: left, row: row, half: (cx + 40 * scale) * (1 - out), unit: 450 * scale,
                                             cx: cx, cy: cy, side: Double(hallSide))
                var shape = ProjectionTransform()
                shape.m11 = CGFloat(m[0]); shape.m12 = CGFloat(m[1]); shape.m13 = CGFloat(m[2])
                shape.m21 = CGFloat(m[3]); shape.m22 = CGFloat(m[4]); shape.m23 = CGFloat(m[5])
                shape.m31 = CGFloat(m[6]); shape.m32 = CGFloat(m[7]); shape.m33 = CGFloat(m[8])
                // one that is about to pass the viewer goes out
                let near: Double = min(1, max(0, (z - 0.3) / 0.2))
                let image = st.picture(id * 4 + n, from: covers, wall: wall, playing: playing)
                tiles.append(HallTile(id: i * 4 + n, image: image, shape: shape, light: (1 - dark) * near))
            }
        }
        return tiles
    }
}
