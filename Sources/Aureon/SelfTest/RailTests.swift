import Foundation
import SwiftUI
import AppKit

nonisolated(unsafe) private var railKeepAlive: [AnyObject] = []

/// The side rail: what is saved, how it is edited, which entry is marked, and that a long rail still fits the smallest window.
struct RailTests {
    private func scratch(_ body: (UserDefaults) -> Void) {
        let suite = "aureon.tests.rail." + UUID().uuidString
        guard let d = UserDefaults(suiteName: suite) else { expect(false, "a suite of its own"); return }
        body(d)
        d.removePersistentDomain(forName: suite)
    }

    private var station: RadioStation {
        RadioStation(id: "user-test", name: "Test FM", url: "http://example.invalid/a.mp3", favicon: nil, country: nil, countryCode: nil, language: nil, tags: [], codec: "MP3", bitrate: 128, votes: 0, homepage: nil)
    }

    func savingAndLoading() {
        scratch { d in
            expect(RailLayout.load(d) == RailLayout(), "nothing saved gives the default")
            var rail = RailLayout()
            rail.add(.destination(.home))
            rail.add(.page(.albums))
            rail.add(.dj)
            rail.add(.settings(.midi))
            rail.add(.playlist(id: "p1", name: "Evening"))
            rail.add(.station(station))
            rail.save(d)
            expect(RailLayout.load(d) == rail, "what was saved comes back")
        }
    }

    func tolerantDecoding() {
        scratch { d in
            let json = """
            {"entries":[{"kind":"destination","ref":"Library","name":""},{"kind":"hologram","ref":"x","name":""},7,{"kind":"page","ref":"Nowhere","name":""},{"kind":"station","ref":"s","name":"no address"},{"kind":"destination","ref":"Radio","name":""},{"kind":"destination","ref":"Radio","name":""}]}
            """
            d.set(Data(json.utf8), forKey: RailLayout.key)
            expect(RailLayout.load(d).entries.map(\.ref) == ["Library", "Radio"], "broken entries are skipped one by one: \(RailLayout.load(d).entries.map(\.id))")
            d.set(Data("not json".utf8), forKey: RailLayout.key)
            expect(RailLayout.load(d) == RailLayout(), "rubbish gives the default")
        }
    }

    func editing() {
        expect(RailLayout().entries.map(\.ref) == RailDestination.rail.map(\.rawValue), "the default is the seven destinations")
        var rail = RailLayout()
        rail.add(.destination(.library))
        expect(rail.entries.count == 7, "nothing twice")
        let first = rail.entries[0].id, last = rail.entries[6].id
        rail.move(first, by: -1); rail.move(last, by: 1)
        expect(rail == RailLayout(), "the ends stay put")
        rail.move(first, by: 1)
        expect(rail.entries[1].id == first, "one step down")
        rail.move(first, to: last, after: true)
        expect(rail.entries.last?.id == first, "after another")
        rail.move(first, to: rail.entries[0].id, after: false)
        expect(rail.entries.first?.id == first, "before another")
        rail.drag(first, onto: last)
        expect(rail.entries.last?.id == first, "dragged down past the last")
        rail.remove(first); rail.remove("nothing")
        expect(rail.entries.count == 6 && !rail.contains(.destination(.library)), "removed")
        rail.reset()
        expect(rail == RailLayout(), "reset")
    }

    func missingPlaylistIsHiddenButKept() {
        var rail = RailLayout()
        rail.add(.playlist(id: "gone", name: "Old list"))
        let shown = rail.visible(playlists: [], smartPlaylists: [], gone: [])
        expect(shown.count == 7 && !shown.contains { $0.ref == "gone" }, "not shown")
        expect(rail.entries.count == 8, "still saved")
        expect(rail.visible(playlists: ["gone"], smartPlaylists: [], gone: []).count == 8, "back when the playlist is")
    }

    func theMostExactEntryIsSelected() {
        let list: [RailEntry] = [.destination(.library), .destination(.playlists), .page(.albums), .album(id: "a1", name: "One"), .playlist(id: "p1", name: "Mix")]
        var screen = RailScreen(destination: .library, tab: .songs)
        expect(RailLayout.selected(in: list, on: screen)?.id == list[0].id, "the destination")
        screen.tab = .albums
        expect(RailLayout.selected(in: list, on: screen)?.id == list[2].id, "the pinned page rather than its destination")
        screen.librarySelection = "a1"
        expect(RailLayout.selected(in: list, on: screen)?.id == list[3].id, "the pinned album rather than the page")
        let other = RailScreen(destination: .playlists, tab: .playlists, playlist: "p1")
        expect(RailLayout.selected(in: list, on: other)?.id == list[4].id, "the pinned playlist")
    }

    /// At the smallest window a long rail scrolls: the button stays, the first entries are in view and nothing is wider than the rail.
    @MainActor func aLongRailFitsTheSmallestWindow() {
        guard !NSScreen.screens.isEmpty else { return }
        let m = PlayerModel(); railKeepAlive.append(m)
        let stage = StageModel(); railKeepAlive.append(stage)
        m.pageTransitions = .none
        var rail = RailLayout()
        for t in [Tab.albums, .artists, .songs, .liked, .folders, .composers, .works] { rail.add(.page(t)) }
        m.rail = rail
        m.tab = .home
        LayoutProbe.enabled = true
        defer { LayoutProbe.enabled = false }
        let size = CGSize(width: 860, height: 540)
        let probe = LayoutProbe.begin()
        let host = NSHostingView(rootView: AnyView(ContentView(stage: stage).environmentObject(m).environment(\.probeToken, probe).frame(width: size.width, height: size.height).preferredColorScheme(.dark)))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        win.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        win.orderFrontRegardless()
        defer { win.orderOut(nil); win.contentView = nil }
        let end = Date().addingTimeInterval(1.0)
        while Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded() }
        let window = CGRect(origin: .zero, size: size)
        guard let button = LayoutProbe.frames["rail.edit"] else { expect(false, "the edit button is there"); return }
        expect(rail.entries.count == 14, "fourteen entries")
        expect(window.contains(button), "the edit button is on screen: \(button)")
        for name in ["rail.Library", "rail.Playlists"] {
            guard let r = LayoutProbe.frames[name] else { expect(false, "\(name) is there"); continue }
            expect(window.contains(r) && r.maxY <= button.minY, "\(name) is in view above the button: \(r)")
        }
        let wide = LayoutProbe.frames.filter { $0.key.hasPrefix("rail.") && ($0.value.width > Metrics.railWidth || $0.value.maxX > Metrics.railWidth + 0.5) }
        expect(wide.isEmpty, "nothing is wider than the rail: \(wide)")
    }
}

func railTests() -> [(String, TestFn)] {
    let t = RailTests()
    return [("rail.saving", t.savingAndLoading), ("rail.decoding", t.tolerantDecoding), ("rail.editing", t.editing),
            ("rail.missingPlaylist", t.missingPlaylistIsHiddenButKept), ("rail.selection", t.theMostExactEntryIsSelected),
            ("rail.smallWindow", { MainActor.assumeIsolated { t.aLongRailFitsTheSmallestWindow() } })]
}
