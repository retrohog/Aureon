import Foundation

// Geek mode, VU meters and the per-output profiles.

private func geekWritesOnlyWhatIsKnown() {
    expect(GeekMath.path(source: nil, output: nil, stages: [], bitPerfect: false, exclusive: false, device: "", isDoP: false, buffered: 0, inMemory: false).isEmpty, "nothing playing, nothing shown")
    let src = StreamInfo(sampleRate: 96_000, channels: 2, sourceBits: 24, totalFrames: 1, codec: "FLAC")
    let steps = GeekMath.path(source: src, output: src, stages: [], bitPerfect: true, exclusive: true, device: "DAC-1", isDoP: false, buffered: 4.25, inMemory: false)
    expect(steps.map(\.title) == ["File", "Decoder", "Processing", "Buffer", "Output", "DAC-1"], "\(steps.map(\.title))")
    expect(steps[0].detail.contains("24-bit") && steps[2].detail.contains("untouched") && steps[4].detail.contains("Exclusive"), "\(steps.map(\.detail))")
    expect(GeekMath.rows(clock: nil, latency: nil, ioFrames: 0, truePeak: nil, dynamicRange: nil, gain: nil).isEmpty, "unknown figures are left out")
    expect(GeekMath.rows(clock: 96_000.4, latency: 0.0042, ioFrames: 512, truePeak: -0.3, dynamicRange: 11, gain: -6).map(\.value) == ["96000.4 Hz", "4.2 ms", "512 frames", "-0.3 dBTP", "DR 11", "-6.0 dB"], "the figures")
}

private func geekGraphHoldsItsLength() {
    expect(GeekMath.bars([], count: 4) == [0, 0, 0, 0], "empty at first")
    expect(GeekMath.bars([1, 2], count: 4) == [0, 0, 0.5, 1], "newest last")
    expect(GeekMath.bars([9, 1, 2, 4], count: 2) == [0.5, 1], "only the latest, scaled to themselves")
}

private func geekPanelsFitTheirRoom() {
    for (w, h) in [(780.0, 300.0), (1000, 460), (1600, 800), (2400, 1200)] {
        let p = GeekPlan.make(inner: CGFloat(w), height: CGFloat(h), s: 1, tags: true, lyrics: true)
        expect(abs(2 * p.panel + 2 * p.gutter + p.centre - CGFloat(w)) < 0.5, "\(w): the columns fill the page: \(p)")
        expect(p.panel >= 0 && p.cover <= p.centre && p.cover >= 80, "\(w): the cover fits its column: \(p)")
    }
}

private func vuNeedlePointsAtItsMark() {
    let angles = VUDial.marks.map(VUDial.angle)
    expect(zip(angles, angles.dropFirst()).allSatisfy { $0 < $1 }, "the marks rise from left to right: \(angles)")
    expect(angles.allSatisfy { $0 >= -45.001 && $0 <= 45.001 }, "and stay on the face")
    expect(Set(VUFace.allCases.map(\.title)).count == 3, "three faces")
}

private func eachOutputHasItsProfile() {
    var p = DACProfile()
    p.exclusive = true; p.dsd.mode = .dop; p.dsdOutput.enabled = true; p.volumeLimit = 0.6
    let new = p.fresh(external: true)
    expect(new.dsd.mode == .pcm && !new.dsdOutput.enabled && new.exclusive && new.takesOver && new.volumeLimit == 0.6, "a new output never starts with DoP")
    let suite = UserDefaults(suiteName: "aureon.test.dac.\(UUID().uuidString)")!
    expect(DACProfiles.load(suite).isEmpty)
    DACProfiles.save(["usb-1": p], suite)
    expect(DACProfiles.load(suite) == ["usb-1": p], "profiles come back whole")
    suite.set(Data("junk".utf8), forKey: DACProfiles.key)
    expect(DACProfiles.load(suite).isEmpty, "an unreadable record is no profiles")
}

private func aReturningOutputTakesTheMusic() {
    var on = DACProfile(); on.takesOver = true
    let profiles = ["usb": on, "hdmi": DACProfile()]
    expect(DACProfiles.returning(before: ["mac"], found: ["mac", "usb"], inUse: "mac", profiles: profiles) == "usb")
    expect(DACProfiles.returning(before: ["mac"], found: ["mac", "hdmi"], inUse: "mac", profiles: profiles) == nil, "only when it is set to")
    expect(DACProfiles.returning(before: ["mac", "usb"], found: ["mac", "usb"], inUse: "mac", profiles: profiles) == nil, "one that was there all along stays as it is")
    expect(DACProfiles.returning(before: [], found: ["mac", "usb"], inUse: "", profiles: profiles) == nil, "not at start")
    expect(DACProfiles.returning(before: ["mac"], found: ["mac", "new"], inUse: "mac", profiles: profiles) == nil, "an unknown one is not taken")
}

private func dopCeilingFollowsTheRates() {
    expect(DACFacts.dopCeiling([44_100, 48_000, 96_000]) == nil)
    expect(DACFacts.dopCeiling([44_100, 176_400]) == "DSD64" && DACFacts.dopCeiling([176_400, 352_800, 384_000]) == "DSD128")
}

func showcaseTests() -> [(String, TestFn)] {
    [("showcase.geekPath", geekWritesOnlyWhatIsKnown), ("showcase.geekGraph", geekGraphHoldsItsLength), ("showcase.geekPlan", geekPanelsFitTheirRoom), ("showcase.vuDial", vuNeedlePointsAtItsMark),
     ("dac.profiles", eachOutputHasItsProfile), ("dac.returning", aReturningOutputTakesTheMusic), ("dac.dopCeiling", dopCeilingFollowsTheRates)]
}
