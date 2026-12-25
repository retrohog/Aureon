import Foundation
import SwiftUI
import AppKit

nonisolated(unsafe) private var layoutKeepAlive: [AnyObject] = []

/// The Customise panel: what is saved, what the window makes of it, and that the panel and both sidebars fit beside the page.
struct LayoutTests {
    func savingAndLoading() {
        let suite = "aureon.tests.layout." + UUID().uuidString
        guard let d = UserDefaults(suiteName: suite) else { expect(false, "a suite of its own"); return }
        defer { d.removePersistentDomain(forName: suite) }
        expect(WindowLayout.load(d) == WindowLayout(), "nothing saved gives the window as designed")
        var l = WindowLayout()
        l.shownSidebar = .wide; l.shownSidebar = .hidden; l.sidebarRight = true
        l.homeOrder = [.stations, .quick]; l.homeHidden = [.mood]; l.homeCover = 1.3
        l.bar.sleep = false; l.bar.sliderWidth = 120; l.bar.timeLeft = true
        l.columns = [.cover, .artist, .time]; l.columnOrder = Arrange.drag(.time, onto: .artist, in: l.columnOrder); l.corners = .round
        l.save(d)
        expect(WindowLayout.load(d) == l, "what was saved comes back")
        expect(WindowLayout.load(d).sidebar == .wide, "the size is kept while the sidebar is hidden")
        let kept = [SavedLayout(name: "Evening", layout: l, queue: true)]
        SavedLayout.save(kept, d)
        expect(SavedLayout.load(d) == kept, "named layouts come back")
    }

    func tolerantDecoding() {
        let json = #"{"sidebar":"floating","sidebarRight":true,"homeOrder":["stations","hologram","stations","quick"],"homeCover":9,"bar":{"sleep":false,"sliderWidth":2},"columns":["artist","smell"],"columnOrder":["time"],"corners":7}"#
        guard let l = try? JSONDecoder().decode(WindowLayout.self, from: Data(json.utf8)) else { expect(false, "it still loads"); return }
        expect(l.sidebar == .icons && l.sidebarRight && l.corners == .soft, "unknown choices take their default, the rest is kept")
        expect(l.homeOrder == [.stations, .quick], "unknown and repeated sections are left out: \(l.homeOrder)")
        expect(l.homeCover == WindowLayout.homeCoverRange.upperBound && l.bar.sliderWidth == BarOptions.sliderRange.lowerBound && !l.bar.sleep && l.bar.lyrics, "numbers stay in range")
        expect(l.columns == [.artist] && l.columnOrder.first == .time && Set(l.columnOrder) == Set(SongColumn.allCases) && l.columnOrder.count == SongColumn.allCases.count, "every column is still in the list")
    }

    func theHomeSectionsFollowTheChoice() {
        var l = WindowLayout()
        let mix = ["mood", "new", "library"]
        expect(l.homeSections(mix: mix) == [.quick, .mood, .new, .library, .stations], "untouched, the shelves keep the order of the mix")
        l.homeHidden = [.new]
        expect(l.homeSections(mix: mix) == [.quick, .mood, .library, .stations], "a hidden one is left out")
        l.homeOrder = [.stations, .library]
        expect(l.homeSections(mix: mix) == [.stations, .library, .quick, .mood], "chosen first, the rest after: \(l.homeSections(mix: mix))")
        expect(Set(l.homeList) == Set(HomeSection.allCases) && l.homeList.count == HomeSection.allCases.count, "the panel lists them all")
        let a = [1, 2, 3, 4]
        expect(Arrange.drag(1, onto: 3, in: a) == [2, 3, 1, 4] && Arrange.drag(4, onto: 2, in: a) == [1, 4, 2, 3] && Arrange.drag(2, onto: 2, in: a) == a && Arrange.drag(9, onto: 1, in: a) == a, "dragging takes the place")
    }

    func columnsAndSidebarFitTheRoom() {
        expect(SongColumn.fitting(SongColumn.standard, width: 700) == SongColumn.standard, "the usual ones fit the usual window")
        for w in stride(from: 1400.0, through: 200.0, by: -20) {
            let c = SongColumn.fitting(SongColumn.allCases, width: CGFloat(w))
            expect(c.contains(.time), "\(w): the time stays")
            let fixed = c.reduce(CGFloat(0)) { $0 + ($1.width ?? 0) } + 50 + 12 * CGFloat(c.count + 1)
            if w >= 300 { expect(fixed + SongColumn.flexibleMinimum <= CGFloat(w), "\(w): the title has room beside \(c.map(\.rawValue))") }
        }
        var l = WindowLayout(); l.shownSidebar = .wide
        expect(l.fittedSidebar(window: 1280, panel: 0) == .wide && l.fittedSidebar(window: 1280, panel: 348) == .wide && l.fittedSidebar(window: 1000, panel: 348) == .icons, "a wide sidebar gives way to the page")
        l.shownSidebar = .hidden
        expect(l.fittedSidebar(window: 2000, panel: 0) == .hidden, "hidden stays hidden")
    }

    @MainActor func theBarMakesRoomForWhatWasChosen() {
        var o = BarOptions(); o.sliderWidth = 180
        for w in stride(from: 2000.0, through: 860.0, by: -10) {
            let p = PlayerBar.plan(width: CGFloat(w), o), side = PlayerBar.sideWidth(window: CGFloat(w), times: p.times)
            expect(max(PlayerBar.leftWidth(p, o), PlayerBar.rightWidth(p, o)) <= side, "\(w): a long slider still fits: \(p)")
        }
        o.lyrics = false; o.queue = false; o.output = false; o.sleep = false; o.quality = false; o.slider = false
        expect(PlayerBar.rightWidth(PlayerBar.Plan(), o) == TransportMetrics.bar.hit, "the volume button is always there")
    }

    func undoGoesBackOneChangeAtATime() {
        var h = CustomiseHistory()
        func moment(_ width: Double) -> CustomiseHistory.Moment {
            var l = WindowLayout(); l.bar.sliderWidth = width
            return .init(layout: l, look: LookSettings(), family: "graphite", appearance: .dark)
        }
        h.note(moment(70))
        expect(h.past.isEmpty, "nothing is kept before the panel opens")
        let t = Date()
        h.begin(moment(88))
        for i in 0..<20 { h.note(moment(90 + Double(i)), at: t.addingTimeInterval(Double(i) * 0.05)) }
        h.note(moment(150), at: t.addingTimeInterval(5))
        expect(h.past.count == 2, "a drag is one change: \(h.past.count)")
        expect(h.undo() == moment(109) && h.undo() == moment(88) && h.undo() == nil, "back to where it started")
    }

    /// In a real window: every sidebar on both sides, with and without the panel, keeps the page, the bar and the panel inside the window and apart.
    @MainActor func theWindowHoldsEveryArrangement() {
        guard !NSScreen.screens.isEmpty else { return }
        let m = PlayerModel(), stage = StageModel()
        layoutKeepAlive.append(m); layoutKeepAlive.append(stage)
        m.pageTransitions = .none; m.tab = .home
        LayoutProbe.enabled = true
        defer { LayoutProbe.enabled = false; m.closeCustomise(); m.layout = WindowLayout() }
        for width in [860.0, 1280.0] {
            let size = CGSize(width: width, height: 640), window = CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1)
            for side in SidebarSize.allCases { for right in [false, true] { for panel in [false, true] {
                m.layout.shownSidebar = side; m.layout.sidebarRight = right
                if panel != m.customising { m.toggleCustomise() }
                let probe = LayoutProbe.begin()
                let host = NSHostingView(rootView: AnyView(ContentView(stage: stage).environmentObject(m).environment(\.probeToken, probe).frame(width: size.width, height: size.height).preferredColorScheme(.dark)))
                host.frame = NSRect(origin: .zero, size: size)
                let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                win.contentView = host; win.setFrameOrigin(NSPoint(x: -9000, y: -9000)); win.orderFrontRegardless()
                defer { win.orderOut(nil); win.contentView = nil }
                let end = Date().addingTimeInterval(0.5)
                while Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded() }
                let what = "\(Int(width)) wide, \(side.rawValue) \(right ? "right" : "left")\(panel ? " with the panel" : "")", f = LayoutProbe.frames
                guard let page = f["main.panel"] else { expect(false, "\(what): the page is there"); continue }
                expect(window.contains(page) && page.width >= 300, "\(what): the page has room: \(page)")
                expect((f["customise.panel"] != nil) == panel, "\(what): the panel shows when it is open")
                if let p = f["customise.panel"] { expect(window.contains(p) && !p.insetBy(dx: 1, dy: 1).intersects(page), "\(what): the panel is beside the page: \(p) \(page)") }
                if let e = f["rail.edit"] {
                    expect(side != .hidden && window.contains(e) && (right ? e.minX >= page.maxX - 1 : e.maxX <= page.minX + 1), "\(what): the sidebar is on its side: \(e) \(page)")
                } else { expect(side == .hidden, "\(what): the sidebar is there") }
                expect(f["volume"] != nil || f["mute"] != nil, "\(what): the volume is in the bar")
                for key in ["top.sidebar", "top.customise", "top.settings"] { expect(f[key].map { window.contains($0) } ?? false, "\(what): \(key) is in the bar") }
            } } }
        }
    }
}

func layoutTests() -> [(String, TestFn)] {
    let t = LayoutTests()
    return [("layout.saving", t.savingAndLoading), ("layout.decoding", t.tolerantDecoding), ("layout.home", t.theHomeSectionsFollowTheChoice), ("layout.fitting", t.columnsAndSidebarFitTheRoom),
            ("layout.bar", { MainActor.assumeIsolated { t.theBarMakesRoomForWhatWasChosen() } }), ("layout.undo", t.undoGoesBackOneChangeAtATime),
            ("layout.window", { MainActor.assumeIsolated { t.theWindowHoldsEveryArrangement() } })]
}
