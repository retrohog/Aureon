import Foundation

struct NotchTests {
    func framesFollowTheNotch() {
        let g = NotchGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), safeTop: 32, leftWidth: 663, rightWidth: 664, menuBarHeight: 37)
        expect(g.hasNotch && g.middle == 185 && g.height == 32 && g.centerX == 755.5, "\(g)")
        for s in [NotchState.closed, .announcing, .open] {
            let f = g.frame(s)
            expect(f.maxY == 982 && abs(f.midX - g.centerX) <= 1, "\(s): \(f)")
        }
        let closed = g.frame(.closed), open = g.frame(.open)
        expect(closed.height == 32 && g.bodyWidth(.closed) == 273 && closed.width < g.frame(.announcing).width, "\(closed)")
        expect(open.height == 168 && g.bodyWidth(.open) == 460 && open.width == 460 + 2 * NotchGeometry.radii(height: 168).inverse, "\(open)")
    }

    func screensWithoutANotchGetAPill() {
        let g = NotchGeometry(screen: CGRect(x: -1920, y: 200, width: 1920, height: 1080), safeTop: 0, leftWidth: nil, rightWidth: nil, menuBarHeight: 25)
        expect(!g.hasNotch && g.height == 25 && g.centerX == -960 && g.frame(.closed).maxY == 1280, "\(g)")
        expect(NotchGeometry(screen: g.screen, safeTop: 0, leftWidth: nil, rightWidth: nil, menuBarHeight: 0).height == 24)
    }

    func theOutlineStaysInItsBox() {
        for size in [CGSize(width: 285, height: 32), CGSize(width: 484, height: 168), CGSize(width: 20, height: 10)] {
            let steps = NotchGeometry.outline(in: size)
            var points: [CGPoint] = []
            for s in steps {
                switch s {
                case .move(let p), .line(let p): points.append(p)
                case .quad(let p, let c): points += [p, c]
                case .close: break
                }
            }
            expect(points.allSatisfy { $0.x >= 0 && $0.x <= size.width && $0.y >= 0 && $0.y <= size.height }, "\(size): \(points)")
            expect(steps.last == .close && steps.first == .move(.zero) && points.contains(CGPoint(x: size.width, y: 0)))
        }
    }

    func showsWhilePlayingAndShortlyAfter() {
        var n = NotchMachine()
        n.playback(song: "a", playing: false, at: 0)
        expect(n.state == .hidden && n.nextDeadline == nil, "nothing has played yet")
        n.pointer(inside: true, at: 0)
        expect(n.nextDeadline == nil, "a hidden player ignores the pointer")
        n.playback(song: "a", playing: true, at: 1)
        expect(n.state == .announcing && n.nextDeadline == 4)
        n.update(at: 4)
        expect(n.state == .closed && n.nextDeadline == nil, "no timer while it just plays")
        n.playback(song: "a", playing: false, at: 10)
        expect(n.state == .closed && n.nextDeadline == 40)
        n.update(at: 39.9); expect(n.state == .closed)
        n.update(at: 40); expect(n.state == .hidden && n.nextDeadline == nil)
        n.playback(song: "a", playing: true, at: 50)
        expect(n.state == .closed, "resuming the same song is not announced")
        n.playback(song: "b", playing: true, at: 60)
        expect(n.state == .announcing)
        n.playback(song: nil, playing: false, at: 61)
        expect(n.state == .hidden && n.nextDeadline == nil)
    }

    func opensOnHoverAndClosesAfterLeaving() {
        var n = NotchMachine()
        n.playback(song: "a", playing: true, at: 0); n.update(at: 3)
        n.pointer(inside: true, at: 5)
        n.update(at: 5.1); expect(n.state == .closed)
        n.pointer(inside: false, at: 5.11); n.update(at: 6)
        expect(n.state == .closed, "a pointer passing by does not open it")
        n.pointer(inside: true, at: 7); n.update(at: 7.12)
        expect(n.state == .open)
        n.pointer(inside: false, at: 8); n.update(at: 8.3); expect(n.state == .open && n.isLeaving)
        n.pointer(inside: true, at: 8.31); n.update(at: 9); expect(n.state == .open)
        n.pointer(inside: false, at: 9); n.update(at: 9.35); expect(n.state == .closed)
        n.click(at: 10); expect(n.state == .open)
        n.playback(song: "a", playing: false, at: 11); n.update(at: 60)
        expect(n.state == .open, "it does not vanish under the pointer")
        n.pointer(inside: false, at: 60); n.update(at: 60.35)
        expect(n.state == .hidden)
    }
}

func notchTests() -> [(String, TestFn)] {
    let t = NotchTests()
    return [("notch.frames", t.framesFollowTheNotch), ("notch.pill", t.screensWithoutANotchGetAPill), ("notch.outline", t.theOutlineStaysInItsBox),
            ("notch.visibility", t.showsWhilePlayingAndShortlyAfter), ("notch.hover", t.opensOnHoverAndClosesAfterLeaving)]
}
