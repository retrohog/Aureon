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

private func lanes() {
    let v = KaraokeLane.voice, mu = KaraokeLane.music
    expect(v.gain(1) == 1 && mu.gain(1) == 1 && v.gain(0) == 0 && mu.gain(0) == 1 && mu.gain(2) == 0 && v.gain(2) == 1)
    expect(v.level(gain: 0) == 0 && v.level(gain: 0.5) == 0.5 && v.level(gain: 3) == 1, "dragging the voice lane")
    expect(mu.level(gain: 0) == 2 && mu.level(gain: 0.5) == 1.5 && mu.level(gain: -1) == 2, "dragging the music lane")
    expect(v.toggled(1) == 0 && v.toggled(0) == 1 && v.toggled(0.5) == 0, "clicking Voice")
    expect(mu.toggled(1) == 2 && mu.toggled(2) == 1 && mu.toggled(0) == 2, "clicking Music")
    expect(v.stepped(1, by: -0.1) == v.level(gain: 0.9) && mu.stepped(2, by: 0.1) == mu.level(gain: 0.1) && v.stepped(0, by: -0.1) == 0, "arrow keys")
}

private func voiceSound(rate: Double, seconds: Double, amp: Float = 0.2, noise: Float = 0) -> [Float] {
    var seed: UInt32 = 12345, phase = 0.0
    return (0..<Int(rate * seconds)).map { i in
        let t = Double(i) / rate
        phase += 2 * Double.pi * (220 + 4 * sin(2 * Double.pi * 5.5 * t)) / rate
        seed = seed &* 1664525 &+ 1013904223
        let n = (Float(seed >> 8) / Float(1 << 23) - 1) * noise
        return amp * Float(sin(phase) + 0.5 * sin(2 * phase) + 0.25 * sin(3 * phase)) / 1.75 + n
    }
}

/// The time at which singing first became `want`, fed 10 ms at a time.
private func turns(_ d: inout SingDetector, _ x: [Float], rate: Double, to want: Bool) -> Double? {
    let n = Int(rate / 100)
    for i in stride(from: 0, to: x.count, by: n) {
        d.feed(Array(x[i..<min(x.count, i + n)]))
        if d.singing == want { return Double(i + n) / rate }
    }
    return nil
}

private func detector() {
    for rate in [48_000.0, 16_000.0, 44_100.0] {
        var d = SingDetector(rate: rate)
        expect(turns(&d, [Float](repeating: 0, count: Int(rate)), rate: rate, to: true) == nil && d.level == 0, "silence at \(rate)")
        expect(turns(&d, voiceSound(rate: rate, seconds: 3, amp: 0, noise: 0.1), rate: rate, to: true) == nil, "noise is not singing at \(rate)")
        d = SingDetector(rate: rate)
        let on = turns(&d, voiceSound(rate: rate, seconds: 1), rate: rate, to: true)
        expect(on != nil && on! <= 0.12 && d.level > 0, "a sung tone within 120 ms at \(rate): \(String(describing: on))")
        expect(turns(&d, [Float](repeating: 0, count: Int(rate * 0.1)), rate: rate, to: false) == nil, "a 100 ms pause at \(rate)")
        expect(turns(&d, voiceSound(rate: rate, seconds: 10), rate: rate, to: false) == nil, "a held note at \(rate)")
        let off = turns(&d, [Float](repeating: 0, count: Int(rate)), rate: rate, to: false)
        expect(off != nil && off! >= 0.15 && off! <= 0.3, "off after about 200 ms at \(rate): \(String(describing: off))")
        d = SingDetector(rate: rate)
        _ = turns(&d, voiceSound(rate: rate, seconds: 3, amp: 0, noise: 0.02), rate: rate, to: true)
        expect(turns(&d, voiceSound(rate: rate, seconds: 1, noise: 0.02), rate: rate, to: true) != nil, "a tone over noise at \(rate)")
    }
}

private func backupRules() {
    var b = SingBackup()
    expect(b.step(now: 0, singing: true, due: false, delay: 1) == .you, "singing is yours at once")
    expect(b.step(now: 0.5, singing: false, due: false, delay: 1) == .you, "between lines nothing changes")
    expect(b.step(now: 1.0, singing: false, due: true, delay: 1) == .you)
    expect(b.step(now: 1.9, singing: false, due: true, delay: 1) == .you, "counted from the start of the words")
    expect(b.step(now: 2.0, singing: false, due: true, delay: 1) == .artist)
    expect(b.step(now: 2.5, singing: false, due: false, delay: 1) == .artist, "the artist keeps it between lines")
    expect(b.step(now: 3.0, singing: true, due: true, delay: 1) == .you)
    expect(b.step(now: 3.9, singing: false, due: true, delay: 1) == .you, "counted from the last singing")
    expect(b.step(now: 4.0, singing: false, due: true, delay: 1) == .artist)
    expect(b.step(now: 4.2, singing: false, due: true, delay: nil) == .nobody, "Never")
    expect(SingDelay.atOnce.seconds == 0.25 && SingDelay.moment.seconds == 1 && SingDelay.never.seconds == nil)

    b.reset()
    _ = b.step(now: 10, singing: true, due: true, delay: 0.25)
    b.mark(line: 2, word: 0, artist: true)
    _ = b.step(now: 10.3, singing: false, due: true, delay: 0.25)
    b.mark(line: 2, word: 0, artist: true); b.mark(line: 2, word: 1, artist: true)
    _ = b.step(now: 10.4, singing: false, due: true, delay: 0.25)
    b.mark(line: 2, word: 2, artist: false)
    expect(b.who(line: 2, word: 0) == .you && b.who(line: 2, word: 1) == .artist && b.who(line: 2, word: 2) == .nobody && b.who(line: 3, word: 0) == .nobody, "who carried which word")
    expect(b.step(now: 10.35, singing: false, due: true, delay: 0.25) == .artist, "a small step back is no jump")
    expect(b.step(now: 12, singing: false, due: true, delay: 0.25) == .nobody && b.who(line: 2, word: 0) == .nobody, "a jump forward starts again")
    _ = b.step(now: 12.1, singing: true, due: true, delay: 0.25)
    expect(b.step(now: 5, singing: false, due: false, delay: 0.25) == .nobody, "a jump back starts again")
}

func karaokeCardTests() -> [(String, TestFn)] {
    [("karaoke.card.holds", holdsAndAsks), ("karaoke.card.ready", finishingAndNextSong), ("karaoke.card.notNow", notNowAndFailures), ("karaoke.card.layout", textAndForm), ("karaoke.lanes", lanes), ("karaoke.backup.detector", detector), ("karaoke.backup.rules", backupRules)]
}
