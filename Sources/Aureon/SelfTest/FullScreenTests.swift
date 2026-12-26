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
        for count in 4...40 {
            let rows = FullScreenWall.rows(count)
            expect(rows >= 2 && rows <= 4, "\(count): \(rows) rows")
            for row in 0..<rows {
                for col in -50..<50 {
                    let here = FullScreenWall.cover(col: col, row: row, count: count)
                    expect(here >= 0 && here < count)
                    expect(FullScreenWall.cover(col: col + 1, row: row, count: count) != here, "\(count) covers: side by side at \(col),\(row)")
                    if row + 1 < rows { expect(FullScreenWall.cover(col: col, row: row + 1, count: count) != here, "\(count) covers: one above the other at \(col),\(row)") }
                }
            }
        }
    }

    func thePlayingAlbumIsNotATile() {
        for total in 3...41 {
            let albums = (0..<total).map { "album \($0)" }
            for playing in [albums[0], albums[total - 1], "elsewhere"] {
                let wall = FullScreenWall.tiles(albums, playing: playing)
                expect(wall.count >= 2 && !wall.contains { albums[$0] == playing }, "\(total), \(playing)")
                expect(Set(wall).count == wall.count, "all different")
            }
        }
        expect(FullScreenWall.tiles(["a", "b"], playing: "elsewhere") == [0, 1], "two covers make a wall")
        for albums in [[], ["a"], ["a", "b"], ["a", "a"]] { expect(FullScreenWall.tiles(albums, playing: "a").isEmpty, "\(albums): the playing cover alone") }
    }

    func theLightTakesTheColoursOfTheEdges() {
        let n = FullScreenHalo.side, whole = FullScreenHalo.whole
        // red on the left half, black on the right
        var cover = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n { for x in 0..<n { let o = (y * n + x) * 4; cover[o] = x < n / 2 ? 200 : 0; cover[o + 3] = 255 } }
        let light = FullScreenHalo.pixels(cover)
        expect(light.count == whole * whole * 4)
        func at(_ x: Int, _ y: Int) -> [Int] { let o = (y * whole + x) * 4; return (0..<4).map { Int(light[o + $0]) } }
        let left = at(FullScreenHalo.reach - 1, whole / 2), right = at(whole - FullScreenHalo.reach, whole / 2), corner = at(0, 0)
        expect(left[0] > 100 && left[1] == 0 && left[3] > 150, "red beside the red edge: \(left)")
        expect(right[0] > 20 && right[3] > 150, "a black edge still gives a little light: \(right)")
        expect(corner[3] == 0, "it has faded out by the corner")
        expect(FullScreenHalo.pixels([]).isEmpty)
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
