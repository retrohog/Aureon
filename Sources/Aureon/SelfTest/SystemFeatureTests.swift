import Foundation

// The system features' decisions: the sleep timer, versions, shortcuts and when the Now Playing panel is written. No device, network or saved data.

private let start = Date(timeIntervalSince1970: 1_000_000)

private func moment(_ after: Double = 0, track: UUID? = nil, position: Double = 0, duration: Double = 200, playing: Bool = true, ended: Bool = false,
                    last: Bool = true, fade: Bool = true) -> SleepMoment {
    SleepMoment(now: start.addingTimeInterval(after), playing: playing, ended: ended, track: track, position: position, duration: duration, lastOfRun: last, fade: fade)
}

private func sleepByTheClock() {
    var p = SleepPlan(choice: .minutes(15), now: start)
    expect(SleepRule.step(&p, moment(0)) == .wait, "just started")
    expect(SleepRule.step(&p, moment(885)) == .fade(0.5), "half way through the fade")
    expect(SleepRule.step(&p, moment(885, fade: false)) == .wait, "no fade unless asked")
    expect(SleepRule.step(&p, moment(885, playing: false)) == .wait, "nothing is lowered while paused")
    expect(SleepRule.step(&p, moment(900)) == .stop(overdue: 0))
    expect(SleepRule.step(&p, moment(4000)) == .stop(overdue: 3100))
    expect(SleepRule.maySleepMac(overdue: 1) && !SleepRule.maySleepMac(overdue: 3100), "a late wake does not put the Mac back to sleep")
}

private func sleepAtTheEndOfASong() {
    let a = UUID(), b = UUID()
    var p = SleepPlan(choice: .endOfSong, now: start)
    expect(SleepRule.step(&p, moment(track: a, position: 100)) == .wait)
    expect(SleepRule.step(&p, moment(track: b, position: 0)) == .wait, "a skip moves on to the new song")
    expect(SleepRule.step(&p, moment(track: b, position: 185)) == .fade(0.5))
    expect(SleepRule.step(&p, moment(track: b, position: 199.8)) == .stop(overdue: 0))
    var q = SleepPlan(choice: .endOfSong, now: start)
    _ = SleepRule.step(&q, moment(track: a, position: 192, fade: false))
    expect(SleepRule.step(&q, moment(track: b, position: 0)) == .stop(overdue: 0), "the song ran out between two ticks or in a crossfade")
    var r = SleepPlan(choice: .endOfSong, now: start)
    _ = SleepRule.step(&r, moment(track: a, position: 199, fade: false))
    expect(SleepRule.step(&r, moment(track: a, position: 0.1)) == .stop(overdue: 0), "a repeated song counts as ended")
    var s = SleepPlan(choice: .endOfSong, now: start)
    expect(SleepRule.step(&s, moment(track: nil)) == .wait && SleepRule.step(&s, moment(ended: true)) == .stop(overdue: 0))
}

private func sleepAtTheEndOfAnAlbum() {
    let a = UUID(), b = UUID()
    var p = SleepPlan(choice: .endOfAlbum, now: start)
    expect(SleepRule.step(&p, moment(track: a, position: 199.9, last: false)) == .wait, "not the album's last song")
    expect(SleepRule.step(&p, moment(track: b, position: 0)) == .wait)
    expect(SleepRule.step(&p, moment(track: b, position: 199.9)) == .stop(overdue: 0))
    let albums = ["One", "One", "Two", "", "Two"]
    expect(!SleepRule.lastOfAlbum(albums: albums, index: 0) && SleepRule.lastOfAlbum(albums: albums, index: 1))
    expect(SleepRule.lastOfAlbum(albums: albums, index: 3) && SleepRule.lastOfAlbum(albums: albums, index: 4) && SleepRule.lastOfAlbum(albums: albums, index: 9))
}

private func theFadeOnlyGoesDown() {
    expect(SleepRule.fadeTarget(original: 0.8, current: 0.8, level: 0.5) == 0.4)
    expect(SleepRule.fadeTarget(original: 0.8, current: 0.1, level: 0.5) == 0.1, "never raised")
    expect(SleepRule.fadeTarget(original: 0.8, current: 0.8, level: 3) == 0.8 && SleepRule.fadeTarget(original: 0.8, current: 0.8, level: -1) == 0)
    expect(!SleepRule.wasTouched(read: 0.41, lastSet: 0.4) && SleepRule.wasTouched(read: 0.5, lastSet: 0.4) && SleepRule.wasTouched(read: 0, lastSet: 0.4))
}

private func versionsCompare() {
    expect(AppVersion.isNewer("v0.6.0", than: "0.5.1") && AppVersion.isNewer("0.10.0", than: "0.9.9") && AppVersion.isNewer("1.0", than: "0.9"))
    expect(!AppVersion.isNewer("v0.6", than: "0.6.0") && !AppVersion.isNewer("0.5.1", than: "0.6.0"))
    expect(AppVersion.isNewer("0.6.0", than: "0.6.0-beta.2") && AppVersion.isNewer("0.6.0-beta.10", than: "0.6.0-beta.2") && !AppVersion.isNewer("0.6.0-beta.1", than: "0.6.0"))
    expect(!AppVersion.isNewer("latest", than: "0.6.0") && !AppVersion.isNewer("", than: "0.6.0") && AppVersion("1..2") == nil)
    expect(UpdateCheckerDue.all, "once a day")
}

/// The once-a-day rule, checked outside the main actor's class.
private enum UpdateCheckerDue {
    static var all: Bool {
        MainActor.assumeIsolated {
            UpdateChecker.isDue(last: 0, now: 100_000) && !UpdateChecker.isDue(last: 100_000, now: 103_600) && UpdateChecker.isDue(last: 100_000, now: 186_400)
                && UpdateChecker.isDue(last: 900_000, now: 100_000)
        }
    }
}

private func releasesAreRead() {
    func data(_ s: String) -> Data { Data(s.utf8) }
    let good = ReleaseInfo.parse(data(#"{"tag_name":"v0.6.0","body":"Fixes\r\nMore","html_url":"https://github.com/retrohog/Aureon/releases/tag/v0.6.0"}"#))
    expect(good?.version == "v0.6.0" && good?.notes == "Fixes\nMore" && good?.page.path == "/retrohog/Aureon/releases/tag/v0.6.0")
    let elsewhere = ReleaseInfo.parse(data(#"{"tag_name":"v0.6.0","html_url":"https://example.com/x"}"#))
    expect(elsewhere?.page == ReleaseInfo.latestPage, "a page elsewhere is not opened")
    expect(ReleaseInfo.safePage("http://github.com/retrohog/Aureon/releases") == nil && ReleaseInfo.safePage("file:///etc/hosts") == nil)
    expect(ReleaseInfo.parse(data("not json")) == nil && ReleaseInfo.parse(data("[1]")) == nil && ReleaseInfo.parse(data(#"{"tag_name":7}"#)) == nil)
    expect(ReleaseInfo.parse(data(#"{"tag_name":"v1.0","prerelease":true}"#)) == nil)
    let long = ReleaseInfo.parse(data("{\"tag_name\":\"v1.0\",\"body\":\"" + String(repeating: "a", count: 9000) + "\"}"))
    expect(long?.notes.count == ReleaseInfo.notesLimit)
}

private func hotkeysAreChecked() {
    let command: UInt32 = 256, shift: UInt32 = 512
    let a = Hotkey(keyCode: 35, modifiers: command, key: "P")
    expect(a.isUsable && a.label == "⌘P")
    expect(!Hotkey(keyCode: 35, modifiers: 0, key: "P").isUsable && !Hotkey(keyCode: 35, modifiers: shift, key: "P").isUsable, "typing is not taken away")
    expect(Hotkey(keyCode: 122, modifiers: 0, key: "F1").isUsable)
    expect(!Hotkey(keyCode: 500, modifiers: command, key: "P").isUsable && !Hotkey(keyCode: 35, modifiers: 1 << 20, key: "P").isUsable)
    let all: [HotkeyAction: Hotkey] = [.next: a]
    expect(Hotkey.owner(of: a, besides: .like, in: all) == .next && Hotkey.owner(of: a, besides: .next, in: all) == nil)
    expect(Hotkey.decode(Hotkey.encode(all)) == all && Hotkey.decode(nil).isEmpty && Hotkey.decode(Data("junk".utf8)).isEmpty)
    expect(Set(HotkeyAction.allCases.map(\.number)).count == HotkeyAction.allCases.count)
}

private func namesAreMatched() {
    let names = ["Blue Train", "Kind of Blue", "Bjork"]
    expect(PlayerLink.best("kind of blue", in: names) == 1 && PlayerLink.best("blue", in: names) == 0 && PlayerLink.best("of", in: names) == 1)
    expect(PlayerLink.best("Björk", in: names) == 2 && PlayerLink.best("  ", in: names) == nil && PlayerLink.best("x", in: names) == nil)
}

private func linksAreRead() {
    func link(_ s: String) -> PlayerLink? { URL(string: s).flatMap { PlayerLink($0) } }
    expect(link("aureon://toggle") == .toggle && link("AUREON://next") == .next && link("aureon://pause") == .pause)
    expect(link("aureon://playlist?name=Late%20Night") == .playlist("Late Night") && link("aureon://play?name=Blue%20Train") == .find("Blue Train"))
    expect(link("aureon://sleep?minutes=30") == .sleep(30) && link("aureon://sleep?minutes=0") == .sleep(0))
    expect(link("aureon://sleep?minutes=9999") == nil && link("aureon://sleep") == nil && link("aureon://play?name=") == nil && link("aureon://delete") == nil && link("https://toggle") == nil, "anything else is ignored")
}

private func thePanelIsWrittenWhenNeeded() {
    let info = NowPlayingSnapshot(track: "a", title: "T", artist: "A", album: "B", duration: 200, paused: false, advancing: true, live: false, artwork: "")
    let first = NowPlayingWrite(info: info, position: 10, time: 100)
    expect(NowPlayingWrite.isNeeded(last: nil, next: first))
    expect(!NowPlayingWrite.isNeeded(last: first, next: NowPlayingWrite(info: info, position: 15, time: 105)), "playing on")
    expect(NowPlayingWrite.isNeeded(last: first, next: NowPlayingWrite(info: info, position: 90, time: 105)), "a jump")
    var paused = info; paused.paused = true; paused.advancing = false
    expect(NowPlayingWrite.isNeeded(last: first, next: NowPlayingWrite(info: paused, position: 15, time: 105)))
    var live = info; live.live = true
    let radio = NowPlayingWrite(info: live, position: 0, time: 0)
    expect(!NowPlayingWrite.isNeeded(last: radio, next: NowPlayingWrite(info: live, position: 50, time: 1)))
}

func systemFeatureTests() -> [(String, TestFn)] {
    [("system.sleepClock", sleepByTheClock), ("system.sleepSong", sleepAtTheEndOfASong), ("system.sleepAlbum", sleepAtTheEndOfAnAlbum),
     ("system.sleepFade", theFadeOnlyGoesDown), ("system.versions", versionsCompare), ("system.releases", releasesAreRead),
     ("system.hotkeys", hotkeysAreChecked), ("system.names", namesAreMatched), ("system.links", linksAreRead), ("system.nowPlaying", thePanelIsWrittenWhenNeeded)]
}
