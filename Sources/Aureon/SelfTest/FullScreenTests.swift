import Foundation

struct FullScreenTests {
    func startsByItselfOnlyWhenNothingIsInTheWay() {
        var ready = FullScreenIdle()
        ready.minutes = 2; ready.idle = 121; ready.playing = true
        expect(ready.mayStart, "idle long enough with music playing")
        let blocked: [(String, (inout FullScreenIdle) -> Void)] = [
            ("off", { $0.minutes = 0 }), ("not idle yet", { $0.idle = 119 }), ("just closed", { $0.sinceClosed = 30 }), ("not playing", { $0.playing = false }),
            ("locked", { $0.locked = true }), ("DJ mode", { $0.dj = true }), ("a page that needs input", { $0.needsInput = true }), ("a film or a call", { $0.displayHeld = true })
        ]
        for (why, change) in blocked {
            var s = ready; change(&s)
            expect(!s.mayStart, why)
        }
    }

    func onlyOtherAppsKeepItAway() {
        let film = "PreventUserIdleDisplaySleep"
        expect(FullScreenRules.othersKeepDisplayAwake([(pid: 7, type: film, level: 255)], own: 1))
        expect(FullScreenRules.othersKeepDisplayAwake([(pid: 7, type: "NoDisplaySleepAssertion", level: 255)], own: 1))
        expect(!FullScreenRules.othersKeepDisplayAwake([(pid: 1, type: film, level: 255), (pid: 7, type: film, level: 0), (pid: 8, type: "PreventUserIdleSystemSleep", level: 255)], own: 1))
    }

    func changingLooksVisitsEveryOne() {
        var seen: [FullScreenLook] = [.lights]
        for _ in 1..<FullScreenLook.allCases.count {
            let next = FullScreenRules.next(after: seen.last!)
            expect(next != seen.last!, "never the same again")
            seen.append(next)
        }
        expect(Set(seen) == Set(FullScreenLook.allCases) && FullScreenRules.next(after: seen.last!) == .lights, "\(seen)")
        expect(FullScreenRules.next(after: .lights, by: -1) == FullScreenLook.allCases.last!)
    }

    func theSpectrumBecomesFortyEightBands() {
        var bars = [Float](repeating: -120, count: 192)
        expect(FullScreenRules.bands(bars) == [Double](repeating: 0, count: 48), "silence")
        bars[5] = -12
        let one = FullScreenRules.bands(bars)
        expect(one.count == 48 && one[1] == 1 && one[0] == 0 && one[2] == 0, "\(one.prefix(4))")
        expect(FullScreenRules.bands([Float](repeating: 0, count: 192)).allSatisfy { $0 == 1 })
        expect(FullScreenRules.ease(0, toward: 1, dt: 1, rise: 0.1, fall: 1) > 0.99 && FullScreenRules.ease(1, toward: 0, dt: 0.1, rise: 0.1, fall: 1) > 0.9, "quick to rise, slow to fall")
    }

    func whatIsRememberedHasDefaults() {
        expect(FullScreenPrefs.look(nil) == .lights && FullScreenPrefs.look("ridges of old") == .lights && FullScreenPrefs.look("needles") == .needles)
        expect(FullScreenPrefs.idle(nil) == 0 && FullScreenPrefs.idle(3) == 0 && FullScreenPrefs.idle(10) == 10)
        expect(FullScreenPrefs.name(nil) && !FullScreenPrefs.rotate(nil))
    }

    func theNeedleFollowsTheDial() {
        expect(abs(FullScreenRules.needleAngle(-20) + 0.63) < 1e-9 && abs(FullScreenRules.needleAngle(3) - 0.63) < 1e-9)
        expect(abs(FullScreenRules.needleAngle(0) - 0.52 * 0.63) < 1e-9, "\(FullScreenRules.needleAngle(0))")
        expect(FullScreenRules.needleAngle(-120) == FullScreenRules.needleAngle(-20) && FullScreenRules.needlePlace(20) == 1.03, "held at the ends")
    }

    func bigWordsFallBackToTheSongName() {
        func content(_ l: Lyrics?, _ t: Double) -> FullScreenWords.Content { FullScreenWords.content(l, time: t, title: "Song", artist: "Band") }
        let lines = [LyricLine(id: 0, time: 10, text: "first"), LyricLine(id: 1, time: 20, text: "")]
        let timed = Lyrics(lines: lines, synced: true, origin: .sidecar, source: "a.lrc")
        let plain = Lyrics(lines: lines, synced: false, origin: .embedded, source: "tags")
        expect(content(nil, 15) == .title("Song", artist: "Band") && content(plain, 15) == .title("Song", artist: "Band"))
        expect(content(timed, 5) == .title("Song", artist: "Band") && content(timed, 15) == .line("first") && content(timed, 25) == .nothing)
        expect(FullScreenWords.content(nil, time: 0, title: "", artist: "") == .nothing)
    }

    func longLinesBreakIntoAtMostFourRows() {
        let width: (String) -> Double = { Double($0.count) * 55 }
        let short = FullScreenWords.fit("Slow down", width: width)
        expect(short.size > 200 && short.rows.joined(separator: " ") == "Slow down", "\(short)")
        let long = String(repeating: "every window on our street is singing back ", count: 6)
        let fitted = FullScreenWords.fit(long, width: width)
        expect(fitted.rows.count == 4 && fitted.rows.joined(separator: " ") == long.trimmingCharacters(in: .whitespaces), "\(fitted)")
        expect(fitted.rows.allSatisfy { width($0) * fitted.size / 100 <= FullScreenWords.box.width + 0.001 }, "every row fits")
    }

    func theWallNeverRepeatsNearby() {
        for count in 6...40 {
            let rows = FullScreenWall.rows(count)
            expect(rows >= 1 && rows <= 4, "\(count): \(rows) rows")
            for row in 0..<rows {
                for col in -50..<50 {
                    let here = FullScreenWall.cover(col: col, row: row, count: count)
                    for dr in -3...3 where row + dr >= 0 && row + dr < rows {
                        for dc in -3...3 where dr != 0 || dc != 0 {
                            expect(FullScreenWall.cover(col: col + dc, row: row + dr, count: count) != here, "\(count) covers: \(col),\(row) and \(dc),\(dr) away")
                        }
                    }
                }
            }
        }
    }

    func thePlayingAlbumIsNotATile() {
        for total in 7...41 {
            let albums = (0..<total).map { "album \($0)" }
            for playing in albums {
                let wall = FullScreenWall.tiles(albums, playing: playing)
                expect(wall.count == total - 1 && !wall.contains { albums[$0] == playing }, "\(total), \(playing)")
                expect(Set(wall).count == wall.count, "all different")
            }
            expect(FullScreenWall.tiles(albums, playing: "elsewhere") == Array(0..<total - 1))
        }
        for total in 0...6 { expect(FullScreenWall.tiles((0..<total).map { "\($0)" }, playing: "0").isEmpty, "\(total) albums make no wall") }
    }

    func ridgesStandUpWithTheMusic() {
        expect(FullScreenRidges.force(0.2) == 0 && FullScreenRidges.force(1) == 1)
        let quiet = FullScreenRidges.points(3, level: 0.25, low: 0.2, mid: 0.2, high: 0.2)
        let loud = FullScreenRidges.points(3, level: 1, low: 0.8, mid: 0.8, high: 0.8)
        expect(quiet.count == 161 && quiet.max()! < 0.12, "quiet land is almost flat: \(quiet.max()!)")
        expect(loud.max()! > 0.5, "loud land rises: \(loud.max()!)")
    }

    func theLandRemembersOnlyWhatShows() {
        let sound = FullScreenSound(), land = FullScreenRidges()
        var most = 0
        for i in 0..<20_000 {
            let t = Double(i) * 0.05
            sound.step([Double](repeating: i % 200 < 100 ? 0.8 : 0.1, count: 48), now: t)
            land.step(sound, time: t, still: false)
            most = max(most, land.records.count)
        }
        expect(most <= FullScreenRidges.kept && land.distance > 100, "\(most)")
        let before = land.distance
        land.step(sound, time: 1_000_000, still: false)
        expect(land.distance - before < 0.2, "a long gap is one short step")
    }

    func theBarStaysWhileItIsInUse() {
        expect(FullScreenRules.barShows(now: 12, lastMove: 10, hovering: false, focused: false) && !FullScreenRules.barShows(now: 13.1, lastMove: 10, hovering: false, focused: false))
        expect(FullScreenRules.barShows(now: 99, lastMove: 10, hovering: true, focused: false) && FullScreenRules.barShows(now: 99, lastMove: 10, hovering: false, focused: true))
        expect(!FullScreenRules.moved(from: .zero, to: CGPoint(x: 2, y: 2)) && FullScreenRules.moved(from: .zero, to: CGPoint(x: 5, y: 0)))
    }
}
