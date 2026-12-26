import SwiftUI

// Needles: two large meters on brushed metal. The faces are drawn once; the needles, the lamps' level and the row of lights move.

private let ink = Color(red: 0.165, green: 0.102, blue: 0.063)
private let dials = [CGRect(x: 70, y: 190, width: 620, height: 430), CGRect(x: 750, y: 190, width: 620, height: 430)]

private func pivot(_ d: CGRect) -> CGPoint { CGPoint(x: d.midX, y: d.maxY + 70) }

/// The point `r` out from the pivot, `angle` radians from upright.
private func point(_ d: CGRect, _ angle: Double, _ r: Double) -> CGPoint {
    let c = pivot(d)
    return CGPoint(x: c.x + CGFloat(sin(angle) * r), y: c.y - CGFloat(cos(angle) * r))
}

private func angle(_ place: Double) -> Double { (place * 2 - 1) * FullScreenRules.needleSpan }

private struct NeedlesFace: View, Equatable {
    static func == (a: NeedlesFace, b: NeedlesFace) -> Bool { true }

    var body: some View {
        Canvas { ctx, size in
            let all = CGRect(origin: .zero, size: size)
            ctx.fill(Path(all), with: .linearGradient(Gradient(stops: [.init(color: Color(red: 0.16, green: 0.145, blue: 0.165), location: 0), .init(color: Color(red: 0.10, green: 0.09, blue: 0.105), location: 0.55),
                                                                       .init(color: Color(red: 0.055, green: 0.047, blue: 0.063), location: 1)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            let k = min(size.width / 1440, size.height / 900)
            for i in 0..<Int(size.height / max(1, 3 * k)) {          // brushed metal
                let x = sin(Double(i) * 127.1 + 51 * 311.7) * 43758.5453
                ctx.fill(Path(CGRect(x: 0, y: CGFloat(i) * 3 * k, width: size.width, height: k)), with: .color(.white.opacity(0.006 + 0.018 * (x - floor(x)))))
            }
            var g = ctx
            g.fitDesign(size)
            g.glow(720, 440, 900, 430, RGB(0.85, 0.52, 0.17), 0.22)
            for (n, d) in dials.enumerated() { dial(g, d, n == 0 ? "LEFT" : "RIGHT") }
            g.draw(Text("AUREON").font(Typo.face(26, .heavy)).tracking(9).foregroundColor(Color(red: 0.85, green: 0.776, blue: 0.64)), at: CGPoint(x: 724, y: 99))
        }
    }

    private func dial(_ ctx: GraphicsContext, _ d: CGRect, _ label: String) {
        var rim = ctx
        rim.addFilter(.shadow(color: .black.opacity(0.75), radius: 20, x: 0, y: 18))
        rim.fill(Path(roundedRect: d.insetBy(dx: -16, dy: -16), cornerRadius: 26), with: .color(Color(red: 0.03, green: 0.027, blue: 0.04)))
        var g = ctx
        g.clip(to: Path(roundedRect: d, cornerRadius: 12))
        g.fill(Path(d), with: .color(Color(red: 0.79, green: 0.56, blue: 0.26)))
        g.fill(Path(d), with: .radialGradient(Gradient(stops: [.init(color: Color(red: 1, green: 0.94, blue: 0.77), location: 0), .init(color: Color(red: 0.97, green: 0.82, blue: 0.55), location: 0.55),
                                                              .init(color: Color(red: 0.91, green: 0.67, blue: 0.33).opacity(0), location: 1)]),
                                              center: CGPoint(x: d.midX, y: d.minY + d.height * 0.82), startRadius: 20, endRadius: d.width * 0.72))
        let r = Double(d.height) * 0.99
        func arc(_ from: Double, _ to: Double, _ r: Double) -> Path {
            var p = Path()
            for i in 0...40 {
                let at = point(d, angle(from + (to - from) * Double(i) / 40), r)
                if i == 0 { p.move(to: at) } else { p.addLine(to: at) }
            }
            return p
        }
        func line(_ a: Double, _ from: Double, _ to: Double) -> Path {
            var p = Path(); p.move(to: point(d, a, from)); p.addLine(to: point(d, a, to))
            return p
        }
        let red = Color(red: 0.66, green: 0.165, blue: 0.09)
        g.stroke(arc(0, 0.76, r), with: .color(ink), lineWidth: 3)
        g.stroke(arc(0.76, 1, r + 5), with: .color(red), lineWidth: 12)
        for mark in FullScreenRules.marks {
            let a = angle(mark.at), hot = mark.db > 0
            g.stroke(line(a, r, r + 28), with: .color(hot ? red : ink), lineWidth: 3)
            if mark.db == -2 || mark.db == -1 { continue }
            g.draw(Text(verbatim: (hot ? "+" : "") + "\(Int(mark.db))").font(Typo.face(23, .bold)).foregroundColor(hot ? Color(red: 0.39, green: 0.075, blue: 0.04) : ink), at: point(d, a, r + 54))
        }
        for i in 0..<38 { g.stroke(line(angle(Double(i) / 50), r, r + 12), with: .color(ink.opacity(0.6)), lineWidth: 1.5) }
        g.draw(Text("VU").font(Typo.face(54, .heavy)).foregroundColor(ink), at: CGPoint(x: d.midX, y: d.minY + d.height * 0.6))
        g.draw(Text(label).font(Typo.face(20, .bold)).tracking(4).foregroundColor(ink), at: CGPoint(x: d.midX, y: d.minY + d.height * 0.73))
    }
}

struct LookNeedles: View {
    let s: FullScreenSample

    var body: some View {
        ZStack {
            NeedlesFace().equatable()
            Canvas { ctx, size in
                var g = ctx
                g.fitDesign(size)
                for (n, d) in dials.enumerated() { needle(g, d, n == 0 ? s.vuL : s.vuR) }
                var on = Path(), off = Path()
                for i in 0..<48 {
                    for k in 0..<6 {
                        let r = CGRect(x: 410 + i * 13, y: 742 - k * 13, width: 8, height: 8)
                        if s.bands[i] * 6 > Double(k) + 0.5 { on.addRect(r) } else { off.addRect(r) }
                    }
                }
                let amber = Color(red: 0.91, green: 0.635, blue: 0.29)
                g.fill(on, with: .color(amber))
                g.fill(off, with: .color(amber.opacity(0.12)))
            }
        }
    }

    private func needle(_ ctx: GraphicsContext, _ d: CGRect, _ vu: Double) {
        var g = ctx
        g.clip(to: Path(roundedRect: d, cornerRadius: 12))
        g.fill(Path(d), with: .color(.black.opacity(0.1 * (1 - s.calm))))          // the lamp
        var p = Path()
        p.move(to: pivot(d)); p.addLine(to: point(d, FullScreenRules.needleAngle(vu), Double(d.height) * 0.99 + 34))
        var shadow = g
        shadow.translateBy(x: 9, y: 8)
        shadow.stroke(p, with: .color(Color(red: 0.27, green: 0.14, blue: 0.02).opacity(0.3)), lineWidth: 6)
        g.stroke(p, with: .color(Color(red: 0.09, green: 0.063, blue: 0.047)), style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
        g.fill(Path(ellipseIn: CGRect(x: d.midX - 74, y: d.maxY + 26 - 74, width: 148, height: 148)), with: .color(Color(red: 0.08, green: 0.063, blue: 0.075)))
        g.fill(Path(d), with: .linearGradient(Gradient(stops: [.init(color: .white.opacity(0.28), location: 0), .init(color: .white.opacity(0.04), location: 0.3), .init(color: Color(red: 0.35, green: 0.16, blue: 0).opacity(0.16), location: 1)]),
                                              startPoint: CGPoint(x: 0, y: d.minY), endPoint: CGPoint(x: 0, y: d.maxY)))
    }
}
