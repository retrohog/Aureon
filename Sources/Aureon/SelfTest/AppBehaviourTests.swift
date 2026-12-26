import AppKit

// The messages over the window, the songs added by hand, Clear queue and its Undo, and the window that is put away instead of closed.

private func failureMessages() {
    let one = Notice.failure([("Low Tide", "no sound output device")], after: nil)
    expect(one.title == "Couldn't play Low Tide" && one.detail == "No sound output device" && !one.undo, "\(one)")
    let more = Notice.failure([("A", "x"), ("B", "y")], after: one)
    expect(more.title == "3 songs couldn't be played" && more.detail == nil, "\(more)")
    let fresh = Notice.failure([("A", "x")], after: Notice(title: "Queue cleared", undo: true))
    expect(fresh.title == "Couldn't play A", "another message does not count: \(fresh)")
}

private func stationDrops() {
    expect(RadioSource.drops(after: 6, playedFor: 1) == 7, "drops in a row add up")
    expect(RadioSource.drops(after: 6, playedFor: RadioSource.goodAfter) == 1, "a good while starts the count again")
    expect(HomeModel.needsLoad("1|2", loaded: "1|1", age: 0) && HomeModel.needsLoad("1|1", loaded: "1|1", age: 301) && !HomeModel.needsLoad("1|1", loaded: "1|1", age: 5), "home reads only what changed")
}

private func song(_ n: Int) -> TrackDTO {
    TrackDTO(id: "t\(n)", path: "/nowhere/\(n).flac", title: "T\(n)", trackNumber: n, discNumber: 1, duration: 100, codec: "FLAC", sampleRate: 44_100, bitDepth: 16, channels: 2, year: nil, releaseID: nil, releaseTitle: nil, workID: nil, workTitle: nil, catalog: nil, movementID: nil, movementNumber: nil, movementTitle: nil, credits: [], genres: [], mbRecordingID: nil, playCount: nil, lastPlayedAt: nil)
}

nonisolated(unsafe) private var appKeepAlive: [AnyObject] = []

@MainActor private func handAddedSongsStay() {
    setenv("AUREON_NULLSINK", "1", 1)
    let m = PlayerModel(); appKeepAlive.append(m)
    defer { m.clear() }
    m.addTracks([song(1), song(2)], play: false)
    m.playNext([song(3)])
    let added = Set(m.items.map(\.id))
    m.play(tracks: [song(10), song(11), song(12)], at: 1)
    expect(m.items.map(\.title) == ["T10", "T11", "T1", "T3", "T2", "T12"], "after the song that starts: \(m.items.map(\.title))")
    expect(added.isSubset(of: Set(m.items.map(\.id))) && m.player.queue.map(\.id) == m.items.map(\.id), "the engine holds the same queue")
    m.replaceQueue(with: [song(20), song(21)])
    expect(m.items.map(\.title) == ["T20", "T1", "T3", "T2", "T21"], "an album started with Play is not kept: \(m.items.map(\.title))")

    let before = m.items.map(\.id)
    m.clearQueue()
    expect(m.items.isEmpty && m.notice?.undo == true, "cleared, with a way back")
    m.undoClear()
    expect(m.items.map(\.id) == before && m.player.queue.map(\.id) == before && m.pendingResume != nil && m.notice == nil, "the songs and the place are back")
}

@MainActor private func closedWindowComesBack() {
    guard !NSScreen.screens.isEmpty else { return }
    let w = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 300, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    appKeepAlive.append(w)
    CloseHides.shared.attach(w)
    w.orderFront(nil)
    w.performClose(nil)
    expect(!w.isVisible && CloseHides.shared.isAway, "put away, not closed")
    expect(CloseHides.shared.bringBack() && w.isVisible && !CloseHides.shared.bringBack(), "the same window comes back, once")
    w.orderOut(nil)
}

func appBehaviourTests() -> [(String, TestFn)] {
    [("app.failureMessages", failureMessages), ("app.stationDrops", stationDrops),
     ("app.handAdded", { MainActor.assumeIsolated { handAddedSongsStay() } }), ("app.windowPutAway", { MainActor.assumeIsolated { closedWindowComesBack() } })]
}
