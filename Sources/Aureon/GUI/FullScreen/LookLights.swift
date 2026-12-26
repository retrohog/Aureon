import SwiftUI

// Lights: hanging curtains of colour. Worked out on a small picture and scaled up, which is also what softens it.

enum LightsCloth {
    static let width = 240, height = 150

    /// How strong a curtain is from its top (0) to below its hem (1).
    private static let fade: [Double] = {
        let stops: [(Double, Double)] = [(0, 0), (0.3, 0.22), (0.62, 0.55), (0.83, 1), (0.89, 0.85), (1, 0)]
        return (0..<256).map { i in
            let t = Double(i) / 255
            var k = 0; while k < stops.count - 2 && t > stops[k + 1].0 { k += 1 }
            let (t0, a) = stops[k], (t1, b) = stops[k + 1]
            return a + (b - a) * min(1, max(0, (t - t0) / (t1 - t0)))
        }
    }()

    static func image(time m: Double, power: Double, colors k: FullScreenColors) -> CGImage? {
        // colour, centre, width, hem, speed, seed, in a 360 × 225 design
        let curtains: [(RGB, Double, Double, Double, Double, Double)] = [
            (k.a, 34, 62, 178, 0.09, 0), (k.b, 118, 50, 204, 0.071, 2.1), (k.c, 214, 44, 158, 0.112, 4.4),
            (k.a, 326, 58, 196, 0.083, 1.3), (k.a.mixed(with: k.b, 0.5), 262, 66, 122, 0.057, 5.2), (k.a.mixed(with: k.c, 0.3), 148, 80, 108, 0.064, 3.3)
        ]
        let w = width, h = height, step = 360.0 / Double(w)
        var strength = [Double](repeating: 0, count: curtains.count * w), top = strength
        for (i, curtain) in curtains.enumerated() {
            let (_, at, wide, low, speed, seed) = curtain
            let centre = at + 30 * sin(m * speed * 2 + seed)
            for col in 0..<w {
                let x = (Double(col) + 0.5) * step
                if abs(x - centre) > wide * 1.7 { continue }
                let sway = 9 * sin(x * 0.031 + m * speed * 4 + seed)
                let d = (x + sway - centre) / wide * 1.05
                let fold = 0.5 + 0.34 * sin((x + sway * 2) * 0.105 + seed + m * speed * 3) + 0.16 * sin(x * 0.24 - m * speed * 5 + Double(i))
                strength[i * w + col] = min(1, max(0, exp(-d * d * 1.6) * (0.12 + 0.88 * fold * fold) * power))
                top[i * w + col] = low + 17 * sin(x * 0.024 + m * speed * 3 + seed * 2) + 7 * sin(x * 0.071 - m * speed * 2) - 222
            }
        }
        let ground = k.night, floor = k.night.mixed(with: RGB(0, 0, 0), 0.5)
        var pixels = [UInt32](repeating: 0, count: w * h)
        for row in 0..<h {
            let y = (Double(row) + 0.5) * step
            let bg = ground.mixed(with: floor, y / 225)
            // row by row the cloth is pushed sideways, so the folds hang and bend
            let dx = 15 * sin(y * 0.021 + m * 0.19) + 7 * sin(y * 0.047 - m * 0.13 + 2) - 4 * cos(y * 0.008)
            for px in 0..<w {
                let source = ((Double(px) + 0.5) * step + 30 - dx) * 360 / 420
                let col = min(w - 1, max(0, Int(source / step)))
                var r = bg.r, g = bg.g, b = bg.b
                for i in curtains.indices {
                    let s = strength[i * w + col]
                    if s <= 0 { continue }
                    let v = (y - top[i * w + col]) / 250
                    if v <= 0 || v >= 1 { continue }
                    let a = s * fade[Int(v * 255)], c = curtains[i].0
                    r += c.r * a; g += c.g * a; b += c.b * a
                }
                pixels[row * w + px] = 0xFF00_0000 | (UInt32(min(1, b) * 255) << 16) | (UInt32(min(1, g) * 255) << 8) | UInt32(min(1, r) * 255)
            }
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

struct LookLights: View {
    let s: FullScreenSample
    let colors: FullScreenColors

    var body: some View {
        let picture = LightsCloth.image(time: s.time, power: 0.55 + 0.8 * s.calm, colors: colors)
        Canvas { ctx, size in
            if let picture { ctx.draw(Image(decorative: picture, scale: 1).interpolation(.high), in: CGRect(origin: .zero, size: size)) }
        }
    }
}
