import SwiftUI

// City: a skyline over water, its windows lit by the bands of the music. The town is worked out once per width and drawn once; only what
// the music or the water moves is redrawn.

private func rnd(_ i: Int, _ s: Int) -> Double {
    let x = sin(Double(i) * 127.1 + Double(s) * 311.7) * 43758.5453
    return x - floor(x)
}

/// The town in design units: 900 high, as wide as the screen's shape asks.
struct CityTown {
    static let shore = 690.0, height = 900.0

    struct Window { var rect: CGRect; var from, jitter: Double; var home: Bool; var row, lamp, band: Int }
    struct Row { var bodies: [CGRect] = []; var windows: [CGRect] = [] }

    let width: Double
    var rows = [Row(), Row(), Row()]
    var windows: [Window] = []

    init(width W: Double) {
        width = W
        let specs: [(seed: Int, minW: Double, maxW: Double, minH: Double, maxH: Double, dx: Double, dy: Double, ww: Double, wh: Double)] = [
            (21, 46, 96, 240, 500, 13, 16, 5, 7), (31, 60, 124, 150, 440, 16, 20, 7, 10), (41, 90, 170, 50, 170, 22, 26, 10, 13)
        ]
        for (n, p) in specs.enumerated() {
            var x = -20.0, i = 0
            while x < W + 20 {
                let w = (p.minW + (p.maxW - p.minW) * rnd(i, p.seed)).rounded()
                let centre = 1 - abs((x + w / 2) / W - 0.56) * 1.3
                let h = (p.minH + (p.maxH - p.minH) * (rnd(i, p.seed + 1) * 0.6 + min(1, max(0, centre)) * 0.4)).rounded()
                let top = rnd(i, p.seed + 3), band = Int(rnd(i, p.seed + 2) * 40), y = Self.shore - h
                rows[n].bodies.append(CGRect(x: x, y: y, width: w, height: h))
                if top > 0.72 { rows[n].bodies.append(CGRect(x: x + w * 0.2, y: y - 22, width: w * 0.6, height: 22)) }
                if top > 0.9 { rows[n].bodies.append(CGRect(x: x + w / 2 - 2, y: y - 74, width: 4, height: 54)) }
                let cols = max(0, Int((w - 12) / p.dx)), floors = max(0, Int((h - 16) / p.dy))
                let left = x + (w - Double(cols) * p.dx + p.dx - p.ww) / 2
                for r in 0..<floors {
                    let up = Double(r) / Double(max(1, floors - 1))
                    for c in 0..<cols {
                        let seed = (i + p.seed * 100) * 997 + r * 31 + c
                        let rect = CGRect(x: left + Double(c) * p.dx, y: y + 12 + Double(r) * p.dy, width: p.ww, height: p.wh)
                        windows.append(Window(rect: rect, from: 1 - up, jitter: rnd(seed, 2) * 0.35, home: rnd(seed, 1) < 0.09, row: n, lamp: rnd(seed, 3) < 0.22 ? 1 : 0, band: band))
                    }
                }
                x += w + (2 + 10 * rnd(i, p.seed + 4)).rounded()
                i += 1
            }
        }
        // the layers are drawn apart, so a window behind a nearer building is left out here
        windows = windows.filter { w in
            let mid = CGPoint(x: w.rect.midX, y: w.rect.midY)
            return !rows.dropFirst(w.row + 1).contains { $0.bodies.contains { $0.contains(mid) } }
        }
        for w in windows { rows[w.row].windows.append(w.rect) }
    }
}

final class CityMemo {
    private var town: CityTown?
    func town(width: Double) -> CityTown {
        if let town, abs(town.width - width) < 1 { return town }
        let made = CityTown(width: width)
        town = made
        return made
    }
}

private func warm(_ k: FullScreenColors) -> RGB { k.c.mixed(with: RGB(1, 0.89, 0.68), 0.65) }
private let black = RGB(0, 0, 0)

/// Sky, buildings and dark water: drawn again only when the size or the cover changes.
private struct CityScene: View, Equatable {
    let width: Double
    let colors: FullScreenColors
    let town: CityTown

    static func == (a: CityScene, b: CityScene) -> Bool { a.width == b.width && a.colors == b.colors }

    var body: some View {
        Canvas { ctx, size in
            var g = ctx
            let k = size.height / CityTown.height, W = town.width, shore = CityTown.shore
            g.scaleBy(x: k, y: k)
            let horizon = colors.b.mixed(with: colors.c, 0.3), middle = colors.deep.mixed(with: colors.a, 0.7)
            g.fill(Path(CGRect(x: 0, y: 0, width: W, height: shore)),
                   with: .linearGradient(Gradient(stops: [.init(color: colors.night.color, location: 0), .init(color: colors.deep.color, location: 0.42), .init(color: middle.color, location: 0.7), .init(color: horizon.color, location: 1)]),
                                         startPoint: .zero, endPoint: CGPoint(x: 0, y: shore)))
            var sky = g
            sky.clip(to: Path(CGRect(x: 0, y: 0, width: W, height: shore)))
            sky.glow(W * 0.3, shore - 120, 780, 420, colors.b, 0.55)
            for i in 0..<90 {
                g.fill(Path(CGRect(x: rnd(i, 15) * W, y: rnd(i, 16) * 260, width: 1.8, height: 1.8)), with: .color(.white.opacity(0.12 + 0.4 * rnd(i, 17))))
            }
            let water = colors.night.mixed(with: black, 0.2)
            g.fill(Path(CGRect(x: 0, y: shore, width: W, height: CityTown.height - shore)), with: .color(water.color))
            g.fill(Path(CGRect(x: 0, y: shore, width: W, height: 130)),
                   with: .linearGradient(Gradient(colors: [horizon.color.opacity(0.4), middle.color.opacity(0)]), startPoint: CGPoint(x: 0, y: shore), endPoint: CGPoint(x: 0, y: shore + 130)))
            let bodies = [colors.deep.mixed(with: colors.a, 0.38), colors.night.mixed(with: colors.deep, 0.65), colors.night.mixed(with: black, 0.3)]
            for (n, row) in town.rows.enumerated() {
                var solid = Path(), mirrored = Path(), dark = Path()
                for r in row.bodies {
                    solid.addRect(r)
                    mirrored.addRect(CGRect(x: r.minX, y: shore + (shore - r.maxY) / 1.7, width: r.width, height: r.height / 1.7))
                }
                for r in row.windows { dark.addRect(r) }
                g.fill(solid, with: .color(bodies[n].color))
                g.fill(mirrored, with: .color(bodies[n].color.opacity(0.4)))
                g.fill(dark, with: .color(.white.opacity(0.035)))
            }
            g.fill(Path(CGRect(x: 0, y: shore - 14, width: W, height: 20)), with: .color(colors.night.mixed(with: black, 0.5).color))
        }
    }
}

struct LookCity: View {
    let s: FullScreenSample
    let colors: FullScreenColors
    @StateObject private var memo = Box(CityMemo())

    var body: some View {
        GeometryReader { g in
            let width = Double(g.size.width / max(1, g.size.height)) * CityTown.height
            let town = memo.v.town(width: width)
            ZStack {
                CityScene(width: width, colors: colors, town: town).equatable()
                moving(town)
            }
        }
    }

    private func moving(_ town: CityTown) -> some View {
        Canvas { ctx, size in
            var g = ctx
            let k = size.height / CityTown.height, W = town.width, shore = CityTown.shore, m = s.time
            g.scaleBy(x: k, y: k)
            let w = warm(colors)
            let lamps: [[RGB]] = [[w.mixed(with: colors.a, 0.25), colors.c], [w, colors.c.mixed(with: RGB(1, 1, 1), 0.25)], [w, colors.b.mixed(with: RGB(1, 0.89, 0.68), 0.4)]]
            let strength = [0.5, 0.9, 1.0]
            // one path per row, lamp colour and brightness step, for the windows and again for their reflection
            var lit = [Path](repeating: Path(), count: 48), mirror = lit
            for win in town.windows {
                let on = min(1, max(0, (s.bands[win.band] * 1.55 - win.from * 0.75 - win.jitter) * 5))
                let a = max(win.home ? 0.55 : 0, on) * strength[win.row]
                if a < 0.02 { continue }
                let i = (win.row * 2 + win.lamp) * 8 + min(7, Int(a * 8))
                lit[i].addRect(win.rect)
                let y = (shore - 6 - Double(win.rect.midY)) / 1.7
                if y >= 0 && y < CityTown.height - shore {
                    let shift = sin(y * 0.21 - m * 1.3) * (1 + y * 0.045) + sin(y * 0.073 + m * 0.8) * 2
                    mirror[i].addRect(CGRect(x: Double(win.rect.minX) + shift, y: shore + y, width: Double(win.rect.width), height: max(3, Double(win.rect.height) / 1.7)))
                }
            }
            for i in 0..<48 where !lit[i].isEmpty {
                let color = lamps[i / 16][(i / 8) % 2].color, a = Double(i % 8 + 1) / 8
                g.fill(lit[i], with: .color(color.opacity(a)))
                g.fill(mirror[i], with: .color(color.opacity(a * 0.45)))
            }
            var ripples = Path()
            let phase = (m * 6).truncatingRemainder(dividingBy: 8)
            for y in stride(from: shore + 8 + phase, to: CityTown.height, by: 8) { ripples.addRect(CGRect(x: 0, y: y, width: W, height: 2.5)) }
            g.fill(ripples, with: .color(colors.night.mixed(with: black, 0.2).color.opacity(0.6)))
            // the street along the water
            let street = colors.b.mixed(with: RGB(1, 0.71, 0.36), 0.5), power = 0.3 + 0.7 * s.calm
            var light = g
            light.blendMode = .plusLighter
            light.glow(W / 2, shore, W * 0.625, 46, street, 0.65 * power)
            for x in stride(from: 26.0, to: W, by: 74) {
                light.glow(x, shore - 10, 24, 24, street, 0.9 * power)
                light.glow(x, shore + 46, 6, 58, street, 0.5 * power)
            }
            for i in 0..<6 {
                let right = i % 2 == 1, span = W + 200
                let along = (Double(i) * 263 + m * (right ? 46 : -38)).truncatingRemainder(dividingBy: span)
                light.glow((along < 0 ? along + span : along) - 100, shore - (right ? 5 : 0), 34, 3.5, right ? RGB(1, 0.91, 0.76) : RGB(1, 0.35, 0.27), 0.9)
            }
        }
    }
}
