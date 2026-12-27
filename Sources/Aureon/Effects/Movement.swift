import Foundation

/// Repeats that get darker each time, swinging a little from side to side.
final class EchoUnit: EffectUnit {
    private var line: (DelayLine, DelayLine)
    private var wet = Glide()
    private var time = Glide()
    private var repeats: Float = 0.4
    private var soft = SIMD2<Float>(), thin = SIMD2<Float>()

    override init(sampleRate: Double) {
        line = (DelayLine(Int(sampleRate * 1.25)), DelayLine(Int(sampleRate * 1.25)))
        super.init(sampleRate: sampleRate)
    }
    deinit { line.0.free(); line.1.free() }

    override func reset() { line.0.clear(); line.1.clear(); soft = .zero; thin = .zero }

    override func update(_ v: EffectValues, snap: Bool) {
        wet.aim(v[0] / 100, stepShare(0.02), snap: snap)
        time.aim(Float(Double(v[1]) * sr / 1000), stepShare(0.15), snap: snap)
        repeats = snap ? v[2] / 100 : repeats + (v[2] / 100 - repeats) * stepShare(0.03)
    }

    override func run(_ l: Samples, _ r: Samples, _ n: Int) {
        let dull = pole(3200), thinner = pole(120)
        for i in 0..<n {
            let a = wet.next(), d = time.next()
            let e = SIMD2(line.0.tap(d - 1), line.1.tap(d - 1))
            soft += dull * (e - soft)
            thin += thinner * (soft - thin)
            var back = (soft - thin) * repeats
            if abs(back.x) < 1e-15 { back.x = 0 }
            if abs(back.y) < 1e-15 { back.y = 0 }
            line.0.push(l[i] + 0.35 * back.x + 0.65 * back.y)
            line.1.push(0.7 * r[i] + 0.65 * back.x + 0.35 * back.y)
            l[i] += a * e.x
            r[i] += a * e.y
        }
    }
}

/// Three slightly detuned copies per side.
final class ChorusUnit: EffectUnit {
    private var line: (DelayLine, DelayLine)
    private var mix = Glide()
    private var rate: Float = 0.8
    private var angle = 0.0
    private var voices = (Glide(), Glide(), Glide(), Glide(), Glide(), Glide())

    override init(sampleRate: Double) {
        line = (DelayLine(Int(sampleRate * 0.03)), DelayLine(Int(sampleRate * 0.03)))
        super.init(sampleRate: sampleRate)
    }
    deinit { line.0.free(); line.1.free() }

    override func reset() { line.0.clear(); line.1.clear(); angle = 0 }

    override func update(_ v: EffectValues, snap: Bool) {
        mix.aim(v[0] / 100, stepShare(0.02), snap: snap)
        rate = snap ? v[1] : rate + (v[1] - rate) * stepShare(0.05)
        angle += 2 * Double.pi * Double(rate) * Double(effectStep) / sr
        if angle > 2 * Double.pi * 1000 { angle -= 2 * Double.pi * 1000 }
        // the sweep narrows as it speeds up, so the pitch never wavers badly
        let depth = min(0.004, 0.0016 / Double(max(0.1, rate)))
        func at(_ base: Double, _ shift: Double) -> Float { Float((base + depth * sin(angle + shift)) * sr) }
        let third = 2 * Double.pi / 3
        voices.0.aim(at(0.011, 0), 1, snap: snap); voices.1.aim(at(0.015, third), 1, snap: snap); voices.2.aim(at(0.019, 2 * third), 1, snap: snap)
        voices.3.aim(at(0.012, 1.57), 1, snap: snap); voices.4.aim(at(0.016, third + 1.57), 1, snap: snap); voices.5.aim(at(0.020, 2 * third + 1.57), 1, snap: snap)
    }

    override func run(_ l: Samples, _ r: Samples, _ n: Int) {
        for i in 0..<n {
            let a = mix.next()
            line.0.push(l[i]); line.1.push(r[i])
            let x = line.0.tap(voices.0.next()) + line.0.tap(voices.1.next()) + line.0.tap(voices.2.next())
            let y = line.1.tap(voices.3.next()) + line.1.tap(voices.4.next()) + line.1.tap(voices.5.next())
            let dry = 1 - 0.3 * a, wet = 0.42 * a
            l[i] = l[i] * dry + x * wet
            r[i] = r[i] * dry + y * wet
        }
    }
}

/// The sound circles the head: loudness, arrival time and treble follow where it is. The bass stays in the middle.
final class EightDUnit: EffectUnit {
    private var line: (DelayLine, DelayLine)
    private var amount: Float = 0, seconds: Float = 10
    private var angle = 0.0
    private var side = Glide(), behind = Glide()
    private var bass = SIMD2<Float>(), shade = SIMD2<Float>()

    override init(sampleRate: Double) {
        line = (DelayLine(Int(sampleRate * 0.002)), DelayLine(Int(sampleRate * 0.002)))
        super.init(sampleRate: sampleRate)
    }
    deinit { line.0.free(); line.1.free() }

    override func reset() { line.0.clear(); line.1.clear(); angle = 0; bass = .zero; shade = .zero }

    override func update(_ v: EffectValues, snap: Bool) {
        amount = snap ? v[0] / 100 : amount + (v[0] / 100 - amount) * stepShare(0.05)
        seconds = snap ? v[1] : seconds + (v[1] - seconds) * stepShare(0.1)
        angle += 2 * Double.pi * Double(effectStep) / (Double(max(1, seconds)) * sr)
        if angle > 2 * Double.pi { angle -= 2 * Double.pi }
        side.aim(Float(sin(angle)) * amount * 0.85, 1, snap: snap)
        behind.aim(Float(max(0, -cos(angle))) * amount, 1, snap: snap)
    }

    override func run(_ l: Samples, _ r: Samples, _ n: Int) {
        let split = pole(120), shadow = pole(3500)
        let longest = Float(0.0006 * sr)
        for i in 0..<n {
            let p = side.next(), back = behind.next()
            let x = SIMD2(l[i], r[i])
            bass += split * (x - bass)
            let high = x - bass
            let mid = (high.x + high.y) * 0.5, wide = (high.x - high.y) * 0.5
            let turn = (p + 1) * Float.pi / 4
            var ear = SIMD2(cosf(turn), sinf(turn)) * (1.41421356 * mid)
            line.0.push(ear.x + wide); line.1.push(ear.y - wide)
            ear = SIMD2(line.0.tap(1 + longest * max(0, p)), line.1.tap(1 + longest * max(0, -p)))
            shade += shadow * (ear - shade)
            // the far ear loses treble, and so do both when the sound is behind
            let dull = SIMD2(0.5 * max(0, p) + 0.45 * back, 0.5 * max(0, -p) + 0.45 * back)
            let out = ear + (shade - ear) * dull
            let lift = 1 + 0.12 * back
            let centre = (bass.x + bass.y) * 0.5, spread = (bass.x - bass.y) * 0.5 * (1 - amount)
            l[i] = centre + spread + out.x * lift
            r[i] = centre - spread + out.y * lift
        }
    }
}

/// Mid/side width. The bass is kept in the middle, where speakers and records want it.
final class WideUnit: EffectUnit {
    private var width = Glide()
    private var cut = ToneFilter()
    private var hz: Float = 0

    override func reset() { cut.clear(); hz = 0 }

    override func update(_ v: EffectValues, snap: Bool) {
        width.aim(v[0] / 100, stepShare(0.02), snap: snap)
        let new = snap || abs(v[1] - hz) < 0.5 ? v[1] : hz + (v[1] - hz) * stepShare(0.03)
        if new != hz { cut.set(.highPass, Double(new), sr); hz = new }
    }

    override func run(_ l: Samples, _ r: Samples, _ n: Int) {
        for i in 0..<n {
            let w = width.next()
            let mid = (l[i] + r[i]) * 0.5, side = cut.run((l[i] - r[i]) * 0.5) * w
            let level = 1 / (1 + 0.15 * max(0, w - 1))
            l[i] = (mid + side) * level
            r[i] = (mid - side) * level
        }
    }
}

/// A gentle compressor for listening quietly: loud parts come down and quiet ones up. Both channels move together.
final class NightUnit: EffectUnit {
    private var amount: Float = 0, lift: Float = 0
    private var power: Float = 0
    private var db: Float = 0
    private var gain = Glide()

    override func reset() { power = 0; db = 0 }

    override func update(_ v: EffectValues, snap: Bool) {
        amount = snap ? v[0] / 100 : amount + (v[0] / 100 - amount) * stepShare(0.03)
        lift = snap ? v[1] : lift + (v[1] - lift) * stepShare(0.03)
        let level = 10 * log10f(power + 1e-12)
        // soft knee of 10 dB around the threshold
        let over = level + 26, knee: Float = 10
        let above = over >= knee / 2 ? over : (over <= -knee / 2 ? 0 : (over + knee / 2) * (over + knee / 2) / (2 * knee))
        let ratio = 1 + 3 * amount
        let target = lift * amount - above * (1 - 1 / ratio)
        if snap {
            db = lift * amount
        } else {
            db += (target - db) * stepShare(target < db ? 0.02 : 0.6)
        }
        gain.aim(powf(10, db / 20), 1, snap: snap)
    }

    override func run(_ l: Samples, _ r: Samples, _ n: Int) {
        let rms = pole(1 / (2 * Double.pi * 0.05))
        for i in 0..<n {
            power += rms * (max(l[i] * l[i], r[i] * r[i]) - power)
            let g = gain.next()
            l[i] *= g; r[i] *= g
        }
        if power < 1e-20 { power = 0 }
    }
}
