import Foundation
import SwiftUI
import AppKit

nonisolated(unsafe) private var shelfKeepAlive: [AnyObject] = []

/// The Albums shelf: its colours, where a letter begins, what is saved, and that the open record fits.
struct ShelfTests {
    func everyTintIsReadable() {
        var seed: UInt64 = 11
        func next() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        func colour() -> RGB { RGB(next(), next(), next()) }
        let grey = { (v: Double) in RGB(v, v, v) }
        var tints = (0..<500).map { _ in ShelfTint(main: colour(), second: colour(), mean: colour()) }
        tints += [0, 0.5, 1].map { ShelfTint(main: grey($0), second: grey($0), mean: grey($0)) }
        tints.append(.fallback("Untitled"))
        tints.append(.make(from: ImageTools.cgImage(PerfData.cover(3, size: 400), maxPixel: 384)!))
        let white = RGB(1, 1, 1)
        for t in tints {
            expect(WCAG.contrast(t.spineInk, t.spine) >= 4.3, "the name on the spine: \(t)")
            expect(WCAG.contrast(white, t.ground) >= 7, "titles on the card: \(t)")
            expect(WCAG.contrast(t.quiet, t.ground) >= 4.5 && WCAG.contrast(t.accent, t.ground) >= 4.5, "small text and the playing song: \(t)")
            expect(WCAG.contrast(t.onAccent, t.accent) >= 4.3, "the Play button: \(t)")
        }
    }

    func lettersFindTheirPlace() {
        let lib = try! LibraryStore()
        let names = ["Ágætis byrjun", "Abbey Road", "Blue Train", "blonde", "Currents", "1999", "Zooropa", "Mezzanine"]
        lib.upsert(names.enumerated().map { i, name in
            var x = PerfData.item(album: i, track: 1); x.tags.album = name
            x.tags.credits = [Credit(role: .artist, name: names[names.count - 1 - i]), Credit(role: .albumArtist, name: names[names.count - 1 - i])]
            return x
        })
        for sort in [AlbumSortKey.title, .artist] {
            for ascending in [true, false] {
                let q = AlbumQuery(sort: sort, ascending: ascending)
                let shown = lib.releasePage(q, offset: 0, limit: 100).map { ShelfMath.letter(sort == .title ? $0.title : $0.artistNames.first ?? "") }
                expect(shown.count == names.count, "\(shown)")
                for c in "ABCMZ" {
                    expect(lib.releaseOffset(q, letter: c) == shown.firstIndex(of: c), "\(sort), ascending \(ascending): \(c) in \(shown) is at \(lib.releaseOffset(q, letter: c))")
                }
            }
        }
        expect(ShelfMath.letter("Ágætis") == "A" && ShelfMath.letter("1999") == "#" && ShelfMath.letter("") == "#")
    }

    /// Options saved by 0.6 have no word about the shelf and must still load.
    func optionsFromOlderVersionsLoad() {
        let old = #"{"sort":"title","ascending":false,"quality":"all","list":true,"size":0.5,"letters":true}"#
        let o = try? JSONDecoder().decode(ViewOptions.self, from: Data(old.utf8))
        expect(o?.list == true && o?.ascending == false && o?.shelf == nil, "\(String(describing: o))")
        var new = ViewOptions(); new.shelf = true
        expect((try? JSONDecoder().decode(ViewOptions.self, from: JSONEncoder().encode(new))) == new)
    }

    func theOpenRecordFits() {
        for w in stride(from: CGFloat(640), through: 2600, by: 70) {
            for h in stride(from: CGFloat(480), through: 1500, by: 60) {
                let side = ShelfMath.side(width: w, height: h)
                expect(side >= 240 && side <= 640 && side + ShelfMath.card + 2 * ShelfMath.spine <= max(w, 630), "\(w) × \(h): \(side)")
            }
        }
    }

    @MainActor func pullingARecordOut() {
        guard !NSScreen.screens.isEmpty else { return }
        setenv("AUREON_NULLSINK", "1", 1)
        let store = try! LibraryStore()
        store.upsert(PerfData.items(albums: 120))
        let m = PlayerModel(), pager = AlbumPager(), shelf = ShelfModel()
        [m, pager, shelf].forEach { shelfKeepAlive.append($0) }
        pager.store = store
        LayoutProbe.enabled = true
        defer { LayoutProbe.enabled = false }
        let probe = LayoutProbe.begin(), size = CGSize(width: 1000, height: 560), side: CGFloat = 400
        let view = ShelfAlbums(pager: pager, shelf: shelf, query: AlbumQuery(), side: side, openPage: { _ in }).padding(.horizontal, 28).frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: AnyView(view.environmentObject(m).environmentObject(m.albumArt).environmentObject(m.collections).environment(\.probeToken, probe)))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host; win.setFrameOrigin(NSPoint(x: -9000, y: -9000)); win.orderFront(nil)
        defer { win.orderOut(nil); win.contentView = nil }
        expect(spinMain { shelf.album != nil && LayoutProbe.frames["shelf.record"] != nil }, "the first record is out at the start")
        expect(shelf.open == 0 && shelf.album?.id == pager.peek(0)?.id)
        if let r = LayoutProbe.frames["shelf.record"] { expect(abs(r.width - side - ShelfMath.card) < 1 && abs(r.height - side) < 1, "cover and card: \(r)") }
        if let s = LayoutProbe.frames["shelf"] { expect(abs(s.width - size.width) < 1, "the shelf runs from edge to edge: \(s)") }
        shelf.pull(6, pager.peek(6))
        expect(spinMain { LayoutProbe.frames["shelf.record"].map { abs($0.midX - size.width / 2) < 2 } ?? false }, "a pulled record moves to the middle: \(String(describing: LayoutProbe.frames["shelf.record"]))")
        shelf.reset(for: AlbumQuery(sort: .year))
        expect(shelf.open == 0 && shelf.album == nil, "another order starts at the beginning")
    }
}

func shelfTests() -> [(String, TestFn)] {
    let t = ShelfTests()
    return [("shelf.tints", { MainActor.assumeIsolated { t.everyTintIsReadable() } }), ("shelf.letters", t.lettersFindTheirPlace), ("shelf.options", t.optionsFromOlderVersionsLoad),
            ("shelf.sizes", t.theOpenRecordFits), ("shelf.pull", { MainActor.assumeIsolated { t.pullingARecordOut() } })]
}
