import SwiftUI
import AppKit
import QuartzCore

// The light under the notch player. It has its own window directly below the player's, so the player keeps its size and its clicks.

enum NotchGlowStyle: String, CaseIterable {
    case edge, songLine, halo
    var title: String { switch self { case .edge: "Edge light"; case .songLine: "Song line"; case .halo: "Halo" } }
}

enum NotchGlowStrength: String, CaseIterable {
    case low, medium, high
    var title: String { rawValue.capitalized }
    var gain: Double { switch self { case .low: 0.62; case .medium: 1; case .high: 1.4 } }
}

enum NotchGlowColour: String, CaseIterable {
    case album, orange, white
    var title: String { switch self { case .album: "Album cover"; case .orange: "Orange"; case .white: "White" } }
}

enum NotchGlowMath {
    static let minLuminance = 0.4

    static func stored<T: RawRepresentable>(_ value: Any?, or fallback: T) -> T where T.RawValue == String {
        (value as? String).flatMap { T(rawValue: $0) } ?? fallback
    }

    /// Quick to rise with the bass, slow to fall.
    static func ease(_ level: Double, toward target: Double, dt: Double) -> Double {
        level + (target - level) * (1 - exp(-max(0, dt) / (target > level ? 0.06 : 0.5)))
    }

    /// `drive` 0 is the rest level, 1 the loudest.
    static func opacity(drive: Double, strength: NotchGlowStrength) -> Double {
        min(1, (0.2 + 0.8 * min(1, max(0, drive))) * strength.gain)
    }

    /// A stream or a song of unknown length has the whole line.
    static func songFraction(position: Double, duration: Double) -> Double {
        duration > 0 ? ScrubMath.fraction(position: position, duration: duration) : 1
    }

    static func stops(_ colour: NotchGlowColour, palette: ArtPalette) -> [RGB] {
        switch colour {
        case .orange: return [CableMark.orange, RGB(1, 0.5, 0.27), RGB(1, 0.635, 0.36)]
        case .white: return [RGB(1, 0.93, 0.84), RGB(1, 0.98, 0.94), RGB(0.95, 0.9, 0.82)]
        case .album:
            let accent = readable(palette.accent)
            guard palette != .neutral else { return [accent, accent, accent] }
            let grid = palette.grid.map(readable)
            func distance(_ a: RGB, _ b: RGB) -> Double { abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b) }
            let second = grid.max { distance($0, accent) < distance($1, accent) } ?? accent
            let third = grid.max { min(distance($0, accent), distance($0, second)) < min(distance($1, accent), distance($1, second)) } ?? accent
            return [second, accent, third]
        }
    }

    /// Bright enough to show on black. A colour with hardly any hue becomes a plain grey, so that no hue is made up.
    private static func readable(_ c: RGB) -> RGB {
        let h = c.hsb
        var out = h.s * h.v < 0.08 ? RGB(0.8, 0.8, 0.8) : RGB(h: h.h, s: min(0.75, h.s), v: max(0.85, h.v))
        if out.luminance < minLuminance {
            let t = (minLuminance - out.luminance) / (1 - out.luminance)
            out = RGB(out.r + (1 - out.r) * t, out.g + (1 - out.g) * t, out.b + (1 - out.b) * t)
        }
        return out
    }
}

@MainActor
final class NotchGlowSettings: ObservableObject {
    static let shared = NotchGlowSettings()
    private static let onKey = "aureon.notch.glow", styleKey = "aureon.notch.glow.style"
    private static let strengthKey = "aureon.notch.glow.strength", colourKey = "aureon.notch.glow.colour"

    @Published var on = NotchController.isOn(UserDefaults.standard.object(forKey: NotchGlowSettings.onKey)) {
        didSet { UserDefaults.standard.set(on, forKey: Self.onKey) }
    }
    @Published var style = NotchGlowMath.stored(UserDefaults.standard.object(forKey: NotchGlowSettings.styleKey), or: NotchGlowStyle.edge) {
        didSet { UserDefaults.standard.set(style.rawValue, forKey: Self.styleKey) }
    }
    @Published var strength = NotchGlowMath.stored(UserDefaults.standard.object(forKey: NotchGlowSettings.strengthKey), or: NotchGlowStrength.medium) {
        didSet { UserDefaults.standard.set(strength.rawValue, forKey: Self.strengthKey) }
    }
    @Published var colour = NotchGlowMath.stored(UserDefaults.standard.object(forKey: NotchGlowSettings.colourKey), or: NotchGlowColour.album) {
        didSet { UserDefaults.standard.set(colour.rawValue, forKey: Self.colourKey) }
    }
}

/// The light's window and what moves it.
@MainActor
final class NotchGlow {
    let panel = NotchPanel.clear()
    private let view = NotchGlowView(frame: .zero)
    private weak var model: PlayerModel?
    private var timer: Timer?
    private var drive = 0.0
    private var playing = false
    private var strength = NotchGlowStrength.medium
    private var last = 0.0

    init(model: PlayerModel) {
        self.model = model
        panel.ignoresMouseEvents = true
        panel.contentView = view
    }

    func update(open: Bool) {
        guard let model else { return }
        let s = NotchGlowSettings.shared
        playing = model.isActive && model.status.state == .playing
        strength = s.strength
        // DSD sent as PCM gives the analyser nothing it can read; Low Power Mode is asking for less work
        let steady = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled || model.status.info?.isDoP == true
        model.notchGlowListens = playing && !steady
        if steady { drive = playing ? 0.6 : 0; stopTimer() }
        else if playing || drive > 0.01 { startTimer() }
        else { drive = 0; stopTimer() }
        view.show(style: s.style, colours: NotchGlowMath.stops(s.colour, palette: model.hero.palette), rest: 0.24 * s.strength.gain, dim: open ? 0.5 : 1)
        view.level = NotchGlowMath.opacity(drive: drive, strength: strength)
        follow()
    }

    /// The song line's end.
    func follow() {
        guard let model else { return }
        let live = model.status.sourceInfo?.isLive == true
        view.fraction = NotchGlowMath.songFraction(position: model.scrub ?? model.progress.position, duration: live ? 0 : model.progress.duration)
    }

    func remove() {
        stopTimer()
        model?.notchGlowListens = false
        panel.orderOut(nil); panel.contentView = nil
    }

    private func startTimer() {
        guard timer == nil else { return }
        last = ProcessInfo.processInfo.systemUptime
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() { timer?.invalidate(); timer = nil }

    /// Low-band energy (0…1) from the analyser's bars (dB, low frequencies first): the loudest of the lowest bands, from −60 to −18 dB.
    private static func lowEnergy(bars: [Float]) -> Float {
        guard !bars.isEmpty else { return 0 }
        let low = bars.prefix(max(1, bars.count / 8))
        let db = low.max() ?? -120
        return min(1, max(0, (db + 60) / 42))
    }

    private func tick() {
        guard let model else { stopTimer(); return }
        // a locked or sleeping screen shows nothing
        guard panel.occlusionState.contains(.visible) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let target = playing ? 0.45 + 0.55 * Double(Self.lowEnergy(bars: model.player.analysis.frame().bars)) : 0
        drive = NotchGlowMath.ease(drive, toward: target, dt: now - last)
        last = now
        if !playing && drive <= 0.01 { drive = 0; stopTimer() }
        view.level = NotchGlowMath.opacity(drive: drive, strength: strength)
    }
}

/// Layers only, with their origin at the bottom left.
private final class NotchGlowView: NSView {
    private let box = CALayer()
    private let fade = CAGradientLayer()          // the ends go out towards the top
    private let rest = CAShapeLayer()             // the part of the song still to come
    private let light = CAGradientLayer()
    private let shape = CAShapeLayer()            // what the gradient shows through
    private var style = NotchGlowStyle.edge
    private var colours: [RGB] = []
    private var layers: [CALayer] { [box, fade, rest, light, shape] }

    var level = 0.0 { didSet { quietly { light.opacity = Float(level) } } }
    var fraction = 1.0 { didSet { quietly { shape.strokeEnd = style == .songLine ? CGFloat(fraction) : 1 } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for s in [rest, shape] { s.fillColor = nil; s.lineWidth = 1.5; s.lineCap = .round }
        shape.shadowColor = NSColor.white.cgColor
        shape.shadowOffset = .zero
        shape.shadowOpacity = 1
        fade.colors = [NSColor.clear.cgColor, NSColor.white.cgColor]
        light.mask = shape
        box.addSublayer(rest)
        box.addSublayer(light)
        box.mask = fade
        layer?.addSublayer(box)
    }
    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); redraw() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); rescale() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); rescale() }

    private func rescale() {
        let scale = window?.backingScaleFactor ?? 2
        quietly { for l in layers { l.contentsScale = scale } }
    }

    func show(style: NotchGlowStyle, colours: [RGB], rest alpha: Double, dim: Double) {
        if style != self.style { self.style = style; redraw() }
        quietly {
            box.opacity = Float(dim)
            rest.strokeColor = NSColor(srgbRed: 0.78, green: 0.78, blue: 0.84, alpha: CGFloat(min(1, alpha))).cgColor
        }
        guard colours != self.colours else { return }
        self.colours = colours
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.6)
        light.colors = colours.map { NSColor(srgbRed: CGFloat($0.r), green: CGFloat($0.g), blue: CGFloat($0.b), alpha: 1).cgColor }
        CATransaction.commit()
    }

    private func redraw() {
        let margin = NotchGeometry.glowMargin
        let size = CGSize(width: bounds.width - 2 * margin, height: bounds.height - margin)
        guard size.width > 0, size.height > 0 else { return }
        let halo = style == .halo
        // the line lies just outside the black, which covers whatever falls inside it
        let path = outline(size, outset: halo ? 1 : 0.75)
        quietly {
            for l in layers { l.frame = bounds }
            light.startPoint = CGPoint(x: margin / bounds.width, y: 0.5)
            light.endPoint = CGPoint(x: 1 - margin / bounds.width, y: 0.5)
            fade.startPoint = CGPoint(x: 0.5, y: 1 - (halo ? 8 : 1) / bounds.height)
            fade.endPoint = CGPoint(x: 0.5, y: 1 - (halo ? size.height : 11) / bounds.height)
            rest.path = path
            rest.isHidden = style != .songLine
            shape.path = path
            // the halo is a shadow alone, with no line of its own
            shape.strokeColor = halo ? nil : NSColor.white.cgColor
            shape.shadowPath = halo ? path.copy(strokingWithWidth: 6, lineCap: .round, lineJoin: .round, miterLimit: 10) : nil
            shape.shadowRadius = halo ? 2.5 : 2.4
            shape.strokeEnd = style == .songLine ? CGFloat(fraction) : 1
        }
    }

    private func outline(_ size: CGSize, outset: CGFloat) -> CGPath {
        // the outline counts from the top, the layers from the bottom
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: NotchGeometry.glowMargin, ty: bounds.height)
        let path = CGMutablePath()
        for step in NotchGeometry.lightContour(in: size, outset: outset) {
            switch step {
            case .move(let p): path.move(to: p, transform: flip)
            case .line(let p): path.addLine(to: p, transform: flip)
            case .quad(let p, let c): path.addQuadCurve(to: p, control: c, transform: flip)
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    private func quietly(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
