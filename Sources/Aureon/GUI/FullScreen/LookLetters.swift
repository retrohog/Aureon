import SwiftUI
import AppKit
import CoreText
import QuartzCore

// Letters: the song's title filling the screen, each letter standing as tall as its own part of the music.

/// The title's outlines at size 100, made once for each title and typeface.
private struct LetterTitle {
    struct Mark { var path: Path; var width: Double }
    var rows: [[Mark]] = []
    /// The tallest letter as a share of the size; scripts without capitals stand taller than Latin ones.
    var tall = 0.72

    init() {}
    init(_ title: String) {
        let font = LetterTitle.font()
        rows = FullScreenLetters.rows(title).map { row in FullScreenLetters.units(row).map { LetterTitle.mark($0, font) } }
        for row in rows {
            for mark in row where !mark.path.isEmpty { tall = max(tall, Double(mark.path.boundingRect.maxY) / 100) }
        }
    }

    private static func font() -> NSFont {
        let plain = NSFont.systemFont(ofSize: 100, weight: .heavy)
        if TypeFace.chosen == .system { return plain }
        let traits: [NSFontDescriptor.TraitKey: Any] = [.weight: NSFont.Weight.heavy.rawValue]
        return NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: TypeFace.family, .traits: traits]), size: 100) ?? plain
    }

    /// The outline of one letter or word, baseline at zero and upwards positive.
    private static func mark(_ text: String, _ font: NSFont) -> Mark {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let shape = CGMutablePath()
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0, let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] else { continue }
            let face = used as! CTFont
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var places = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &places)
            for i in 0..<count {
                if let glyph = CTFontCreatePathForGlyph(face, glyphs[i], nil) {
                    shape.addPath(glyph, transform: CGAffineTransform(translationX: places[i].x, y: places[i].y))
                }
            }
        }
        return Mark(path: Path(shape), width: Double(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }
}

private final class LetterState {
    let sound = FullScreenSound()
    private var key = ""
    private var made = LetterTitle()

    func title(_ text: String) -> LetterTitle {
        let wanted = TypeFace.family + "|" + text
        if wanted != key { key = wanted; made = LetterTitle(text) }
        return made
    }
}

struct LookLetters: View {
    let s: FullScreenSample
    let colors: FullScreenColors
    @EnvironmentObject var m: PlayerModel
    @StateObject private var state = Box(LetterState())

    var body: some View {
        let now: Double = CACurrentMediaTime()
        let sound = state.v.sound
        sound.step(s.bands, now: now)
        let song: String = m.focusDisplay?.title ?? ""
        let title = state.v.title(song.isEmpty ? "Aureon" : song)
        let force: Double = min(1, max(0, (sound.level - 0.25) / 0.5))
        return Canvas { ctx, size in
            let ground: RGB = colors.night.mixed(with: colors.deep, 0.45)
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(ground.color))
            var g = ctx
            g.fitDesign(size)
            g.glow(720, 960, 1100, 700, colors.a, 0.12 + 0.5 * s.calm)
            draw(title, in: g, force: force)
        }
    }

    private func draw(_ title: LetterTitle, in g: GraphicsContext, force: Double) {
        guard !title.rows.isEmpty else { return }
        let high: Double = 800 / Double(title.rows.count)
        var n = 0
        for (r, row) in title.rows.enumerated() {
            let wide: Double = max(1, row.reduce(0) { $0 + $1.width })
            let size: Double = min(high * 1.06, 100 * 1340 / wide)
            let k: Double = size / 100
            let base: Double = 50 + Double(r + 1) * high - (title.rows.count == 1 ? 130 : 14)
            // a single row has the whole height, but must not leave the top of the screen
            let room: Double = min(high - 26, base - 30)
            var x: Double = (1440 - wide * k) / 2
            for (i, mark) in row.enumerated() {
                let band: Int = (n * 11) % 46
                n += 1
                let heard: Double = min(1, max(0, (s.bands[band] - 0.2) / 0.6))
                let v: Double = s.still ? 0.35 : force * heard
                let up: Double = room / (size * title.tall) * (0.58 + 0.42 * v)
                let place = CGAffineTransform(a: k, b: 0, c: 0, d: -k * up, tx: x, ty: base)
                let along: Double = Double(i) / Double(row.count)
                let tint: RGB = colors.c.mixed(with: colors.b, along).mixed(with: RGB(1, 1, 1), 0.55 * v)
                g.fill(mark.path.applying(place), with: .color(tint.color))
                x += mark.width * k
            }
        }
    }
}
