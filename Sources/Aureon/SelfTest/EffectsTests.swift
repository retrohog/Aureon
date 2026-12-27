import Foundation

// The listener's effects: exactness when off, safety at every setting, the reverb's decay and smoothness, silent switching and the speed source.

private func settings(_ on: [EffectKind: [String: Double]], space: ReverbSpace = .hall) -> EffectsSettings {
    var s = EffectsSettings()
    s.space = space
    for (kind, values) in on { s[kind].on = true; s[kind].values = values }
    return s
}

private func rack(_ s: EffectsSettings, rate: Double = 48_000, channels: Int = 2) -> EffectsRack {
    let r = EffectsRack(sampleRate: rate, channels: channels)
    r.apply(s, ownReverb: nil)
    return r
}

private func run(_ r: EffectsRack, _ x: [Float], block: Int = 512) -> [Float] {
    var y = x
    y.withUnsafeMutableBufferPointer { p in
        var at = 0
        let frames = p.count / r.channels
        while at < frames {
            let n = min(block, frames - at)
            r.process(p.baseAddress! + at * r.channels, frames: n)
            at += n
        }
    }
    return y
}

private func noise(_ frames: Int, _ level: Float = 1) -> [Float] {
    var n = NoiseSource(0x1234_5678)
    return (0..<frames * 2).map { _ in n.bipolar() * level }
}

private func sine(_ frames: Int, _ hz: Double, _ level: Float, rate: Double = 48_000) -> [Float] {
    var out = [Float](repeating: 0, count: frames * 2)
    for f in 0..<frames { let v = level * Float(sin(2 * Double.pi * hz * Double(f) / rate)); out[2 * f] = v; out[2 * f + 1] = v }
    return out
}

private func power(_ x: ArraySlice<Float>) -> Double { x.reduce(0) { $0 + Double($1) * Double($1) } / Double(max(1, x.count)) }

private final class ToneSource: FrameSource {
    let info: StreamInfo
    let ramp: Bool
    private var pos: Int64 = 0

    init(frames: Int64, ramp: Bool = false) {
        self.ramp = ramp
        info = StreamInfo(sampleRate: 48_000, channels: 2, sourceBits: 24, totalFrames: frames, codec: "PCM")
    }
    func seek(to frame: Int64) { pos = max(0, min(frame, info.totalFrames)) }
    func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
        let n = Int(max(0, min(Int64(frames), info.totalFrames - pos)))
        for f in 0..<n {
            let t = Double(pos + Int64(f))
            let v = ramp ? Int32(t) * 1000 : Int32(1_000_000_000 * sin(2 * Double.pi * 440 * t / 48_000))
            buf[2 * f] = v; buf[2 * f + 1] = v
        }
        pos += Int64(n)
        return n
    }
}

private func readAll(_ s: FrameSource, block: Int = 1000) -> [Int32] {
    var out: [Int32] = [], buf = [Int32](repeating: 0, count: block * 2)
    while true {
        let n = buf.withUnsafeMutableBufferPointer { s.read(into: $0.baseAddress!, frames: block) }
        if n == 0 { return out }
        out += buf[0..<n * 2]
    }
}

struct EffectsTests {
    func settingsSurvive() {
        var s = settings([.reverb: ["amount": 40], .tube: ["warm": 80]], space: .church)
        s.move(.night, before: .reverb)
        s.irPath = "/tmp/room.wav"
        let data = try! JSONEncoder().encode(s)
        expect((try? JSONDecoder().decode(EffectsSettings.self, from: data)) == s, "round trip")
        let strange = #"{"items":[{"kind":"wobbulator","on":true,"values":{}},{"kind":"wide","on":true,"values":{"amount":160}}],"space":"cave"}"#
        let back = try? JSONDecoder().decode(EffectsSettings.self, from: Data(strange.utf8))
        expect(back?[.wide].on == true && back?[.wide]["amount"] == 160, "a known kind is read")
        expect(back?.items.count == EffectKind.allCases.count && back?.space == .hall, "unknown kind and space are dropped")
    }

    func offIsExact() {
        let x = noise(2000)
        expect(run(rack(EffectsSettings()), x) == x, "nothing on")
        var zero: [EffectKind: [String: Double]] = [:]
        for kind in EffectKind.allCases where kind.ordered { zero[kind] = kind == .wide ? ["amount": 100] : (kind == .bass ? ["gain": 0] : ["amount": 0]) }
        expect(run(rack(settings(zero)), x) == x, "every amount at nothing")
    }

    func extremesStaySafe() {
        let impulses: [Float] = (0..<3000).map { $0 % 500 < 2 ? 1 : 0 }
        let signals = [noise(1500), sine(1500, 997, 1), impulses]
        for kind in EffectKind.allCases where kind.ordered {
            let r = rack(EffectsSettings())
            let controls = kind.controls
            for corner in 0..<(1 << controls.count) {
                var values: [String: Double] = [:]
                for (i, c) in controls.enumerated() { values[c.id] = corner >> i & 1 == 1 ? c.range.upperBound : c.range.lowerBound }
                r.apply(settings([kind: values], space: ReverbSpace.allCases[corner % ReverbSpace.allCases.count]), ownReverb: nil)
                let y = run(r, signals[corner % 3])
                expect(y.allSatisfy { $0.isFinite && abs($0) <= 1 }, "\(kind.rawValue) corner \(corner)")
            }
            r.apply(settings([kind: [:]]), ownReverb: nil)
            var bad = noise(1000, 0.5)
            bad[100] = .nan; bad[201] = .infinity
            _ = run(r, bad)
            expect(run(r, noise(1000, 0.5)).allSatisfy { $0.isFinite && abs($0) <= 1 }, "\(kind.rawValue) after a NaN")
        }
    }

    /// Time to fall 60 dB, from the energy left after each moment (-5 to -25 dB, times three).
    private func decayTime(_ y: [Float], rate: Double) -> Double {
        var left = [Double](repeating: 0, count: y.count / 2), sum = 0.0
        for f in stride(from: left.count - 1, through: 1, by: -1) { sum += Double(y[2 * f] * y[2 * f]) + Double(y[2 * f + 1] * y[2 * f + 1]); left[f] = sum }
        let total = left[1]
        let a = left.indices.first { $0 > 0 && left[$0] < total * 0.316 } ?? 0
        let b = left.indices.first { $0 > 0 && left[$0] < total * 0.00316 } ?? 0
        return Double(b - a) / rate * 3
    }

    func reverbDecays() {
        let rate = 22_050.0
        for length in [0.5, 2.0, 6.0] {
            let r = rack(settings([.reverb: ["amount": 100, "length": length]]), rate: rate)
            var x = [Float](repeating: 0, count: Int(rate * (length + 0.3)) * 2)
            x[0] = 0.8; x[1] = 0.8
            var y = run(r, x)
            y[0] = 0; y[1] = 0
            let t = decayTime(y, rate: rate)
            expect(abs(t - length) < 0.2 * length, "wanted \(length) s, measured \(t)")
            expect(power(y[(y.count - 2000)...]) < power(y[0..<Int(rate)]) * 1e-4, "dies away at \(length) s")
        }
    }

    func reverbTailIsSmooth() {
        for space in [ReverbSpace.room, .hall, .plate] {
            let r = rack(settings([.reverb: ["amount": 100, "length": 2, "bright": 100]], space: space))
            var x = [Float](repeating: 0, count: 80_000)
            x[0] = 0.8; x[1] = 0.8
            let y = run(r, x)
            var re = (0..<16_384).map { Double(y[2 * (19_200 + $0)]) }, im = [Double](repeating: 0, count: 16_384)
            let dev = (re.reduce(0) { $0 + $1 * $1 } / 16_384).squareRoot()
            let wide = Double(re.filter { abs($0) > dev }.count) / 16_384
            expect(wide > 0.24, "\(space.rawValue) echoes are dense: \(wide)")
            DSPMath.fft(&re, &im, inverse: false)
            var bins = (70..<1400).map { re[$0] * re[$0] + im[$0] * im[$0] }
            let peak = bins.max()!
            bins.sort()
            let mean = bins.reduce(0, +) / Double(bins.count)
            expect(peak < mean * 16, "\(space.rawValue) has no ringing mode: \(10 * log10(peak / mean)) dB")
        }
    }

    func switchingDoesNotClick() {
        let x = sine(96_000, 200, 0.4)
        let r = rack(EffectsSettings())
        var y = x
        var s = EffectsSettings()
        let changes: [() -> Void] = [
            { s[.wide].on = true; s[.bass].on = true },
            { s[.reverb].on = true; s[.echo].on = true },
            { s.move(.reverb, before: .bass) },
            { s.choose(.church) },
            { s[.tube].on = true; s[.chorus].on = true; s[.eightD].on = true },
            { s.move(.night, before: .tube); s[.night].on = true },
            { r.bypass = true },
            { r.bypass = false },
            { s.allOff() },
        ]
        y.withUnsafeMutableBufferPointer { p in
            for i in 0..<96 {
                if i % 10 == 5, i / 10 < changes.count { changes[i / 10](); r.apply(s, ownReverb: nil) }
                r.process(p.baseAddress! + i * 2000, frames: 1000)
            }
        }
        var worst: Float = 0
        for i in 2..<y.count { worst = max(worst, abs(y[i] - y[i - 2])) }
        expect(worst < 0.045, "largest step \(worst)")
    }

    func bypassReturnsTheInput() {
        let r = rack(settings([.reverb: [:], .tape: ["hiss": 50]]))
        let x = noise(4000, 0.5)
        expect(run(r, x) != x, "the effects are heard")
        r.bypass = true
        _ = run(r, x)
        expect(run(r, x) == x, "bypassed")
        r.bypass = false
        expect(run(r, x) != x, "and back")
    }

    func nightNarrowsTheRange() {
        func out(_ level: Float) -> Double {
            let y = run(rack(settings([.night: ["amount": 100]])), sine(24_000, 500, level))
            return 10 * log10(power(y[40_000...]))
        }
        let range = out(0.5) - out(0.01)
        expect(range < 34 - 10, "34 dB in, \(range) dB out")
    }

    func wideKeepsBassMono() {
        var x = sine(9600, 40, 0.4)
        for i in stride(from: 1, to: x.count, by: 2) { x[i] = -x[i] }
        let y = run(rack(settings([.wide: ["amount": 200, "low": 200]])), x)
        var side: [Float] = []
        for f in 4800..<9600 { side.append((y[2 * f] - y[2 * f + 1]) / 2) }
        expect(power(side[...]) < 0.01 * power(x[0...]), "bass in the side signal")
    }

    func eightDKeepsLoudness() {
        let rate = 22_050.0
        var x = noise(Int(rate * 4), 0.3)
        for i in stride(from: 1, to: x.count, by: 2) { x[i] = x[i - 1] }
        let y = run(rack(settings([.eightD: ["amount": 100, "time": 4]]), rate: rate), x)
        var worst = 0.0
        for start in stride(from: 4410, to: y.count - 4410, by: 4410) {
            worst = max(worst, abs(10 * log10(power(y[start..<start + 4410]) / power(x[start..<start + 4410]))))
        }
        expect(worst < 1.5, "off by \(worst) dB")
    }

    func blockSizeDoesNotMatter() {
        var all: [EffectKind: [String: Double]] = [:]
        for kind in EffectKind.allCases where kind.ordered { all[kind] = [:] }
        all[.tape] = ["wow": 50, "hiss": 30]
        let x = noise(4096, 0.3)
        let first = run(rack(settings(all)), x, block: 4096)
        for block in [1, 37, 512] { expect(run(rack(settings(all)), x, block: block) == first, "blocks of \(block)") }
    }

    func speedChangesLength() {
        for ratio in [0.5, 0.8, 1.25, 1.5] {
            for lock in [true, false] {
                let s = SpeedSource(ToneSource(frames: 14_000), speed: PlaybackSpeed(ratio: ratio, semitones: 0, keepsPitch: lock))
                let want = Int64((14_000 / ratio).rounded())
                expect(s.info.totalFrames == want && !s.info.transparent, "length at \(ratio)")
                let y = readAll(s)
                expect(Int64(y.count / 2) == want, "read \(y.count / 2) of \(want) at \(ratio)")
                var rises = 0
                for f in 2000..<(Int(want) - 2000) where y[2 * f] < 0 && y[2 * f + 2] >= 0 { rises += 1 }
                let hz = Double(rises) * 48_000 / Double(want - 4000)
                let expected = lock ? 440 : 440 * ratio
                expect(abs(hz - expected) < expected * 0.02, "\(hz) Hz, wanted \(expected) at \(ratio)")
                s.seek(to: want - 100)
                expect(readAll(s).count == 200, "the last 100 frames after a seek at \(ratio)")
            }
        }
    }

    func speedSeeksExactly() {
        let s = SpeedSource(ToneSource(frames: 20_000, ramp: true), speed: PlaybackSpeed(ratio: 1.25, semitones: 0, keepsPitch: false))
        let through = readAll(s)
        s.seek(to: 8000)
        let from = readAll(s)
        expect(from.count == through.count - 16_000, "length after a seek")
        expect(zip(through[16_000...], from).prefix(400).allSatisfy { abs(Int($0) - Int($1)) <= 1000 }, "same place")
    }

    func otherKeyKeepsLength() {
        let s = SpeedSource(ToneSource(frames: 24_000), speed: PlaybackSpeed(ratio: 1, semitones: 12, keepsPitch: true))
        let y = readAll(s)
        expect(y.count == 48_000, "same length")
        var rises = 0
        for f in 2000..<22_000 where y[2 * f] < 0 && y[2 * f + 2] >= 0 { rises += 1 }
        expect(abs(Double(rises) * 2.4 - 880) < 20, "an octave up: \(Double(rises) * 2.4)")
    }
}

func effectsTests() -> [(String, TestFn)] {
    let e = EffectsTests()
    return [("effects.settings", e.settingsSurvive), ("effects.offIsExact", e.offIsExact), ("effects.extremes", e.extremesStaySafe),
            ("effects.reverbDecay", e.reverbDecays), ("effects.reverbSmooth", e.reverbTailIsSmooth), ("effects.noClicks", e.switchingDoesNotClick),
            ("effects.bypass", e.bypassReturnsTheInput), ("effects.night", e.nightNarrowsTheRange), ("effects.wide", e.wideKeepsBassMono),
            ("effects.eightD", e.eightDKeepsLoudness), ("effects.blocks", e.blockSizeDoesNotMatter), ("effects.speedLength", e.speedChangesLength),
            ("effects.speedSeek", e.speedSeeksExactly), ("effects.speedKey", e.otherKeyKeepsLength)]
}
