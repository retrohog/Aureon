import Foundation

// Where the notch player sits and what it is shaped like. Screen frames have their origin at the bottom left; the outline has it at the top left.

enum NotchState: Equatable { case hidden, closed, announcing, open }

/// One step of the outline.
enum NotchPathStep: Equatable {
    case move(CGPoint), line(CGPoint), quad(CGPoint, control: CGPoint), close
}

struct NotchGeometry: Equatable {
    static let side: CGFloat = 44
    static let announceSide: CGFloat = 170
    static let openWidth: CGFloat = 500
    /// Room for the open contents under the notch.
    static let openContent: CGFloat = 164
    /// The gap in the middle of the pill on a screen without a notch.
    static let pillMiddle: CGFloat = 80
    /// How far the light's window reaches past the player's on the sides and below.
    static let glowMargin: CGFloat = 16

    var screen = CGRect.zero
    var hasNotch = false
    /// The notch, or the middle of the pill.
    var middle = NotchGeometry.pillMiddle
    /// The height of the notch, or of the menu bar.
    var height: CGFloat = 24
    var centerX: CGFloat = 0

    init() {}

    /// `leftWidth` and `rightWidth` are the parts of the menu bar beside the notch.
    init(screen: CGRect, safeTop: CGFloat, leftWidth: CGFloat?, rightWidth: CGFloat?, menuBarHeight: CGFloat) {
        self.screen = screen
        centerX = screen.midX
        if safeTop > 0, let l = leftWidth, let r = rightWidth, screen.width - l - r > 0 {
            hasNotch = true
            middle = screen.width - l - r
            height = safeTop
            centerX = screen.minX + l + middle / 2
        } else {
            height = menuBarHeight > 0 ? menuBarHeight : 24          // a menu bar that hides itself leaves no height
        }
    }

    /// The width between the two inverse corners.
    func bodyWidth(_ state: NotchState) -> CGFloat {
        switch state {
        case .hidden, .closed: middle + 2 * Self.side
        case .announcing: middle + 2 * Self.announceSide
        case .open: max(Self.openWidth, middle + 2 * Self.side)
        }
    }

    /// The window is exactly as large as the shape, so a click beside it goes to what is underneath.
    func frame(_ state: NotchState) -> CGRect {
        let h = state == .open ? height + Self.openContent : height
        let w = bodyWidth(state) + 2 * Self.radii(height: h).inverse
        return CGRect(x: (centerX - w / 2).rounded(), y: screen.maxY - h, width: w, height: h)
    }

    /// Worked out from the height alone, so the corners change smoothly while the window grows.
    static func radii(height h: CGFloat) -> (inverse: CGFloat, bottom: CGFloat) {
        (min(12, max(6, h * 0.07)), min(22, max(10, h * 0.13)))
    }

    static func glowFrame(around f: CGRect) -> CGRect {
        CGRect(x: f.minX - glowMargin, y: f.minY - glowMargin, width: f.width + 2 * glowMargin, height: f.height + glowMargin)
    }

    /// The lower edge of `outline`, from the top of the left side to the top of the right, `outset` further out.
    static func lightContour(in size: CGSize, outset d: CGFloat = 0) -> [NotchPathStep] {
        let w = size.width, h = size.height
        var (i, b) = radii(height: h)
        i = max(0, min(i, w / 2, h / 2)); b = max(0, min(b, (w - 2 * i) / 2, h - i))
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        return [.move(p(i - d, i)),
                .line(p(i - d, h - b)),
                .quad(p(i + b, h + d), control: p(i - d, h + d)),
                .line(p(w - i - b, h + d)),
                .quad(p(w - i + d, h - b), control: p(w - i + d, h + d)),
                .line(p(w - i + d, i))]
    }

    static func outline(in size: CGSize) -> [NotchPathStep] {
        let w = size.width, h = size.height
        var (i, b) = radii(height: h)
        i = max(0, min(i, w / 2, h / 2)); b = max(0, min(b, (w - 2 * i) / 2, h - i))
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        return [.move(p(0, 0)),
                .quad(p(i, i), control: p(i, 0)),
                .line(p(i, h - b)),
                .quad(p(i + b, h), control: p(i, h)),
                .line(p(w - i - b, h)),
                .quad(p(w - i, h - b), control: p(w - i, h)),
                .line(p(w - i, i)),
                .quad(p(w, 0), control: p(w - i, 0)),
                .close]
    }
}
