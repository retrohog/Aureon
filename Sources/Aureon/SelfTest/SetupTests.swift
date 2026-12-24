import Foundation
import AppKit

nonisolated(unsafe) private var setupKeepAlive: [AnyObject] = []

/// The first-launch setup: when it shows, what its choices do, and the covers beside it. Nothing here touches the person's own preference or the network.
struct SetupTests {
    @MainActor private func scratch(_ body: (SetupModel, UserDefaults) -> Void) {
        let suite = "aureon.tests.setup." + UUID().uuidString
        guard let d = UserDefaults(suiteName: suite) else { expect(false, "a suite of its own"); return }
        defer { d.removePersistentDomain(forName: suite) }
        body(SetupModel(defaults: d), d)
    }

    @MainActor private func player() -> PlayerModel {
        setenv("AUREON_NULLSINK", "1", 1)
        let m = PlayerModel()
        setupKeepAlive.append(m)
        return m
    }

    @MainActor func shownOnlyOnAFreshInstall() {
        expect(SetupModel.shouldShow(done: false, keys: ["AppleLocale"], libraryExists: false), "nothing of ours anywhere")
        expect(!SetupModel.shouldShow(done: true, keys: [], libraryExists: false), "the flag")
        expect(!SetupModel.shouldShow(done: false, keys: ["aureon.pulse.family"], libraryExists: false), "a saved theme means an update")
        expect(!SetupModel.shouldShow(done: false, keys: [], libraryExists: true), "a library means an update")
        SetupModel.checkAtLaunch()
        expect(!SetupModel.freshAtLaunch && SetupModel.shared.defaults == nil, "tests never read or write the real preference")
        scratch { s, d in
            s.presentIfFresh(false)
            expect(!s.shown && d.object(forKey: SetupModel.flagKey) == nil, "an update is left alone")
            s.presentIfFresh(true)
            expect(s.shown && d.bool(forKey: SetupModel.flagKey), "a fresh install is asked, and only once")
        }
    }

    @MainActor func neverAgainAndRunAgain() {
        let m = player()
        scratch { s, _ in
            s.presentIfFresh(true)
            s.close()                                   // Skip setup, or the window closing
            s.presentIfFresh(true)
            expect(!s.shown, "not again after skip or close")
            s.present()
            expect(s.shown && s.step == .look && s.wall != nil, "Run setup again")
            for _ in SetupStep.allCases { s.next(m) }
            expect(!s.shown && s.wall == nil, "Next on the last step finishes")
            s.presentIfFresh(true)
            expect(!s.shown, "not again after finishing")
        }
        expect(PaletteCatalog.all.contains { $0.action == .runSetup }, "the palette can run it")
        expect(SettingsIndex.search("run setup").contains { $0.section == .general }, "and Settings search finds it")
    }

    @MainActor func everyChoiceIsApplied() {
        let d = UserDefaults.standard
        let keys = [PlayerModel.familyKey, "aureon.appearance", "aureon.followRate"]
        let saved = keys.map { d.object(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } } }
        let m = player()
        scratch { s, _ in
            var added: [URL] = []
            s.addMusic = { url, _ in added.append(url) }
            s.present()
            m.choose(family: "forest")
            m.appearance = .light
            expect(m.theme.family == "forest" && m.theme.isLight, "theme and mode: \(m.theme.id)")
            m.look.textScale = SetupTextSize.large.scale
            expect(SetupTextSize.nearest(m.look.textScale) == .large, "text size")
            m.look.textScale = 1
            s.next(m)
            s.next(m)
            expect(added.isEmpty, "nothing is added unless chosen")
            s.back()
            s.musicChosen = true
            s.next(m)
            expect(added == [SetupModel.musicFolder].compactMap { $0 } && s.step == .output, "the Music folder, when chosen: \(added)")
            m.followRate = false
            expect(!m.followRate, "follow each track's rate")
            m.look.nowPlayingLayout = NowPlayingLayout.turntable.rawValue
            expect(NowPlayingLayout.resolve(m.look.nowPlayingLayout) == .turntable, "layout")
            let lab = RailEntry.page(.lab)
            expect(SetupRailStep.entries.allSatisfy(\.isValid) && !m.rail.contains(lab))
            m.togglePin(lab)
            expect(m.rail.contains(lab), "side rail")
            s.serverChosen = true
            s.finish(m)
            expect(m.tab == .settings && m.settingsSection == .cloud, "the server screen opens after setup")
        }
    }

    @MainActor func theWallNeverRepeatsACover() {
        let wall = CoverWallModel()
        func distinct() -> Bool { Set(wall.slots.map(\.id)).count == CoverWallModel.slotCount }
        expect(wall.slots.count == CoverWallModel.slotCount && distinct() && wall.slots.allSatisfy { $0.kind == .drawn }, "full at once, with drawn covers")
        let picture = DrawnCovers.all(size: 20)[0].image
        expect(wall.offer(wall.slots[3]) == nil && distinct(), "a cover already there is not placed again")
        for i in 0..<CoverWallModel.slotCount {
            expect(wall.offer(WallCover(id: "own:\(i)", kind: .own, image: picture)) != nil && distinct(), "own cover \(i)")
        }
        expect(wall.slots.allSatisfy { $0.kind == .own }, "enough of one's own take the whole wall")
        expect(wall.offer(WallCover(id: "online:x", kind: .online, image: picture)) == nil, "and keep it")
    }

    func theWallLooksCoversUpAndGivesUpOffline() {
        let dir = tempDir("setupwall")
        let http = StubHTTP()
        http.on("itunes.apple.com/search", "{\"resultCount\":1,\"results\":[{\"collectionName\":\"Kind of Blue\",\"artistName\":\"Miles Davis\",\"artworkUrl100\":\"https://is1-ssl.mzstatic.com/a/100x100bb.jpg\"}]}")
        http.on("mzstatic.com", [(testPNG(1200, 1200), 200)])
        let album = WallAlbum.all[0]
        let found = ArtworkFetcher(http: http, directory: dir.appendingPathComponent("on"), musicBrainzInterval: 0.01)
        let width = try? runAsync { await WallImage.online(album, fetcher: found)?.width ?? 0 }.get()
        expect(width == 300, "decoded small: \(String(describing: width))")
        final class Down: HTTPClient { func send(_ r: URLRequest) async throws -> (Data, Int) { throw URLError(.notConnectedToInternet) } }
        let none = ArtworkFetcher(http: Down(), directory: dir.appendingPathComponent("off"), musicBrainzInterval: 0.01)
        let missing = try? runAsync { await WallImage.online(album, fetcher: none) == nil }.get()
        expect(missing == true, "offline it gives up quietly")
        expect(DrawnCovers.all().count >= CoverWallModel.slotCount, "the drawn covers fill the wall without any network")
        expect(Set(WallAlbum.all.map(\.id)).count == WallAlbum.all.count && WallAlbum.all.count >= 35, "no record listed twice")
    }

    @MainActor func theWallStandsStillWithReduceMotion() {
        expect(CoverWallModel.moves(inFront: true, reduceMotion: false))
        expect(!CoverWallModel.moves(inFront: true, reduceMotion: true), "Reduce Motion")
        expect(!CoverWallModel.moves(inFront: false, reduceMotion: false), "hidden or behind")
        let wall = CoverWallModel()
        wall.update(moving: false)
        expect(!wall.moving && wall.seconds(at: Date()) == wall.seconds(at: Date().addingTimeInterval(60)), "nothing advances")
    }
}

func setupTests() -> [(String, TestFn)] {
    let t = SetupTests()
    return [("setup.fresh", { MainActor.assumeIsolated { t.shownOnlyOnAFreshInstall() } }),
            ("setup.again", { MainActor.assumeIsolated { t.neverAgainAndRunAgain() } }),
            ("setup.choices", { MainActor.assumeIsolated { t.everyChoiceIsApplied() } }),
            ("setup.wall", { MainActor.assumeIsolated { t.theWallNeverRepeatsACover() } }),
            ("setup.covers", t.theWallLooksCoversUpAndGivesUpOffline),
            ("setup.stillness", { MainActor.assumeIsolated { t.theWallStandsStillWithReduceMotion() } })]
}
