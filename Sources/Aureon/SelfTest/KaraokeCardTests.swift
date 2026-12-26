import Foundation

private func holdsAndAsks() {
    var p = KaraokePlug()
    expect(p.drag(to: 0, model: .unavailable, song: .notPrepared) == .init(level: 0) && p.card(model: .unavailable, song: .notPrepared) == nil, "without the feature the plug moves as before")
    expect(p.drag(to: 0, model: .missing, song: .notPrepared) == .init(level: 1) && p.wish == 0, "held at Whole song")
    expect(p.card(model: .missing, song: .notPrepared) == .ask)
    expect(p.drag(to: 1.5, model: .missing, song: .notPrepared).level == 1 && p.wish == 1.5, "another level changes the wish")
    expect(p.drag(to: 1, model: .missing, song: .notPrepared) == .init(level: 1) && p.wish == nil, "Whole song forgets it")
    expect(p.card(model: .missing, song: .notPrepared) == nil)
    expect(p.drag(to: 0, model: .ready, song: .notPrepared) == .init(level: 1, prepare: true), "with the download there it starts at once")
    expect(p.drag(to: 0, model: .ready, song: .ready) == .init(level: 0) && p.card(model: .ready, song: .ready) == nil, "a prepared song needs no card")
    expect(p.drag(to: 0, model: .ready, song: .unsupported("Vocals is not available for DSD.")).level == 0)
}

private func finishingAndNextSong() {
    var p = KaraokePlug()
    _ = p.drag(to: 0, model: .ready, song: .notPrepared)
    expect(p.settle(level: 1, model: .ready, song: .preparing(0.5), path: "a") == .init(level: 1) && p.card(model: .ready, song: .preparing(0.5)) == .preparing(0.5))
    expect(p.settle(level: 1, model: .ready, song: .ready, path: "a") == .init(level: 0) && p.card(model: .ready, song: .ready) == .ready, "the plug moves when ready")
    expect(p.settle(level: 0, model: .ready, song: .notPrepared, path: "b") == .init(level: 1, prepare: true) && p.wish == 0, "the next song is prepared and the wish stays")
    _ = p.settle(level: 1, model: .ready, song: .preparing(0.1), path: "b")
    expect(p.settle(level: 1, model: .ready, song: .ready, path: "c") == .init(level: 0) && !p.done, "an already prepared song shows no card")
    _ = p.drag(to: 0, model: .ready, song: .notPrepared)
    p.cancel()
    expect(p.settle(level: 1, model: .ready, song: .notPrepared, path: "c") == .init(level: 1), "Cancel does not start again")
}

private func notNowAndFailures() {
    var p = KaraokePlug()
    _ = p.drag(to: 0, model: .missing, song: .notPrepared)
    expect(p.card(model: .failed(.offline), song: .notPrepared) == .failed(title: "No internet", line: "Connect, then try again."))
    expect(p.card(model: .failed(.noSpace(needed: 460_000_000)), song: .notPrepared) == .failed(title: "Not enough space", line: "Free up about 460 MB, then try again."))
    expect(p.notNow(level: 1) == .init(level: 0) && p.declined, "Not now goes the live way")
    expect(p.drag(to: 1.5, model: .missing, song: .notPrepared) == .init(level: 1.5) && p.card(model: .missing, song: .notPrepared) == nil, "the card stays away")
    p.leave()
    expect(p.declined, "for the whole run")
    expect(p.ask(level: 0, model: .missing, song: .notPrepared) == .init(level: 1) && p.card(model: .missing, song: .notPrepared) == .ask)
}

private func textAndForm() {
    expect(KaraokePlug.sizeText(180_400_000) == "180 MB" && KaraokePlug.sizeText(0) == "0 MB" && KaraokePlug.sizeText(1_250_000_000) == "1.2 GB")
    expect(KaraokeCardForm.of(width: 1148, height: 450, scale: 1) == .card)
    expect(KaraokeCardForm.of(width: 600, height: 450, scale: 1) == .line, "a narrow page")
    expect(KaraokeCardForm.of(width: 860, height: 180, scale: 1) == .line, "a low page")
    expect(KaraokeCardForm.of(width: 1148, height: 230, scale: 1.3) == .line, "large text")
}

func karaokeCardTests() -> [(String, TestFn)] {
    [("karaoke.card.holds", holdsAndAsks), ("karaoke.card.ready", finishingAndNextSong), ("karaoke.card.notNow", notNowAndFailures), ("karaoke.card.layout", textAndForm)]
}
