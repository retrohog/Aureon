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
        expect(FullScreenPrefs.look(nil) == .lights && FullScreenPrefs.look("ridges") == .lights && FullScreenPrefs.look("needles") == .lights && FullScreenPrefs.look("words") == .words)
        expect(FullScreenLook.words.title == "Lyrics" && FullScreenPrefs.lyricsSize(nil) == .large && FullScreenPrefs.lyricsSize("small") == .small)
        expect(FullScreenPrefs.idle(nil) == 0 && FullScreenPrefs.idle(3) == 0 && FullScreenPrefs.idle(10) == 10)
        expect(FullScreenPrefs.name(nil))
    }

    func lyricsFallBackToTheSongName() {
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

    func aNewLineReadsWhenItIsSung() {
        expect(FullScreenWords.fades(LyricsTiming.lead).new >= 0.8, "\(FullScreenWords.fades(LyricsTiming.lead))")
        expect(FullScreenWords.fades(0) == (old: 1, new: 0) && FullScreenWords.fades(0.5) == (old: 0, new: 1), "from the old line to the new")
    }

    func smallerLyricsBreakAgain() {
        let width: (String) -> Double = { Double($0.count) * 55 }
        for line in ["Slow down", "every window on our street is singing back"] {
            let large = FullScreenWords.fit(line, size: .large, width: width), plain = FullScreenWords.fit(line, width: width)
            expect(large.size == plain.size && large.rows == plain.rows, "Large is the plain fit")
            for size in [FullScreenWords.Size.small, .medium] {
                let f = FullScreenWords.fit(line, size: size, width: width)
                expect(abs(f.size - large.size * size.share) < 1 && f.rows.count <= large.rows.count, "\(size): \(f)")
                expect(f.rows.joined(separator: " ") == line && f.rows.allSatisfy { width($0) * f.size / 100 <= FullScreenWords.box.width + 0.001 })
            }
        }
    }

    func lettersBreakAnyTitle() {
        expect(FullScreenLetters.rows("") == [] && FullScreenLetters.rows("  ") == [] && FullScreenLetters.rows("a") == ["A"])
        expect(FullScreenLetters.rows("Let It Happen") == ["LET IT", "HAPPEN"], "\(FullScreenLetters.rows("Let It Happen"))")
        for title in [String(repeating: "la ", count: 40), String(repeating: "x", count: 70), "one two three four five six seven eight nine ten eleven twelve"] {
            let rows = FullScreenLetters.rows(title)
            expect(rows.count >= 2 && rows.count <= 4 && rows.allSatisfy { !$0.isEmpty }, "\(rows)")
            expect(rows.joined().count <= FullScreenLetters.longest)
        }
        expect(FullScreenLetters.units("AB C") == ["A", "B", " ", "C"])
        expect(FullScreenLetters.units("\u{0928}\u{092E} \u{0915}") == ["\u{0928}\u{092E}", " ", "\u{0915}"], "joined letters stay a word")
        expect(FullScreenLetters.units("\u{05D0}\u{05D1} \u{05D2}") == ["\u{05D2}", " ", "\u{05D0}\u{05D1}"], "right to left, the first word is on the right")
    }

    func theWaveRollsOutFromTheCentre() {
        let calm = FullScreenWall.wave(far: 500, beats: [], force: 0)
        expect(calm < 0.1 && FullScreenWall.force(0.2) == 0 && FullScreenWall.force(0.9) == 1)
        let early = [(age: 0.1, power: 1.0)], late = [(age: 0.8, power: 1.0)]
        expect(FullScreenWall.wave(far: 250, beats: early, force: 0.5) > FullScreenWall.wave(far: 640, beats: early, force: 0.5))
        expect(FullScreenWall.wave(far: 640, beats: late, force: 0.5) > FullScreenWall.wave(far: 250, beats: late, force: 0.5))
        expect(FullScreenWall.wave(far: 250, beats: [(age: 2, power: 1)], force: 0) == FullScreenWall.wave(far: 250, beats: [], force: 0), "spent")
    }

    func theHallLaysCoversOnItsWalls() {
        // a corner of the flat picture, put through the projection
        func put(_ m: [Double], _ x: Double, _ y: Double) -> (Double, Double) {
            let w: Double = m[2] * x + m[5] * y + m[8]
            return ((m[0] * x + m[3] * y + m[6]) / w, (m[1] * x + m[4] * y + m[7]) / w)
        }
        let m = FullScreenHall.shape(z: 1, left: true, row: 0, half: 760, unit: 450, cx: 720, cy: 450, side: 100)
        let near = put(m, 0, 0), far = put(m, 100, 0)
        expect(abs(near.0 + 40) < 1e-6 && abs(near.1 - 13.5) < 1e-6, "\(near)")
        expect(abs(far.0 - (720 - 760 / 1.4)) < 1e-6 && far.1 > near.1, "\(far)")
        let r = FullScreenHall.shape(z: 1, left: false, row: 1, half: 760, unit: 450, cx: 720, cy: 450, side: 100)
        expect(abs(put(r, 100, 0).0 - 1480) < 1e-6 && put(r, 0, 0).0 < 1480, "the right wall comes nearer to the right")
        expect(FullScreenHall.lit(1, beats: []) == 0 && FullScreenHall.lit(1, beats: [(age: 0, power: 1)]) == 1)
        expect(FullScreenHall.lit(3.3, beats: [(age: 1, power: 1)]) > FullScreenHall.lit(1, beats: [(age: 1, power: 1)]), "the light runs back")
    }

    func thePileDropsWithTheMusic() {
        expect(!FullScreenPile.due(since: 0.3, beat: true, force: 1) && FullScreenPile.due(since: 0.35, beat: true, force: 1), "three a second at most")
        expect(!FullScreenPile.due(since: 1, beat: true, force: 0) && FullScreenPile.due(since: 1.6, beat: true, force: 0), "slower when quiet")
        expect(!FullScreenPile.due(since: 3, beat: false, force: 1) && FullScreenPile.due(since: 3.5, beat: false, force: 0), "now and then without a beat")
        var places = Set<String>()
        for k in 1...15 {
            let p = FullScreenPile.place(k, level: 0.5)
            expect(abs(p.x) < 0.5 && p.y > 0 && p.y < 900 && abs(p.tilt) <= 0.14 && p.size == 275, "\(p)")
            places.insert("\(Int((p.x + 0.5) * 5)) \(Int(p.y / 310))")
        }
        expect(places.count == 15, "all over the table: \(places.count)")
    }

    func theBarWidensOnlyWhileItIsInUse() {
        expect(!FullScreenBar.expanded(hovering: false, keyboard: false, open: false, seeking: false, voiceOver: false))
        for i in 0..<5 { expect(FullScreenBar.expanded(hovering: i == 0, keyboard: i == 1, open: i == 2, seeking: i == 3, voiceOver: i == 4), "reason \(i)") }
        expect(FullScreenBar.width(expanded: true, room: 1440) == 420 && FullScreenBar.width(expanded: false, room: 1440) == FullScreenBar.resting && FullScreenBar.width(expanded: true, room: 300) == 284)
        let there = FullScreenBar.lyrics(.wall, before: nil)
        expect(there.look == .words && there.before == .wall)
        expect(FullScreenBar.lyrics(there.look, before: there.before).look == .wall && FullScreenBar.lyrics(.words, before: nil).look == .lights)
    }

    func theBarStaysWhileItIsInUse() {
        expect(FullScreenRules.barShows(now: 12, lastMove: 10, hovering: false, focused: false) && !FullScreenRules.barShows(now: 13.1, lastMove: 10, hovering: false, focused: false))
        expect(FullScreenRules.barShows(now: 99, lastMove: 10, hovering: true, focused: false) && FullScreenRules.barShows(now: 99, lastMove: 10, hovering: false, focused: true))
        expect(!FullScreenRules.moved(from: .zero, to: CGPoint(x: 2, y: 2)) && FullScreenRules.moved(from: .zero, to: CGPoint(x: 5, y: 0)))
    }
}
