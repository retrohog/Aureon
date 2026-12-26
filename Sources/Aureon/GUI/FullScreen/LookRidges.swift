import SwiftUI
import QuartzCore

// Ridges: land rolling towards the horizon. Each ridge keeps the sound it set out with; the front ones still follow it.

/// Stepped once for each sample, before anything is drawn.
private final class RidgeState {
    let sound = FullScreenSound()
    let land = FullScreenRidges()
}

private let horizon = 320.0
private let white = RGB(1, 1, 1), black = RGB(0, 0, 0)

private func smooth(_ x: Double) -> Double {
    let v: Double = min(1, max(0, x))
    return v * v * (3 - 2 * v)
}

struct LookRidges: View {
    let s: FullScreenSample
    let colors: FullScreenColors
    @StateObject private var state = Box(RidgeState())

    var body: some View {
        let now: Double = CACurrentMediaTime()
        let sound = state.v.sound, land = state.v.land
        sound.step(s.bands, now: now)
        land.step(sound, time: s.time, still: s.still)
        return Canvas { ctx, size in
            var g = ctx
            let scale: CGFloat = size.height / 900
            let width: Double = Double(size.width / max(0.001, scale))
            g.scaleBy(x: scale, y: scale)
            sky(g, width: width)
            hills(g, width: width, sound: sound, land: land, now: now)
        }
    }

    private var haze: RGB { colors.a.mixed(with: colors.c, 0.35) }

    private func sky(_ g: GraphicsContext, width: Double) {
        let top: RGB = colors.night.mixed(with: black, 0.35)
        let high: RGB = colors.deep.mixed(with: colors.a, 0.35)
        let low: RGB = haze.mixed(with: colors.b, 0.3)
        let stops: [Gradient.Stop] = [.init(color: top.color, location: 0), .init(color: colors.night.color, location: 0.2), .init(color: high.color, location: 0.33),
                                      .init(color: low.color, location: 0.42), .init(color: colors.night.color, location: 1)]
        g.fill(Path(CGRect(x: 0, y: 0, width: width, height: 900)), with: .linearGradient(Gradient(stops: stops), startPoint: .zero, endPoint: CGPoint(x: 0, y: 900)))
        let bass: Double = min(1, max(0, (state.v.sound.swell - 0.15) / 0.5))
        g.fill(Path(CGRect(x: 0, y: 0, width: width, height: horizon + 80)), with: .color(colors.night.color.opacity(0.5 * (1 - bass))))
        let sun: RGB = colors.b.mixed(with: RGB(1, 0.82, 0.48), 0.3 * bass)
        g.glow(width * 0.62, horizon + 40, 520 + 280 * bass, 110 + 190 * bass, sun, 0.1 + 0.85 * bass)
        for i in 0..<110 {
            let x: Double = FullScreenRidges.rnd(i, 5) * width, y: Double = FullScreenRidges.rnd(i, 6) * 250
            g.fill(Path(CGRect(x: x, y: y, width: 1.8, height: 1.8)), with: .color(.white.opacity(0.15 + 0.5 * FullScreenRidges.rnd(i, 7))))
        }
    }

    private func hills(_ g: GraphicsContext, width: Double, sound: FullScreenSound, land: FullScreenRidges, now: Double) {
        let lull: Double = 1 - smooth((sound.mist - 0.3) / 0.45)
        var beat: Double = 0
        if !s.still, let last = sound.beats.last {
            let age: Double = now - last.at
            beat = min(1, age * 23) * exp(-age * 8) * last.power
        }
        let along: Double = land.distance / FullScreenRidges.every
        let head = Int(floor(along))
        for k in (head - FullScreenRidges.count)...(head + 1) {
            let steps: Double = along - Double(k)
            let age: Double = steps / Double(FullScreenRidges.count)          // 0 at the front, 1 at the horizon
            if age > 1 { continue }
            // the front three follow the sound now, then keep what they heard when they set out
            let live: Double = s.still ? 1 : 1 - smooth(steps - 2)
            let old = land.records.first { $0.k == k }
            var points: [Double]
            var level: Double = sound.level
            if let old, live <= 0 {
                points = old.points
                level = old.level
            } else {
                points = FullScreenRidges.points(k, level: sound.level, low: sound.low, mid: sound.mid, high: sound.high)
                if let old, live < 1 {
                    for i in points.indices { points[i] = old.points[i] + (points[i] - old.points[i]) * live }
                    level = old.level + (level - old.level) * live
                }
            }
            draw(g, k: k, age: age, points: points, level: level, beat: beat, lull: lull, width: width)
        }
    }

    private func draw(_ ctx: GraphicsContext, k: Int, age: Double, points: [Double], level: Double, beat: Double, lull: Double, width: Double) {
        var g = ctx
        let near: Double = pow(1 - min(1, max(-0.1, age)), 1.75)
        let base: Double = horizon + 46 + near * 500
        let height: Double = 56 + near * 250
        let wide: Double = width * (1.02 + near * 0.5)
        let x0: Double = (width - wide) / 2 + (FullScreenRidges.rnd(k, 11) - 0.5) * 90 * near
        var crest = Path()
        for (i, v) in points.enumerated() {
            let x: Double = x0 + Double(i) / 160 * wide
            let at = CGPoint(x: x, y: base - v * height)
            if i == 0 { crest.move(to: at) } else { crest.addLine(to: at) }
        }
        var land = crest
        land.addLine(to: CGPoint(x: x0 + wide, y: 920))
        land.addLine(to: CGPoint(x: x0, y: 920))
        land.closeSubpath()
        let far: Double = smooth(age)
        g.opacity = 1 - smooth((age - 0.88) / 0.12)
        let dim: RGB = colors.night.mixed(with: black, 0.3)
        let pale: RGB = colors.deep.mixed(with: haze, 0.72)
        let body: RGB = dim.mixed(with: pale, pow(far, 0.8))
        let foot: RGB = body.mixed(with: haze.mixed(with: colors.b, 0.35), 0.34 * (1 - far * 0.7))
        g.fill(land, with: .linearGradient(Gradient(colors: [body.color, foot.color]), startPoint: CGPoint(x: 0, y: base - height * 0.55), endPoint: CGPoint(x: 0, y: base + 40)))
        let lit: Double = min(1, FullScreenRidges.force(level) + beat * 0.5 * (1 - far))
        let tint: RGB = colors.c.mixed(with: colors.b, min(1, max(0, age * 1.4)))
        let edge: RGB = tint.mixed(with: white, 0.45 * lit * (1 - far))
        if lit > 0.2 {
            g.stroke(crest, with: .color(edge.color.opacity(0.22 * lit * (1 - far * 0.6))), style: StrokeStyle(lineWidth: 4 + 9 * near * lit, lineJoin: .round))
        }
        let strength: Double = min(1, max(0, (0.24 + 0.76 * lit) * (1 - far * 0.55)))
        g.stroke(crest, with: .color(edge.color.opacity(strength)), style: StrokeStyle(lineWidth: 1 + near * (0.6 + 2.4 * lit), lineJoin: .round))
        // low mist that lifts while the song is quiet
        if lull > 0, k % 4 == 0, age > 0.05, age < 0.8 {
            let drift: Double = s.still ? 0 : sin(s.time * 0.11 + Double(k)) * 120
            let x: Double = width * (0.2 + 0.6 * FullScreenRidges.rnd(k, 13)) + drift
            g.glow(x, base - 4 - 26 * lull, 560 + 260 * near, 20 + 34 * near, haze.mixed(with: white, 0.45), 0.55 * lull)
        }
    }
}
