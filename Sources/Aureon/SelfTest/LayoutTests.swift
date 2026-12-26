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
        expect(l.sidebar == .wide && l.sidebarRight && l.corners == .soft, "unknown choices take their default, the rest is kept")
        expect(l.homeOrder == [.stations, .quick], "unknown and repeated sections are left out: \(l.homeOrder)")
        expect(l.homeCover == WindowLayout.homeCoverRange.upperBound && l.bar.sliderWidth == BarOptions.sliderRange.lowerBound && !l.bar.sleep && l.bar.lyrics, "numbers stay in range")
        expect(l.columns == [.artist] && l.columnOrder.first == .time && Set(l.columnOrder) == Set(SongColumn.allCases) && l.columnOrder.count == SongColumn.allCases.count, "every column is still in the list")
    }

    func thePlayerBarShapeFollowsTheChoice() {
        for t in Theme.all {
            var o = BarOptions()
            let own: PlayerBar.Shape = t.hasFrontPanel ? .frontPanel : t.hasCapsuleBar ? .capsule : .simple
            expect(PlayerBar.shape(t, o) == own, "\(t.id): Standard is the theme's own bar")
            o.style = .simple
            expect(PlayerBar.shape(t, o) == .simple, "\(t.id): Simple is the plain bar")
            o.style = .hiFi
            expect(PlayerBar.shape(t, o) == .frontPanel, "\(t.id): Hi-fi is the front panel")
            let ink = ReceiverBar.ink(t)
            expect(WCAG.contrast(ink.inkRGB, ink.fillRGB) >= 4.5 && WCAG.contrast(ink.softRGB, ink.fillRGB) >= 4.5, "\(t.id): the panel's text reads")
        }
    }

    func anOlderBarRecordKeepsTheStandardBar() {
        func bar(_ json: String) -> BarOptions? { try? JSONDecoder().decode(BarOptions.self, from: Data(json.utf8)) }
        expect(bar(#"{"sleep":false}"#)?.style == .standard && bar(#"{"style":"neon"}"#)?.style == .standard, "nothing saved or unknown is Standard")
        expect(bar(#"{"style":"hiFi"}"#)?.style == .hiFi, "a saved choice comes back")
        expect(bar(#"{"sleep":false}"#)?.fullScreen == true && bar(#"{"fullScreen":false}"#)?.fullScreen == false, "full screen is on until put away")
        var l = WindowLayout(); l.bar.style = .hiFi
        expect(LayoutPreset.allCases.allSatisfy { $0.applied(to: l).bar.style == .hiFi }, "a preset leaves the choice of bar alone")
    }

    @MainActor func undoAndResetRebuildOnce() {
        let m = PlayerModel()
        layoutKeepAlive.append(m)
        defer { m.closeCustomise(); m.layout = WindowLayout(); m.look = LookSettings() }
        m.toggleCustomise()
        m.layout.corners = .round; m.look.density = .comfortable
        var before = m.lookRevision
        m.undoCustomise()
        expect(m.lookRevision == before + 1, "undo of two things rebuilds once: \(m.lookRevision - before)")
        m.layout.corners = .sharp; m.look.density = .comfortable
        before = m.lookRevision
        m.resetCustomise(.look)
        expect(m.lookRevision == before + 1, "reset rebuilds once: \(m.lookRevision - before)")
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
        expect(l.fittedSidebar(window: 1280, panel: 0) == .wide && l.fittedSidebar(window: 1280, panel: 348) == .wide && l.fittedSidebar(window: 1080, panel: 348) == .wide && l.fittedSidebar(window: 1000, panel: 348) == .icons, "a wide sidebar gives way to the page")
        l.shownSidebar = .hidden
        expect(l.fittedSidebar(window: 2000, panel: 0) == .hidden, "hidden stays hidden")
    }

    @MainActor func theBarMakesRoomForWhatWasChosen() {
        var long = BarOptions(), knob = BarOptions()
        long.sliderWidth = 180; knob.volume = .knob
        for o in [long, knob] { for w in stride(from: 2000.0, through: 860.0, by: -10) {
            let p = PlayerBar.plan(width: CGFloat(w), o), side = PlayerBar.sideWidth(window: CGFloat(w), times: p.times)
            expect(max(PlayerBar.leftWidth(p, o), PlayerBar.rightWidth(p, o)) <= side, "\(w): the \(o.volume.rawValue) still fits: \(p)")
        } }
        var o = BarOptions()
        o.lyrics = false; o.queue = false; o.output = false; o.sleep = false; o.quality = false; o.fullScreen = false; o.volume = .button
        expect(PlayerBar.rightWidth(PlayerBar.Plan(), o) == TransportMetrics.bar.hit, "the volume button is always there")
    }

    func theKnobTurnsWithThePointer() {
        expect(KnobMath.angle(for: 0) == -135 && KnobMath.angle(for: 0.5) == 0 && KnobMath.angle(for: 1) == 135, "three quarters of a turn, half is upright")
        let top = KnobMath.angle(at: CGPoint(x: 50, y: 5), size: 100), right = KnobMath.angle(at: CGPoint(x: 95, y: 50), size: 100)
        expect(abs((top ?? 99) - 0) < 0.001 && abs((right ?? 99) - 90) < 0.001, "angles run clockwise from the top")
        expect(KnobMath.angle(at: CGPoint(x: 52, y: 51), size: 100) == nil, "the very centre turns nothing")
        expect(abs(KnobMath.turned(0.5, from: 0, to: 27) - 0.6) < 1e-9 && abs(KnobMath.turned(0.5, from: 90, to: 63) - 0.4) < 1e-9, "a tenth of the range per 27 degrees, from wherever it is held")
        expect(abs(KnobMath.turned(0.5, from: 170, to: -170) - (0.5 + 20 / 270)) < 1e-9, "over the bottom it goes on in the same direction")
        expect(KnobMath.turned(0.99, from: 0, to: 90) == 1 && KnobMath.turned(0.01, from: 0, to: -90) == 0, "it stops at both ends")
        expect((0..<KnobMath.marks).filter { KnobMath.isLit(mark: $0, value: 0) }.isEmpty && (0..<KnobMath.marks).allSatisfy { KnobMath.isLit(mark: $0, value: 1) }, "no marks at zero, all at full")
    }

    func theDialWritesTimesThatDoNotCollide() {
        for duration in [2.0, 31, 187, 213, 600, 3700, 9000, 40_000] {
            for width in stride(from: 240.0, through: 860.0, by: 20) {
                let marks = DialScale.marks(duration: duration, width: CGFloat(width)), step = DialScale.step(duration: duration, width: CGFloat(width))
                expect(marks.first == 0 && marks.allSatisfy { $0 <= duration }, "\(duration) s: from the start to the end")
                if marks.count > 2 { expect(step / duration * width >= 53.9, "\(duration) s at \(width): room for each time, every \(step) s") }
            }
        }
        expect(DialScale.marks(duration: 0, width: 400).isEmpty && DialScale.step(duration: 213, width: 600) == 30, "nothing for silence, half minutes for a song")
    }

    func thePanelFitsTheWindow() {
        var bare = BarOptions(); bare.lyrics = false; bare.queue = false; bare.add = false; bare.output = false; bare.sleep = false; bare.fullScreen = false
        for o in [BarOptions(), bare] {
            for w in stride(from: 860.0, through: 2600.0, by: 20) {
                let p = ReceiverPlan.make(width: CGFloat(w), o)
                let used = 2 * (ReceiverPlan.wood + ReceiverPlan.margin) + ReceiverPlan.keysWidth(3) + ReceiverPlan.keysWidth(PanelKey.columns(PanelKey.right(o))) + ReceiverPlan.knobWidth
                    + 3 * ReceiverPlan.gap + p.dial + (p.meters ? ReceiverPlan.meterWidth + ReceiverPlan.gap : 0)
                expect(used <= CGFloat(w) + 0.01 && p.dial >= ReceiverPlan.dialMinimum, "\(w): \(p) uses \(used)")
            }
        }
        expect(!ReceiverPlan.make(width: 860).meters && ReceiverPlan.make(width: 1280).meters, "the meters step aside in a small window")
        expect(PanelKey.right(bare) == [.mute], "mute is always there")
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

    /// In a real window: the front panel of the Receiver theme, light and dark, with every control inside it and none over another.
    @MainActor func theFrontPanelHoldsItsControls() {
        guard !NSScreen.screens.isEmpty else { return }
        setenv("AUREON_NULLSINK", "1", 1)
        let m = PlayerModel(), stage = StageModel(), before = (family: m.themeFamily, mode: m.appearance)
        layoutKeepAlive.append(m); layoutKeepAlive.append(stage)
        let wav = tempDir("panel").appendingPathComponent("A Rather Long Title For A Song On The Dial.wav")
        _ = writeWAV(wav, rate: 8000, bits: 16, frames: 16_000) { _, _ in 0 }
        m.add(urls: [wav])
        m.pageTransitions = .none; m.tab = .home
        LayoutProbe.enabled = true
        defer { LayoutProbe.enabled = false; m.clear(); m.themeFamily = before.family; m.appearance = before.mode }
        m.themeFamily = "receiver"
        for mode in [AppearanceMode.dark, .light] { for width in [860.0, 1100.0, 1440.0] {
            m.appearance = mode
            let size = CGSize(width: width, height: 720), probe = LayoutProbe.begin()
            let host = NSHostingView(rootView: AnyView(ContentView(stage: stage).environmentObject(m).environment(\.probeToken, probe).frame(width: size.width, height: size.height)))
            host.frame = NSRect(origin: .zero, size: size)
            let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.contentView = host; win.setFrameOrigin(NSPoint(x: -9000, y: -9000)); win.orderFrontRegardless()
            defer { win.orderOut(nil); win.contentView = nil }
            let end = Date().addingTimeInterval(0.6)
            while Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded() }
            let f = LayoutProbe.frames, what = "\(Int(width)) wide, \(mode.rawValue)"
            let panel = CGRect(x: ReceiverPlan.wood, y: size.height - ReceiverPlan.height, width: size.width - 2 * ReceiverPlan.wood, height: ReceiverPlan.height).insetBy(dx: -1, dy: -1)
            var controls = ["previous", "play", "next", "shuffle", "repeat", "heart", "panel.dial", "lyricsButton", "queue", "addToPlaylist", "output.button", "sleep", "fullScreen", "mute", "volume"]
            if width > 1000 { controls.append("panel.meters") }
            for name in controls {
                guard let r = f[name] else { expect(false, "\(what): \(name) is on the panel: \(f.keys.sorted())"); continue }
                expect(panel.contains(r), "\(what): \(name) is inside the panel: \(r)")
                for other in controls where other > name { if let o = f[other] { expect(!r.insetBy(dx: 1, dy: 1).intersects(o.insetBy(dx: 1, dy: 1)), "\(what): \(name) and \(other) are apart: \(r) \(o)") } }
            }
            if let s = f["scrubber"], let d = f["panel.dial"] { expect(d.insetBy(dx: -1, dy: -1).contains(s), "\(what): the seek line is on the glass: \(s) \(d)") }
        } }
    }

    /// In a real window: the bar and the sidebar of the Paper theme, by day and by night, with every control inside the bar and none over another.
    @MainActor func thePaperWindowHoldsItsControls() {
        var long = BarOptions(); long.sliderWidth = 180
        for (name, o) in [("the usual bar", BarOptions()), ("a long slider", long)] { for w in stride(from: 1900.0, through: 812.0, by: -8) {
            let p = CapsuleBar.plan(bar: CGFloat(w), o), side = (CGFloat(w) - CapsuleBar.centreWidth(line: p.line)) / 2
            expect(CapsuleBar.lineRange.contains(p.line) && side >= CapsuleBar.trailing + PlayerBar.rightWidth(p.parts, o) && side >= CapsuleBar.leading + PlayerBar.leftWidth(p.parts, o) - PlayerBar.coverSide + CapsuleBar.disc, "\(w): \(name) fits: \(p)")
        } }
        guard !NSScreen.screens.isEmpty else { return }
        setenv("AUREON_NULLSINK", "1", 1)
        let m = PlayerModel(), stage = StageModel(), before = (family: m.themeFamily, mode: m.appearance)
        layoutKeepAlive.append(m); layoutKeepAlive.append(stage)
        let wav = tempDir("paper").appendingPathComponent("A Rather Long Title For A Song In The Capsule.wav")
        _ = writeWAV(wav, rate: 8000, bits: 16, frames: 16_000) { _, _ in 0 }
        m.add(urls: [wav])
        m.pageTransitions = .none; m.tab = .home
        LayoutProbe.enabled = true
        defer { LayoutProbe.enabled = false; m.clear(); m.showQueue = false; m.themeFamily = before.family; m.appearance = before.mode; m.layout = WindowLayout() }
        m.themeFamily = "cream"; m.layout.shownSidebar = .wide
        for mode in [AppearanceMode.dark, .light] { for (width, queue) in [(860.0, false), (1100.0, true), (1440.0, false), (1440.0, true)] {
            m.appearance = mode; m.showQueue = queue
            let size = CGSize(width: width, height: 720), window = CGRect(origin: .zero, size: size), probe = LayoutProbe.begin()
            let host = NSHostingView(rootView: AnyView(ContentView(stage: stage).environmentObject(m).environment(\.probeToken, probe).frame(width: size.width, height: size.height)))
            host.frame = NSRect(origin: .zero, size: size)
            let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.contentView = host; win.setFrameOrigin(NSPoint(x: -9000, y: -9000)); win.orderFrontRegardless()
            defer { win.orderOut(nil); win.contentView = nil }
            let end = Date().addingTimeInterval(0.6)
            while Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded() }
            let f = LayoutProbe.frames, what = "\(Int(width)) wide, \(mode.rawValue)\(queue ? ", with the queue" : "")"
            guard let bar = f["capsule"], let page = f["main.panel"] else { expect(false, "\(what): the bar and the page are there: \(f.keys.sorted())"); continue }
            expect(window.contains(bar) && abs(bar.height - CapsuleBar.height) < 1 && page.maxY <= bar.minY && page.width >= 400, "\(what): the page ends above the bar: \(page) \(bar)")
            let parts = CapsuleBar.plan(bar: bar.width).parts
            var controls = ["cover", "previous", "play", "next", "shuffle", "repeat", "heart", "scrubber", "lyricsButton", "queue", "output.button", "fullScreen", "mute"]
            if parts.volume { controls.append("volume") }
            if parts.sleep { controls.append("sleep") }
            if parts.add { controls.append("addToPlaylist") }
            for name in controls {
                guard let r = f[name] else { expect(false, "\(what): \(name) is in the bar: \(f.keys.sorted())"); continue }
                expect(bar.insetBy(dx: 2, dy: 2).contains(r), "\(what): \(name) is inside the bar: \(r) \(bar)")
                for other in controls where other > name { if let o = f[other] { expect(!r.insetBy(dx: 1, dy: 1).intersects(o.insetBy(dx: 1, dy: 1)), "\(what): \(name) and \(other) are apart: \(r) \(o)") } }
            }
            if let p = f["play"], let s = f["scrubber"] { expect(abs(p.midX - size.width / 2) < 1 && abs(s.midX - size.width / 2) < 1, "\(what): play and the line are in the middle: \(p.midX) \(s.midX)") }
            if let e = f["rail.edit"] { expect(window.contains(e) && e.maxX <= page.minX, "\(what): the sidebar is beside the page: \(e) \(page)") } else { expect(false, "\(what): the sidebar is there") }
            if queue { expect(f["queue.panel"].map { window.contains($0) && $0.minX >= page.maxX && $0.maxY <= bar.minY } ?? false, "\(what): the queue is beside the page: \(String(describing: f["queue.panel"]))") }
        } }
    }

    /// In a real window: choosing a colour, a spacing or corners rebuilds the interface, and the Customise panel must stay where it was scrolled.
    @MainActor func thePanelStaysWhereItWasScrolled() {
        guard !NSScreen.screens.isEmpty else { return }
        let m = PlayerModel(), stage = StageModel()
        layoutKeepAlive.append(m); layoutKeepAlive.append(stage)
        m.pageTransitions = .none; m.tab = .settings
        m.customiseTab = .look
        m.toggleCustomise()
        expect(m.tab == .home, "the panel opens beside Home, not beside Settings")
        LayoutProbe.enabled = true
        defer { LayoutProbe.enabled = false; m.closeCustomise(); m.layout = WindowLayout(); m.look = LookSettings(); m.customiseTab = .window }
        let size = CGSize(width: 1280, height: 640), probe = LayoutProbe.begin()
        let host = NSHostingView(rootView: AnyView(ContentView(stage: stage).environmentObject(m).environment(\.probeToken, probe).frame(width: size.width, height: size.height)))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host; win.setFrameOrigin(NSPoint(x: -9000, y: -9000)); win.orderFrontRegardless()
        defer { win.orderOut(nil); win.contentView = nil }
        func pump(_ secs: Double) {
            let end = Date().addingTimeInterval(secs)
            while Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded() }
        }
        func panelScroll() -> NSScrollView? {
            guard let p = LayoutProbe.frames["customise.panel"] else { return nil }
            var queue: [NSView] = [host]
            while !queue.isEmpty {
                let v = queue.removeFirst()
                if let s = v as? NSScrollView {
                    let r = s.convert(s.bounds, to: host)
                    if r.minX >= p.minX - 2, r.maxX <= p.maxX + 2, (s.documentView?.frame.height ?? 0) > r.height + 300 { return s }
                }
                queue.append(contentsOf: v.subviews)
            }
            return nil
        }
        pump(0.8)
        guard let s = panelScroll() else { expect(false, "the panel scrolls"); return }
        s.contentView.scroll(to: NSPoint(x: 0, y: 240)); s.reflectScrolledClipView(s.contentView)
        pump(0.4)
        let changes: [(String, () -> Void)] = [("a colour", { m.choose(family: "forest") }), ("an accent", { m.look.accentHex = "7FA6FF" }), ("the corners", { m.layout.corners = .round })]
        for (what, change) in changes {
            change(); pump(0.8)
            let y = panelScroll()?.contentView.bounds.origin.y ?? -1
            expect(abs(y - 240) < 3, "after \(what) the panel is where it was: \(y)")
        }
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
            ("layout.bar", { MainActor.assumeIsolated { t.theBarMakesRoomForWhatWasChosen() } }), ("layout.knob", t.theKnobTurnsWithThePointer), ("layout.dial", t.theDialWritesTimesThatDoNotCollide), ("layout.panel", t.thePanelFitsTheWindow),
            ("layout.paper", { MainActor.assumeIsolated { t.thePaperWindowHoldsItsControls() } }), ("layout.receiver", { MainActor.assumeIsolated { t.theFrontPanelHoldsItsControls() } }), ("layout.scroll", { MainActor.assumeIsolated { t.thePanelStaysWhereItWasScrolled() } }), ("layout.undo", t.undoGoesBackOneChangeAtATime),
            ("layout.barshape", t.thePlayerBarShapeFollowsTheChoice), ("layout.barsaved", t.anOlderBarRecordKeepsTheStandardBar), ("layout.once", { MainActor.assumeIsolated { t.undoAndResetRebuildOnce() } }),
            ("layout.window", { MainActor.assumeIsolated { t.theWindowHoldsEveryArrangement() } })]
}
