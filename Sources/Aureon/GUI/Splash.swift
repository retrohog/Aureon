import AppKit
import QuartzCore

// The launch animation: a headphone cable writes the letter a, pulls back and plugs into a DAC. The DAC wakes up (its screen runs through covers from the
// library, the knob turns up), a signal runs back through the cable, and the cable writes the rest of the name. A small borderless window shows it while the
// real start-up work goes on in parallel; the main window then fades in as the splash fades out.
// Everything is a layer moved by Core Animation, so the main thread draws nothing per frame.

enum SplashPolicy {
    /// The animation itself, then the dissolve into the main window.
    static let duration = 3.2
    static let dissolve = 0.45
    /// The splash never keeps the app waiting longer than this, whatever the start-up does.
    static let hardCap = 4.5
    /// With Reduce Motion: the finished name, held this long, then a plain fade.
    static let reducedHold = 0.6
    static let reducedDissolve = 0.2
    static let size = CGSize(width: 520, height: 320)
    static let settingKey = "aureon.launchAnimation"

    /// Whether the animation is shown at all: never in snapshots, tests or with AUREON_NO_SPLASH, and not when the setting is off.
    static func enabled(environment: [String: String], setting: Bool) -> Bool {
        if environment["AUREON_NO_SPLASH"] != nil || environment["AUREON_SNAPSHOT"] != nil || environment["AUREON_TESTING"] != nil { return false }
        return setting
    }
    static var setting: Bool { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }

    /// Light or dark, as the window that opens after it will be. The model does not exist yet, so this reads what it will read.
    @MainActor static func isLight(defaults d: UserDefaults = .standard, systemIsLight: Bool? = nil) -> Bool {
        // before the new look has been applied, the window opens with the standard theme, which follows the system
        let mode: AppearanceMode = d.integer(forKey: NewLook.key) < NewLook.version ? .system : PlayerModel.startingTheme(defaults: d, environmentTheme: nil).mode
        switch mode { case .light: return true; case .dark: return false; case .system: return systemIsLight ?? (NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua) }
    }
}

/// When the splash is over: the animation is done and so is the start-up, or the cap is reached, or the person skipped it.
struct SplashFinish {
    var animationDone = false
    var startupDone = false
    var skipped = false
    func shouldFinish(elapsed: Double, hardCap: Double = SplashPolicy.hardCap) -> Bool { skipped || (animationDone && startupDone) || elapsed >= hardCap }
}

// MARK: - The mark and the name as one cable

/// The strokes of the mark, y down: letters 100 tall on a line at 110, drawn with a round cable 25 thick. The mark is the a with its plug.
enum CableMark {
    static let stroke = 25.0, line = 110.0
    /// Where the a's cable ends and the plug begins, and where it does for the whole name.
    static let aEnd = 132.0, nameEnd = 800.0
    static let plugScale = 0.6
    static let orange = RGB(1, 0.353, 0.212), gold = RGB(0.878, 0.635, 0.122)

    /// A circle drawn anticlockwise from its right side, as a pen would.
    static func ring(_ x: Double, _ y: Double, _ r: Double) -> CGPath {
        let p = CGMutablePath()
        p.addRelativeArc(center: CGPoint(x: x, y: y), radius: r, startAngle: 0, delta: -2 * .pi)
        return p
    }
    private static func path(_ build: (CGMutablePath) -> Void) -> CGPath { let p = CGMutablePath(); build(p); return p }
    private static func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    static let aLoop = ring(60, 60, 50)
    static let aStem = path { $0.move(to: pt(110, 0)); $0.addLine(to: pt(110, 88)); $0.addQuadCurve(to: pt(aEnd, 110), control: pt(110, 110)) }

    /// The other letters: their strokes in writing order, and where each letter begins.
    static let letters: [(start: Double, strokes: [CGPath])] = [
        (170, [path { $0.move(to: pt(170, 10)); $0.addLine(to: pt(170, 62)); $0.addQuadCurve(to: pt(216, 110), control: pt(170, 110)); $0.addQuadCurve(to: pt(262, 62), control: pt(262, 110)); $0.addLine(to: pt(262, 10)) },
               path { $0.move(to: pt(262, 10)); $0.addLine(to: pt(262, 110)) }]),
        (310, [path { $0.move(to: pt(310, 110)); $0.addLine(to: pt(310, 10)) },
               path { $0.move(to: pt(310, 62)); $0.addQuadCurve(to: pt(362, 10), control: pt(310, 10)) }]),
        (396, [path {
            $0.move(to: pt(396, 60)); $0.addLine(to: pt(494, 60))
            $0.addRelativeArc(center: pt(444.5, 60), radius: 49.5, startAngle: 0, delta: 0.84 - 2 * .pi)
        }]),
        (528, [ring(578, 60, 50)]),
        (676, [path { $0.move(to: pt(676, 110)); $0.addLine(to: pt(676, 10)) },
               path { $0.move(to: pt(676, 62)); $0.addQuadCurve(to: pt(722, 10), control: pt(676, 10)); $0.addQuadCurve(to: pt(768, 62), control: pt(768, 10)); $0.addLine(to: pt(768, 84)); $0.addQuadCurve(to: pt(794, 110), control: pt(768, 110)); $0.addLine(to: pt(nameEnd, 110)) }])
    ]

    /// The plug, pointing right from (0, 0), in its own units: the grip, then the gold pin with its two insulating rings.
    static let grip = CGPath(roundedRect: CGRect(x: -14, y: -34, width: 58, height: 68), cornerWidth: 14, cornerHeight: 14, transform: nil)
    static let pin = path {
        $0.addRect(CGRect(x: 44, y: -16, width: 34, height: 32)); $0.addRect(CGRect(x: 82, y: -16, width: 12, height: 32))
        $0.move(to: pt(98, -16)); $0.addLine(to: pt(110, -16)); $0.addQuadCurve(to: pt(126, 0), control: pt(126, -12)); $0.addQuadCurve(to: pt(110, 16), control: pt(126, 12)); $0.addLine(to: pt(98, 16)); $0.closeSubpath()
    }

    /// The box around the mark with its plug, cable thickness included.
    static let bounds = CGRect(x: -2.5, y: -12.5, width: 214, height: 143)

    /// The mark's pieces fitted into `rect` (y down): the cable's line and its thickness, the grip and the pin.
    static func fitted(in rect: CGRect) -> (cable: CGPath, width: CGFloat, grip: CGPath, pin: CGPath) {
        let s = min(rect.width / bounds.width, rect.height / bounds.height)
        let fit = CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: s, y: s).translatedBy(x: -bounds.midX, y: -bounds.midY)
        let plug = fit.translatedBy(x: aEnd + 4, y: line).scaledBy(x: plugScale, y: plugScale)
        let cable = CGMutablePath(), g = CGMutablePath(), p = CGMutablePath()
        cable.addPath(aLoop, transform: fit); cable.addPath(aStem, transform: fit)
        g.addPath(grip, transform: plug); p.addPath(pin, transform: plug)
        return (cable, stroke * s, g, p)
    }
}

// MARK: - The scene

/// The layers of the animation and what each one does over time. A track is a pure function of time, so the same scene can be played by Core Animation
/// (sampled into keyframes) or frozen at any moment for a picture.
@MainActor
final class SplashScene {
    struct Track {
        let layer: CALayer
        let keyPath: String
        let value: (Double) -> Any
    }

    let root = CALayer()
    /// Holds everything in the mark's units, y down; the camera moves it.
    let stage = CALayer()
    private(set) var tracks: [Track] = []
    let size: CGSize

    // the moments of the choreography, in seconds
    static let writeA = (0.08, 0.66), pullBack = (0.74, 0.92), click = 1.12, writeName = (1.72, 2.55), signal = (2.62, 3.12)
    static let coverCount = 10, coverSide = 100.0
    static let boxSize = CGSize(width: 236, height: 140)

    static func seg(_ t: Double, _ a: Double, _ b: Double) -> Double { min(1, max(0, (t - a) / (b - a))) }
    private static func easeInOut(_ x: Double) -> Double { x * x * (3 - 2 * x) }
    private static func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
    private static func easeBack(_ x: Double) -> Double { 1 + 2.7 * pow(x - 1, 3) + 1.7 * pow(x - 1, 2) }
    private static func mix(_ a: Double, _ b: Double, _ k: Double) -> Double { a + (b - a) * k }

    /// How far the name is written, 0 to 1, and where the plug is because of it.
    static func written(_ t: Double) -> Double { easeInOut(seg(t, writeName.0, writeName.1)) }
    static func plugX(_ t: Double) -> Double { mix(CableMark.aEnd, CableMark.nameEnd, written(t)) }
    /// The cable's distance from the DAC: it waits, pulls back, goes in and settles.
    static func cableOffset(_ t: Double) -> Double {
        if t < click { return -64 - 16 * easeInOut(seg(t, pullBack.0, pullBack.1)) + 80 * pow(seg(t, 0.94, click), 2) }
        return -5 * exp(-9 * (t - click)) * sin(30 * (t - click))
    }
    /// The left edge of the DAC: it slides in at the start, takes the push of the plug and then travels with it.
    static func boxX(_ t: Double) -> Double {
        let push = t < click ? 0 : 11 * exp(-7 * (t - click)) * sin(26 * (t - click))
        return plugX(t) + 37 + 260 * (1 - easeOut(seg(t, 0.12, 0.72))) + push
    }
    /// How far down the strip of covers the DAC's screen is, in covers.
    static func coverPosition(_ t: Double, count: Int) -> Double {
        let q = max(0, (t - click - 0.1) / 0.13), i = floor(q)
        return i >= Double(count - 1) ? Double(count - 1) : (i < 1 ? 0 : i - 1 + easeInOut(q - i))
    }

    init(size: CGSize = SplashPolicy.size, scale: CGFloat = 2, light: Bool? = nil, covers: [CGImage]? = nil) {
        self.size = size
        let light = light ?? SplashPolicy.isLight()
        func rgb(_ r: Double, _ g: Double, _ b: Double) -> CGColor { RGB(r, g, b).cg }
        let cableColor = light ? rgb(0.106, 0.106, 0.133) : rgb(0.965, 0.949, 0.918)
        let edge = light ? rgb(0.659, 0.643, 0.604) : rgb(0.361, 0.361, 0.404)
        let orange = CableMark.orange.cg, gold = CableMark.gold.cg
        let shade: Float = light ? 0.2 : 0.55

        root.bounds = CGRect(origin: .zero, size: size)
        root.position = CGPoint(x: size.width / 2, y: size.height / 2)
        root.cornerRadius = 12
        root.masksToBounds = true
        let paper = CAGradientLayer()
        paper.frame = root.bounds
        paper.colors = light ? [rgb(0.914, 0.898, 0.863), rgb(1, 1, 1)] : [rgb(0.051, 0.051, 0.063), rgb(0.149, 0.149, 0.176)]
        root.addSublayer(paper)
        root.addSublayer(stage)
        stage.name = "stage"

        // the camera keeps the cable and the DAC together in view
        let w = Double(size.width), h = Double(size.height)
        add(stage, "transform") { t in
            let left = Self.mix(-86, -3, Self.easeInOut(Self.seg(t, 0.98, 1.4))), right = Self.plugX(t) + 273
            let s = min(1, (w - 42) / (right - left))
            let m = CATransform3DConcat(CATransform3DMakeScale(s, -s, 1), CATransform3DMakeTranslation(w / 2 - (left + right) / 2 * s, h / 2 + 66 * s, 0))
            return NSValue(caTransform3D: m)
        }

        // the cable
        let cable = CALayer()
        cable.name = "cable"
        add(cable, "position.x") { Self.cableOffset($0) }
        func strokeLayer(_ p: CGPath, _ color: CGColor, _ width: Double = CableMark.stroke, name: String? = nil) -> CAShapeLayer {
            let l = CAShapeLayer()
            l.path = p; l.fillColor = nil; l.strokeColor = color; l.lineWidth = width; l.lineCap = .round; l.lineJoin = .round; l.contentsScale = scale; l.name = name
            return l
        }
        /// A stroke that writes itself. A round end shows as a dot even at no length, so it is hidden until it has begun.
        func write(_ p: CGPath, name: String, _ progress: @escaping (Double) -> Double) {
            let l = strokeLayer(p, cableColor, name: name)
            cable.addSublayer(l)
            add(l, "strokeEnd") { progress($0) }
            add(l, "opacity") { progress($0) > 0.004 ? 1 : 0 }
        }
        write(CableMark.aLoop, name: "a.loop") { Self.easeInOut(Self.seg($0, Self.writeA.0, 0.52)) }
        write(CableMark.aStem, name: "a.stem") { Self.easeInOut(Self.seg($0, 0.4, Self.writeA.1)) }
        if light {
            let shinePath = CGMutablePath()
            shinePath.addRelativeArc(center: CGPoint(x: 60, y: 60), radius: 47, startAngle: 1.12 * .pi, delta: 0.38 * .pi)
            let shine = strokeLayer(shinePath, CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.26), 4.5)
            cable.addSublayer(shine)
            add(shine, "opacity") { Self.seg($0, 0.5, 0.6) }
        }
        // the cable paid out along the line while the letters rise from it
        let run = CGMutablePath(); run.move(to: CGPoint(x: CableMark.aEnd, y: CableMark.line)); run.addLine(to: CGPoint(x: CableMark.nameEnd, y: CableMark.line))
        let lineLayer = strokeLayer(run, cableColor, name: "line")
        cable.addSublayer(lineLayer)
        add(lineLayer, "strokeEnd") { Self.written($0) }
        add(lineLayer, "strokeStart") { Self.easeInOut(Self.seg(Self.written($0), 0.35, 1)) * (794 - CableMark.aEnd) / (CableMark.nameEnd - CableMark.aEnd) }
        add(lineLayer, "opacity") { Self.written($0) > 0 ? 1 : 0 }
        for letter in CableMark.letters {
            let last = letter.start == CableMark.letters.last?.start
            let p: (Double) -> Double = { t in
                let own = last ? Self.seg(Self.written(t), 0.8, 1) : Self.seg(Self.plugX(t), letter.start + 20, letter.start + 190)
                return max(own, Self.seg(t, 2.4, 2.6))
            }
            let two = letter.strokes.count > 1
            for (i, s) in letter.strokes.enumerated() {
                write(s, name: "letter.\(Int(letter.start)).\(i)") { t in Self.easeOut(i == 0 ? min(1, p(t) * (two ? 1.5 : 1)) : Self.seg(p(t), 0.35, 1)) }
            }
        }

        // the signal: twice from the DAC back into the a, then once along the whole name
        func pulse(_ p: CGPath, reversed: Bool, tail: Double, _ position: @escaping (Double) -> Double) {
            let l = strokeLayer(p, orange, 8, name: "signal")
            cable.addSublayer(l)
            let a: (Double) -> Double = { min(1, max(0, position($0) - tail)) }, b: (Double) -> Double = { min(1, max(0, position($0))) }
            add(l, "strokeStart") { reversed ? 1 - b($0) : a($0) }
            add(l, "strokeEnd") { reversed ? 1 - a($0) : b($0) }
            add(l, "opacity") { b($0) - a($0) > 0.004 ? 1 : 0 }
        }
        for start in [Self.click + 0.05, Self.click + 0.3] {
            pulse(CableMark.aStem, reversed: true, tail: 0.5) { ($0 - start) / 0.22 }
            pulse(CableMark.aLoop, reversed: false, tail: 0.3) { ($0 - start - 0.12) / 0.42 }
        }
        let sweep = CALayer(), window = CALayer()
        sweep.name = "sweep"
        for s in [CableMark.aLoop, CableMark.aStem] + CableMark.letters.flatMap(\.strokes) { sweep.addSublayer(strokeLayer(s, orange, 8)) }
        window.backgroundColor = CGColor(gray: 0, alpha: 1)
        window.bounds = CGRect(x: 0, y: 0, width: 90, height: 170)
        window.position = CGPoint(x: CableMark.nameEnd, y: 55)
        sweep.mask = window
        cable.addSublayer(sweep)
        add(window, "position.x") { Self.mix(CableMark.nameEnd, -60, Self.seg($0, Self.signal.0, Self.signal.1)) }
        add(sweep, "opacity") { $0 > Self.signal.0 && $0 < Self.signal.1 ? 1 : 0 }

        // the plug
        let plug = CALayer()
        plug.name = "plug"
        plug.position = CGPoint(x: CableMark.aEnd + 4, y: CableMark.line)
        func filled(_ p: CGPath, _ color: CGColor) -> CAShapeLayer { let l = CAShapeLayer(); l.path = p; l.fillColor = color; l.contentsScale = scale; return l }
        plug.addSublayer(filled(CableMark.grip, orange))
        plug.addSublayer(filled(CGPath(roundedRect: CGRect(x: -6, y: -26, width: 42, height: 7), cornerWidth: 3.5, cornerHeight: 3.5, transform: nil), CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.35)))
        plug.addSublayer(filled(CableMark.pin, gold))
        cable.addSublayer(plug)
        add(plug, "position.x") { Self.plugX($0) + 4 }
        add(plug, "transform.scale") { CableMark.plugScale * max(0.02, Self.easeBack(Self.seg($0, 0.56, 0.76))) }
        add(plug, "opacity") { $0 > 0.57 ? 1 : 0 }
        stage.addSublayer(cable)

        // the DAC lies over the cable, so the pin disappears into its socket
        let box = CALayer()
        box.name = "dac"
        box.position = CGPoint(x: 0, y: -5)
        add(box, "position.x") { Self.boxX($0) }
        stage.addSublayer(box)
        let bw = Double(Self.boxSize.width), bh = Double(Self.boxSize.height)
        func rect(_ r: CGRect, _ radius: Double, _ color: CGColor?) -> CALayer { let l = CALayer(); l.frame = r; l.cornerRadius = radius; l.backgroundColor = color; l.contentsScale = scale; box.addSublayer(l); return l }
        func shadow(_ l: CALayer, _ p: CGPath, _ opacity: Float) { l.shadowPath = p; l.shadowColor = CGColor(gray: 0, alpha: 1); l.shadowOpacity = opacity; l.shadowOffset = .zero; l.shadowRadius = 7 }
        shadow(rect(CGRect(x: 0, y: 0, width: 1, height: 1), 0, nil), CGPath(roundedRect: CGRect(x: 6, y: bh - 4, width: bw - 12, height: 16), cornerWidth: 8, cornerHeight: 8, transform: nil), shade)
        for x in [26, bw - 60] { _ = rect(CGRect(x: x, y: bh - 4, width: 34, height: 9), 3, edge) }
        _ = rect(CGRect(x: -7, y: 96, width: 12, height: 38), 4, gold)
        func gradient(_ r: CGRect, _ radius: Double, _ colors: [CGColor], border: Double) {
            let g = CAGradientLayer(); g.frame = r; g.cornerRadius = radius; g.colors = colors; g.borderColor = edge; g.borderWidth = border; box.addSublayer(g)
        }
        gradient(CGRect(x: 0, y: 0, width: bw, height: bh), 20, light ? [rgb(1, 1, 1), rgb(0.851, 0.839, 0.812), rgb(0.725, 0.71, 0.675)] : [rgb(0.29, 0.29, 0.329), rgb(0.2, 0.2, 0.231), rgb(0.125, 0.125, 0.153)], border: 1.5)
        let inner = rect(CGRect(x: 2, y: 2, width: bw - 4, height: bh - 4), 18, nil)
        inner.borderWidth = 1.5; inner.borderColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: light ? 0.8 : 0.16)

        // its screen: covers on a strip that jumps from one to the next
        let side = Self.coverSide
        let screen = rect(CGRect(x: 22, y: 20, width: side, height: side), 12, rgb(0.047, 0.047, 0.063))
        screen.name = "screen"
        screen.masksToBounds = true
        let strip = CALayer()
        strip.name = "strip"
        let pictures = covers ?? ArtCache.shared.sample(Self.coverCount, maxPixel: 220)
        let count = max(pictures.count, 6)
        for i in 0..<count {
            let tile = CALayer()
            tile.frame = CGRect(x: 0, y: Double(i) * side, width: side, height: side)
            if pictures.isEmpty { Self.drawTile(i, in: tile, side: side) } else {
                tile.contents = pictures[i % pictures.count]
                tile.contentsGravity = .resizeAspectFill; tile.masksToBounds = true
                tile.transform = CATransform3DMakeScale(1, -1, 1)           // the stage is upside down for pictures
            }
            strip.addSublayer(tile)
        }
        screen.addSublayer(strip)
        add(strip, "position.y") { -Self.coverPosition($0, count: count) * side }
        add(strip, "opacity") { Self.seg($0, Self.click + 0.02, Self.click + 0.14) }

        // the knob, its scale and the level bars
        let turn: (Double) -> Double = { -135 + 215 * Self.easeOut(Self.seg($0, Self.click + 0.1, Self.click + 0.75)) }
        for q in stride(from: -135.0, through: 135, by: 27) {
            let a = q * .pi / 180
            let dot = rect(CGRect(x: 178 + 45 * sin(a) - 2.6, y: 58 - 45 * cos(a) - 2.6, width: 5.2, height: 5.2), 2.6, edge)
            add(dot, "backgroundColor") { t in t > Self.click + 0.02 && q <= turn(t) + 1 ? orange : edge }
        }
        shadow(rect(CGRect(x: 178, y: 62, width: 1, height: 1), 0, nil), CGPath(ellipseIn: CGRect(x: -33, y: -33, width: 66, height: 66), transform: nil), shade * 0.8)
        gradient(CGRect(x: 145, y: 25, width: 66, height: 66), 33, light ? [rgb(1, 1, 1), rgb(0.812, 0.796, 0.765)] : [rgb(0.353, 0.353, 0.396), rgb(0.169, 0.169, 0.2)], border: 1.2)
        let pointer = CALayer()
        pointer.name = "knob"
        pointer.position = CGPoint(x: 178, y: 58)
        let hand = CALayer(); hand.frame = CGRect(x: -2.5, y: -28, width: 5, height: 17); hand.cornerRadius = 2.5; hand.backgroundColor = orange
        pointer.addSublayer(hand)
        box.addSublayer(pointer)
        add(pointer, "transform.rotation.z") { turn($0) * .pi / 180 }
        for k in 0..<9 {
            let bar = CALayer()
            bar.anchorPoint = CGPoint(x: 0.5, y: 1)
            bar.bounds = CGRect(x: 0, y: 0, width: 4.4, height: 4)
            bar.position = CGPoint(x: 148.2 + Double(k) * 7.6, y: 122)
            bar.cornerRadius = 2.2
            box.addSublayer(bar)
            add(bar, "bounds.size.height") { t in 4.4 + Self.seg(t, Self.click + 0.02, Self.click + 0.14) * 14 * abs(sin(t * (7 + Double(k) * 1.3) + Double(k) * 1.7)) }
            add(bar, "backgroundColor") { $0 > Self.click + 0.02 ? orange : edge }
        }

        // the click: short lines fly off the socket
        func burst(_ t: Double) -> CGPath {
            let b = Self.seg(t, Self.click, Self.click + 0.32), r0 = 26 + 26 * Self.easeOut(b), r1 = r0 + 15 * (1 - b) + 0.01, x = Self.plugX(Self.click) + 29
            let p = CGMutablePath()
            for d in [-150.0, -120, -90, -60, 90, 120, 150] {
                let a = d * .pi / 180
                p.move(to: CGPoint(x: x + r0 * cos(a), y: 110 + r0 * sin(a))); p.addLine(to: CGPoint(x: x + r1 * cos(a), y: 110 + r1 * sin(a)))
            }
            return p
        }
        let sparks = strokeLayer(burst(0), orange, 5, name: "sparks")
        stage.addSublayer(sparks)
        add(sparks, "path") { burst($0) }
        add(sparks, "lineWidth") { 5 * (1 - Self.seg($0, Self.click, Self.click + 0.32)) + 1 }
        add(sparks, "opacity") { $0 > Self.click && $0 < Self.click + 0.32 ? 1 : 0 }

        apply(at: 0)
    }

    private func add(_ layer: CALayer, _ keyPath: String, _ value: @escaping (Double) -> Any) { tracks.append(Track(layer: layer, keyPath: keyPath, value: value)) }

    /// A plain drawn cover, for a library that has none yet.
    private static func drawTile(_ i: Int, in tile: CALayer, side: Double) {
        let grounds = [RGB(0.98, 0.76, 0.24), RGB(0.16, 0.24, 0.55), RGB(0.91, 0.32, 0.27), RGB(0.09, 0.45, 0.40), RGB(0.95, 0.62, 0.72), RGB(0.12, 0.12, 0.15)]
        let marks = [RGB(0.91, 0.32, 0.27), RGB(0.98, 0.76, 0.24), RGB(0.98, 0.93, 0.84), RGB(0.98, 0.62, 0.35), RGB(0.29, 0.16, 0.45), CableMark.orange]
        tile.backgroundColor = grounds[i % grounds.count].cg
        for k in 0..<3 {
            let r = side * (0.36 - Double(k) * 0.11), dot = CALayer()
            dot.frame = CGRect(x: side / 2 - r, y: side / 2 - r, width: r * 2, height: r * 2); dot.cornerRadius = r
            dot.backgroundColor = (k == 1 ? grounds : marks)[i % grounds.count].cg
            tile.addSublayer(dot)
        }
    }

    /// Sets every layer to how it looks at `t` seconds (no animation).
    func apply(at t: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for tr in tracks { tr.layer.setValue(tr.value(t), forKeyPath: tr.keyPath) }
        CATransaction.commit()
    }

    /// Plays the whole scene on the compositor: each track sampled into keyframes, so nothing is computed per frame.
    func play(from now: CFTimeInterval = CACurrentMediaTime(), duration: Double = SplashPolicy.duration) {
        let rate = 60.0
        let n = Int(duration * rate)
        let times = (0...n).map { Double($0) / rate }
        for tr in tracks {
            let a = CAKeyframeAnimation(keyPath: tr.keyPath)
            a.values = times.map { tr.value($0) }
            a.keyTimes = times.map { NSNumber(value: $0 / duration) }
            a.calculationMode = .linear
            a.duration = duration
            a.beginTime = now
            a.fillMode = .both
            a.isRemovedOnCompletion = false
            tr.layer.add(a, forKey: "splash." + tr.keyPath)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for tr in tracks { tr.layer.setValue(tr.value(duration), forKeyPath: tr.keyPath) }
        CATransaction.commit()
    }

    /// A picture of the scene at `t`, for the keyframe snapshots.
    func image(at t: Double, scale: CGFloat = 2) -> CGImage? {
        apply(at: t)
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        root.render(in: ctx)
        return ctx.makeImage()
    }

    /// Takes the animations off and lets go of everything.
    func tearDown() {
        func strip(_ l: CALayer) { l.removeAllAnimations(); l.mask = nil; l.sublayers?.forEach(strip); l.contents = nil }
        strip(root)
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        tracks = []
    }
}

private extension RGB {
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
}

// MARK: - The window and its run

final class SplashWindow: NSWindow {
    override var canBecomeKey: Bool { false }       // it never takes the keyboard from the app's window
    override var canBecomeMain: Bool { false }
}

private final class SplashHost: NSView {
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { self }
}

@MainActor
final class SplashController {
    static let shared = SplashController()
    struct Config {
        var duration = SplashPolicy.duration
        var dissolve = SplashPolicy.dissolve
        var hardCap = SplashPolicy.hardCap
        var reducedHold = SplashPolicy.reducedHold
        var reducedDissolve = SplashPolicy.reducedDissolve
        var reduceMotion = false
        static let fast = Config(duration: 0.3, dissolve: 0.1, hardCap: 1.5, reducedHold: 0.1, reducedDissolve: 0.05, reduceMotion: false)
    }

    private(set) var window: SplashWindow?
    private(set) var isRunning = false
    private var scene: SplashScene?
    private var config = Config()
    private var finish = SplashFinish()
    private var started = Date()
    private var timer: Timer?
    private var monitor: Any?
    private var findMain: () -> NSWindow? = { nil }
    private var startupReady: () -> Bool = { true }
    private var main: NSWindow?
    private var appearObserver: NSObjectProtocol?
    private var completion: (() -> Void)?
    private(set) var concluding = false
    /// Which run a delayed clean-up belongs to, so a late one from an earlier run cannot cut a newer one short.
    private var generation = 0

    /// Shows the splash. `findMain` finds the app's main window (it may not exist yet); `startupReady` says whether the start-up work is done.
    func begin(config: Config = Config(), findMain: @escaping () -> NSWindow?, startupReady: @escaping () -> Bool, completion: (() -> Void)? = nil) {
        guard !isRunning else { return }
        isRunning = true; concluding = false; generation += 1
        self.config = config; self.findMain = findMain; self.startupReady = startupReady; self.completion = completion
        finish = SplashFinish(); started = Date()

        let scene = SplashScene()
        self.scene = scene
        let size = SplashPolicy.size
        let host = SplashHost(frame: NSRect(origin: .zero, size: size))
        host.wantsLayer = true
        host.layer = CALayer()
        host.layer?.addSublayer(scene.root)
        scene.root.position = CGPoint(x: size.width / 2, y: size.height / 2)
        let w = SplashWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = true
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.level = .floating
        w.center()
        window = w
        hideMain()
        // the app's window appears while the splash runs: keep it clear until the dissolve
        appearObserver = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, !self.concluding, let win = n.object as? NSWindow, !(win is SplashWindow), win.canBecomeMain else { return }
                if win.alphaValue != 0 { win.alphaValue = 0; win.ignoresMouseEvents = true }
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] e in
            guard let self, self.isRunning, !self.concluding else { return e }
            MainActor.assumeIsolated { self.skip() }
            return nil          // the click or key that skips the splash does nothing else
        }
        w.alphaValue = 0
        w.orderFrontRegardless()
        // a short fade-in of the window itself, so the first frame is not a rectangle
        NSAnimationContext.runAnimationGroup { c in c.duration = 0.12; w.animator().alphaValue = 1 }
        if config.reduceMotion { scene.apply(at: config.duration) } else { scene.play(duration: config.duration) }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func hideMain() {
        main = findMain()
        if let m = main { m.alphaValue = 0; m.ignoresMouseEvents = true }
    }

    private func tick() {
        guard isRunning, !concluding else { return }
        let elapsed = Date().timeIntervalSince(started)
        if main == nil { hideMain() }
        let animationLength = config.reduceMotion ? config.reducedHold : config.duration
        if elapsed >= animationLength { finish.animationDone = true }
        if main != nil && startupReady() { finish.startupDone = true }
        if finish.shouldFinish(elapsed: elapsed, hardCap: config.hardCap) { conclude() }
    }

    /// A click or a key: the splash ends at once (with a brief dissolve).
    func skip() { finish.skipped = true; if isRunning, !concluding { conclude(quick: true) } }

    private func conclude(quick: Bool = false) {
        guard isRunning, !concluding, let w = window else { return }
        concluding = true
        timer?.invalidate(); timer = nil
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        if let o = appearObserver { NotificationCenter.default.removeObserver(o); appearObserver = nil }
        let main = self.main ?? findMain()
        let length = quick ? 0.15 : (config.reduceMotion ? config.reducedDissolve : config.dissolve)
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = length
            c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            w.animator().alphaValue = 0
            main?.animator().alphaValue = 1
        }, completionHandler: { [weak self, run = generation] in
            MainActor.assumeIsolated { if let self, self.generation == run { self.tearDown(main: main) } }
        })
        // never left behind if the animation context does not call back
        let run = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + length + 0.6) { [weak self] in MainActor.assumeIsolated { if let self, self.generation == run { self.tearDown(main: main) } } }
    }

    /// True when no window of the app itself (anything but the splash) exists.
    static func needsAppWindow(_ windows: [NSWindow]) -> Bool { !windows.contains { !($0 is SplashWindow) && $0.canBecomeMain } }

    /// Asks the system to reopen the running app, which opens its window (the same request a click on the Dock icon sends).
    static func reopenAppWindow() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
    }

    /// The splash window is ordered out, closed and released, not just hidden; the app's window is whole again and is key.
    private func tearDown(main: NSWindow?) {
        guard isRunning else { return }
        isRunning = false
        scene?.tearDown(); scene = nil
        if let w = window {
            w.orderOut(nil)
            w.contentView = nil
            w.close()
        }
        window = nil
        if let m = main ?? findMain() {
            m.alphaValue = 1; m.ignoresMouseEvents = false
            m.makeKeyAndOrderFront(nil)
        } else if Self.needsAppWindow(NSApp?.windows ?? []) {
            // The app's own window never opened (AppKit can skip opening it when the splash was already on screen): ask for it the way a click on the Dock icon would.
            Self.reopenAppWindow()
        }
        self.main = nil
        let done = completion; completion = nil
        done?()
    }
}
