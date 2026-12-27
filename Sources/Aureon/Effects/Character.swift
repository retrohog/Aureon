import Foundation

/// A record player: dust crackle and pops, rumble, a worn groove that loses the ends of the range, and a warped disc.
final class VinylUnit: EffectUnit {
    private var amount: Float = 0, wear: Float = 0
    private var warp = Glide()
    private var top = (ToneFilter(), ToneFilter()), bottom = (ToneFilter(), ToneFilter())
    private var lastWear: Float = -1
    private var line: (DelayLine, DelayLine)
    private var turn = 0.0
    private var noise = NoiseSource(0x51D3_0007)
    private var dust = SIMD2<Float>(), pop = SIMD2<Float>()
    private var click = (ToneFilter(), ToneFilter()), thump = (ToneFilter(), ToneFilter())
    private var rumbleA = SIMD2<Float>(), rumbleB = SIMD2<Float>()

    override init(sampleRate: Double) {
        line = (DelayLine(Int(sampleRate * 0.012)), DelayLine(Int(sampleRate * 0.012)))
        super.init(sampleRate: sampleRate)
        click.0.set(.peak, 2600, sampleRate, gain: 9, q: 0.8); click.1.set(.peak, 3100, sampleRate, gain: 9, q: 0.8)
        thump.0.set(.lowPass, 900, sampleRate); thump.1.set(.lowPass, 900, sampleRate)
    }
    deinit { line.0.free(); line.1.free() }

    override func reset() {
        line.0.clear(); line.1.clear(); top.0.clear(); top.1.clear(); bottom.0.clear(); bottom.1.clear()
        click.0.clear(); click.1.clear(); thump.0.clear(); thump.1.clear()
        noise.reset(); turn = 0; dust = .zero; pop = .zero; rumbleA = .zero; rumbleB = .zero; lastWear = -1
    }

    override func update(_ v: EffectValues, snap: Bool) {
        let share = stepShare(0.03)
        amount = snap ? v[0] / 100 : amount + (v[0] / 100 - amount) * share
        wear = snap || abs(v[1] / 100 - wear) < 0.001 ? v[1] / 100 : wear + (v[1] / 100 - wear) * share
        warp.aim(v[2] / 100, stepShare(0.15), snap: snap)
        if wear != lastWear {
            let high = 20_000 * pow(0.3, Double(wear)), low = 15 + 120 * Double(wear)
            top.0.set(.lowPass, high, sr); top.1.set(.lowPass, high, sr)
            bottom.0.set(.highPass, low, sr); bottom.1.set(.highPass, low, sr)
            lastWear = wear
        }
    }

    override func run(_ l: Samples, _ r: Samples, _ n: Int) {
        let ms = Float(sr / 1000)
        let step = 2 * Double.pi * (100.0 / 3 / 60) / sr
        let ticks = amount * Float(28 / sr), pops = amount * Float(0.6 / sr)
        // a tick lasts as long at every sample rate
        let dustKeep = Float(exp(-1 / (0.00012 * sr))), popKeep = Float(exp(-1 / (0.0012 * sr)))
        let rumble = pole(35)
        let rumbleGain = (0.3 * amount + 0.7 * wear) * 0.05 * Float((sr / 48_000).squareRoot())
        for i in 0..<n {
            let w = warp.next()
            turn += step; if turn > 2 * Double.pi { turn -= 2 * Double.pi }
            let delay = 1 + w * ms * (2.6 + 2.5 * Float(sin(turn)))
            line.0.push(l[i]); line.1.push(r[i])
            var a = bottom.0.run(top.0.run(line.0.tap(delay)))
            var b = bottom.1.run(top.1.run(line.1.tap(delay)))
            if noise.unit() < ticks {
                let size = noise.unit(), side = noise.unit()
                dust += SIMD2(1 - 0.7 * side, 0.3 + 0.7 * side) * ((noise.unit() < 0.5 ? -0.14 : 0.14) * size * size * size)
            }
            if noise.unit() < pops {
                let side = noise.unit()
                pop += SIMD2(1 - 0.5 * side, 0.5 + 0.5 * side) * (noise.unit() < 0.5 ? -0.28 : 0.28)
            }
            let white = SIMD2(noise.bipolar(), noise.bipolar())
            rumbleA += rumble * (white - rumbleA)
            rumbleB += rumble * (rumbleA - rumbleB)
            a += click.0.run(dust.x * (1 + white.x)) + thump.0.run(pop.x) + rumbleB.x * rumbleGain
            b += click.1.run(dust.y * (1 + white.y)) + thump.1.run(pop.y) + rumbleB.y * rumbleGain
            dust *= dustKeep; pop *= popKeep
            if abs(dust.x) + abs(dust.y) < 1e-12 { dust = .zero }
            if abs(pop.x) + abs(pop.y) < 1e-12 { pop = .zero }
            l[i] = a; r[i] = b
        }
    }
}

/// Fewer bits and a lower sample rate, filtered on the way in and out so it sounds soft rather than broken.
final class LofiUnit: EffectUnit {
    private var mix = Glide()
    private var bits: Float = 11, rate: Float = 16
    private var last: Float = -1
    private var before = (ToneFilter(), ToneFilter()), after = (ToneFilter(), ToneFilter())
    private var clock = 1.0
    private var held = SIMD2<Float>()

    override func reset() {
        before.0.clear(); before.1.clear(); after.0.clear(); after.1.clear()
        clock = 1; held = .zero; last = -1
    }

    override func update(_ v: EffectValues, snap: Bool) {
        mix.aim(v[0] / 100, stepShare(0.02), snap: snap)
        bits = v[1].rounded()
        rate = snap || abs(v[2] - rate) < 0.05 ? v[2] : rate + (v[2] - rate) * stepShare(0.03)
        if rate != last {
            let hz = Double(rate) * 1000
            before.0.set(.lowPass, hz * 0.45, sr); before.1.set(.lowPass, hz * 0.45, sr)
            after.0.set(.lowPass, hz * 0.55, sr); after.1.set(.lowPass, hz * 0.55, sr)
            last = rate
        }
    }

    override func run(_ l: Samples, _ r: Samples, _ n: Int) {
        let step = min(1, Double(rate) * 1000 / sr)
        let q = powf(2, bits - 1)
        for i in 0..<n {
            let m = mix.next()
            let a = before.0.run(l[i]), b = before.1.run(r[i])
            clock += step
            if clock >= 1 {
                clock -= 1
                held = SIMD2((a * q).rounded() / q, (b * q).rounded() / q)
            }
            l[i] += (after.0.run(held.x) - l[i]) * m
            r[i] += (after.1.run(held.y) - r[i]) * m
        }
    }
}

/// A small mono speaker fed by a weak station: telephone-like range, a little distortion and static.
final class RadioUnit: EffectUnit {
    private var mix = Glide()
    private var static_: Float = 0
    private var high = (ToneFilter(), ToneFilter()), low = (ToneFilter(), ToneFilter())
    private var noise = NoiseSource(0x0AD1_0003)
    private var crack: Float = 0

    override init(sampleRate: Double) {
        super.init(sampleRate: sampleRate)
        high.0.set(.highPass, 300, sampleRate); high.1.set(.highPass, 300, sampleRate)
        low.0.set(.lowPass, 3400, sampleRate); low.1.set(.lowPass, 3400, sampleRate)
    }

    override func reset() { high.0.clear(); high.1.clear(); low.0.clear(); low.1.clear(); noise.reset(); crack = 0 }

    override func update(_ v: EffectValues, snap: Bool) {
        mix.aim(v[0] / 100, stepShare(0.02), snap: snap)
        static_ = snap ? v[1] / 100 : static_ + (v[1] / 100 - static_) * stepShare(0.03)
    }

    override func run(_ l: Samples, _ r: Samples, _ n: Int) {
        let often = Float(6 / sr), keep = Float(exp(-1 / (0.0005 * sr)))
        // white noise spreads over half the sample rate, of which the speaker passes a fixed slice
        let hissGain = static_ * 0.05 * Float((sr / 48_000).squareRoot())
        for i in 0..<n {
            let m = mix.next()
            var v = tanhf(high.0.run(0.5 * (l[i] + r[i])) * 2.4) * 0.5
            if noise.unit() < often * static_ { crack = noise.bipolar() * 0.3 }
            v += noise.bipolar() * hissGain + crack * noise.bipolar() * static_
            crack *= keep
            if abs(crack) < 1e-12 { crack = 0 }
            v = low.1.run(low.0.run(high.1.run(v))) * 1.6
            l[i] += (v - l[i]) * m
            r[i] += (v - r[i]) * m
        }
    }
}
