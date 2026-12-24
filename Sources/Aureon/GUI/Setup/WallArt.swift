import CoreGraphics
import Foundation

// The covers the setup draws itself (eight simple designs, each in two colourings) and the records it looks up.

struct WallAlbum: Equatable {
    let artist: String
    let album: String
    var id: String { "online:" + artist + "|" + album }

    private init(_ artist: String, _ album: String) { self.artist = artist; self.album = album }

    static let all: [WallAlbum] = [
        WallAlbum("Miles Davis", "Kind of Blue"), WallAlbum("John Coltrane", "Blue Train"), WallAlbum("Herbie Hancock", "Maiden Voyage"),
        WallAlbum("Dave Brubeck", "Time Out"), WallAlbum("Nina Simone", "Pastel Blues"), WallAlbum("The Beatles", "Abbey Road"),
        WallAlbum("The Beatles", "Revolver"), WallAlbum("The Beach Boys", "Pet Sounds"), WallAlbum("The Velvet Underground", "The Velvet Underground & Nico"),
        WallAlbum("King Crimson", "In the Court of the Crimson King"), WallAlbum("Pink Floyd", "The Dark Side of the Moon"), WallAlbum("Pink Floyd", "Wish You Were Here"),
        WallAlbum("Carole King", "Tapestry"), WallAlbum("Marvin Gaye", "What's Going On"), WallAlbum("Stevie Wonder", "Songs in the Key of Life"),
        WallAlbum("David Bowie", "Aladdin Sane"), WallAlbum("Queen", "A Night at the Opera"), WallAlbum("Fleetwood Mac", "Rumours"),
        WallAlbum("Steely Dan", "Aja"), WallAlbum("Bob Marley", "Exodus"), WallAlbum("The Clash", "London Calling"),
        WallAlbum("Kraftwerk", "The Man-Machine"), WallAlbum("Joy Division", "Unknown Pleasures"), WallAlbum("Talking Heads", "Remain in Light"),
        WallAlbum("Michael Jackson", "Thriller"), WallAlbum("Prince", "Purple Rain"), WallAlbum("Sade", "Diamond Life"),
        WallAlbum("Kate Bush", "Hounds of Love"), WallAlbum("The Cure", "Disintegration"), WallAlbum("Portishead", "Dummy"),
        WallAlbum("Björk", "Homogenic"), WallAlbum("Radiohead", "OK Computer"), WallAlbum("Radiohead", "In Rainbows"),
        WallAlbum("Massive Attack", "Mezzanine"), WallAlbum("Daft Punk", "Discovery"), WallAlbum("Daft Punk", "Random Access Memories"),
        WallAlbum("Gorillaz", "Demon Days"), WallAlbum("Amy Winehouse", "Back to Black"), WallAlbum("Arctic Monkeys", "AM"),
        WallAlbum("Tame Impala", "Currents"), WallAlbum("Lorde", "Melodrama"),
    ]
}

enum DrawnCovers {
    private enum Design: CaseIterable { case rings, sun, waves, bars, moon, circles, hills, blocks }

    /// Ground, first colour, second colour.
    private static let colours: [[(UInt32, UInt32, UInt32)]] = [
        [(0x1B4FA8, 0xFFFFFF, 0xF6C344), (0x8A2432, 0xFFFFFF, 0xF2C4B0)],
        [(0xF2E6D0, 0xE4572E, 0x17324D), (0x17324D, 0xF6C344, 0xF2E6D0)],
        [(0xF0B429, 0x1D2B4A, 0x3D6FB0), (0x0A2F38, 0x1F8A8A, 0xE8F4F2)],
        [(0x0F4C3A, 0x9BE0AE, 0x9BE0AE), (0x2B1B3F, 0xF897E4, 0xF897E4)],
        [(0x2A1E4A, 0xF5E9C8, 0xF5E9C8), (0x101B2D, 0x9CC9F5, 0x9CC9F5)],
        [(0xEBB7C7, 0x7C2E4C, 0xEA6454), (0xEFE9DC, 0x2457A6, 0xF0A030)],
        [(0xF4A259, 0x8C3B2E, 0x3E1F2A), (0xBFE3E0, 0x2F6F68, 0x163A37)],
        [(0xC8D4DC, 0x24313A, 0xD9482B), (0x1E1E24, 0xE8E1D0, 0x3A8D7A)],
    ]

    static func all(size: Int = 300) -> [WallCover] {
        var out: [WallCover] = []
        for (d, design) in Design.allCases.enumerated() {
            for (v, c) in colours[d].enumerated() {
                if let image = draw(design, c, size: size) { out.append(WallCover(id: "drawn:\(d).\(v)", kind: .drawn, image: image)) }
            }
        }
        return out
    }

    private static func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }

    private static func draw(_ design: Design, _ c: (UInt32, UInt32, UInt32), size: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // a 100 × 100 sheet, with y running down
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: CGFloat(size) / 100, y: -CGFloat(size) / 100)
        ctx.setFillColor(color(c.0))
        ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ hex: UInt32) {
            ctx.setFillColor(color(hex))
            ctx.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ hex: UInt32, _ alpha: CGFloat = 1) {
            ctx.setFillColor(color(hex, alpha))
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        switch design {
        case .rings:
            ctx.setStrokeColor(color(c.1, 0.35))
            ctx.setLineWidth(1.2)
            for i in 1...5 {
                let r = CGFloat(i) * 11
                ctx.strokeEllipse(in: CGRect(x: 62 - r, y: 58 - r, width: r * 2, height: r * 2))
            }
            disc(62, 58, 6, c.2)
        case .sun:
            disc(50, 44, 26, c.1)
            rect(0, 62, 100, 6, c.2); rect(0, 74, 100, 5, c.2); rect(0, 85, 100, 4, c.2)
        case .waves:
            disc(70, 28, 10, c.2)
            for (i, hex) in [c.1, c.2].enumerated() {
                let y = 58 + CGFloat(i) * 16
                ctx.move(to: CGPoint(x: 0, y: y))
                ctx.addCurve(to: CGPoint(x: 50, y: y), control1: CGPoint(x: 15, y: y - 14), control2: CGPoint(x: 35, y: y + 14))
                ctx.addCurve(to: CGPoint(x: 100, y: y), control1: CGPoint(x: 65, y: y - 14), control2: CGPoint(x: 85, y: y + 14))
                ctx.addLine(to: CGPoint(x: 100, y: 100))
                ctx.addLine(to: CGPoint(x: 0, y: 100))
                ctx.closePath()
                ctx.setFillColor(color(hex))
                ctx.fillPath()
            }
        case .bars:
            for (i, h) in [CGFloat(34), 56, 44, 70, 50, 26].enumerated() { rect(14 + CGFloat(i) * 13, 86 - h, 8, h, c.1) }
        case .moon:
            disc(54, 46, 28, c.1)
            disc(68, 38, 23, c.0)
            disc(82, 24, 1.5, c.2); disc(20, 18, 1.5, c.2); disc(86, 80, 1.2, c.2); disc(16, 82, 1.5, c.2)
        case .circles:
            disc(38, 50, 26, c.1)
            disc(62, 50, 26, c.2, 0.85)
        case .hills:
            disc(30, 28, 11, c.1)
            let far: [CGPoint] = [CGPoint(x: 0, y: 78), CGPoint(x: 36, y: 42), CGPoint(x: 78, y: 100), CGPoint(x: 0, y: 100)]
            let near: [CGPoint] = [CGPoint(x: 20, y: 100), CGPoint(x: 66, y: 52), CGPoint(x: 100, y: 84), CGPoint(x: 100, y: 100)]
            for (hex, points) in [(c.1, far), (c.2, near)] {
                ctx.addLines(between: points)
                ctx.closePath()
                ctx.setFillColor(color(hex))
                ctx.fillPath()
            }
        case .blocks:
            rect(18, 18, 30, 64, c.1); rect(52, 18, 30, 30, c.2); rect(52, 52, 30, 30, c.1)
        }
        return ctx.makeImage()
    }
}
