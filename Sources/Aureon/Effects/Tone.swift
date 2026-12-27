import Foundation

/// A low shelf that turns itself down, rather than clip, when the boosted signal would not fit.
final class BassUnit: EffectUnit {
    private var shelf = (ToneFilter(), ToneFilter())
    private var db: Float = 0, hz: Float = 90
    private var last = SIMD2<Float>(-1, -1)
    private var peak: Float = 0

    override func reset() { shelf.0.clear(); shelf.1.clear(); peak = 0; last = [-1, -1] }

    override func update(_ v: EffectValues, snap: Bool) {
        let share = stepShare(0.02)
        db = snap || abs(v[0] - db) < 0.01 ? v[0] : db + (v[0] - db) * share
        hz = snap || abs(v[1] - hz) < 0.5 ? v[1] : hz + (v[1] - hz) * share
        if last != SIMD2(db, hz) {
            shelf.0.set(.lowShelf, Double(hz), sr, gain: Double(db))
            shelf.1.set(.lowShelf, Double(hz), sr, gain: Double(db))
            last = [db, hz]
        }
    }

    override func run(_ l: Samples, _ r: Samples, _ n: Int) {
        let release = Float(exp(-1 / (0.3 * sr)))
        for i in 0..<n {
            let a = shelf.0.run(l[i]), b = shelf.1.run(r[i])
            peak = max(abs(a), abs(b), peak * release)
            let g = peak > 0.89 ? 0.89 / peak : 1
            l[i] = a * g; r[i] = b * g
        }
    }
}

/// Soft saturation shared by the tube and the tape: an S curve, leaning to one side when `bias` is set, then its own tone.
class SaturationUnit: EffectUnit {
    private var over = (Oversampler(), Oversampler())
    private let oversample: Bool
    var drive: Float = 1, bias: Float = 0, level: Float = 1
    private var offset: Float = 0

    override init(sampleRate: Double) {
        oversample = sampleRate < 96_000
        super.init(sampleRate: sampleRate)
    }
    deinit { over.0.free(); over.1.free() }

    override func reset() { over.0.clear(); over.1.clear() }

    /// Sets the level so that a signal around -12 dBFS comes out about as loud as it went in.
    func shape(drive: Float, bias: Float) {
        self.drive = drive; self.bias = bias
        offset = tanhf(bias)
        level = 0.5 / (tanhf(drive * 0.25 + bias) - tanhf(-drive * 0.25 + bias))
    }

    func saturate(_ l: Samples, _ r: Samples, _ n: Int) {
        let d = drive, b = bias, k = level, o = offset
        func curve(_ x: Float) -> Float { (tanhf(d * x + b) - o) * k }
        if oversample {
            for i in 0..<n { l[i] = over.0.run(l[i], curve); r[i] = over.1.run(r[i], curve) }
        } else {
            for i in 0..<n { l[i] = curve(l[i]); r[i] = curve(r[i]) }
        }
    }
}

final class TubeUnit: SaturationUnit {
    private var amount: Float = 0, warm: Float = 0
    private var low = (ToneFilter(), ToneFilter()), high = (ToneFilter(), ToneFilter())
    private var lastWarm: Float = -1
    private var dcIn = SIMD2<Float>(), dcOut = SIMD2<Float>()

    override func reset() {
        super.reset()
        low.0.clear(); low.1.clear(); high.0.clear(); high.1.clear()
        dcIn = .zero; dcOut = .zero; lastWarm = -1
    }

    override func update(_ v: EffectValues, snap: Bool) {
        let share = stepShare(0.03)
        amount = snap ? v[0] / 100 : amount + (v[0] / 100 - amount) * share
        warm = snap || abs(v[1] / 100 - warm) < 0.001 ? v[1] / 100 : warm + (v[1] / 100 - warm) * share
        shape(drive: 0.2 + 4 * amount, bias: 0.3 * amount.squareRoot())
        if warm != lastWarm {
            low.0.set(.lowShelf, 220, sr, gain: Double(2.5 * warm)); low.1.set(.lowShelf, 220, sr, gain: Double(2.5 * warm))
            high.0.set(.highShelf, 4500, sr, gain: Double(-4 * warm)); high.1.set(.highShelf, 4500, sr, gain: Double(-4 * warm))
            lastWarm = warm
        }
    }

    override func run(_ l: Samples, _ r: Samples, _ n: Int) {
        saturate(l, r, n)
        // the lopsided curve leaves a constant offset behind
        let keep = 1 - pole(5)
        for i in 0..<n {
            let x = SIMD2(l[i], r[i])
            dcOut = x - dcIn + keep * dcOut
            dcIn = x
            if abs(dcOut.x) < 1e-20 { dcOut.x = 0 }
            if abs(dcOut.y) < 1e-20 { dcOut.y = 0 }
            l[i] = high.0.run(low.0.run(dcOut.x))
            r[i] = high.1.run(low.1.run(dcOut.y))
        }
    }
}

final class TapeUnit: SaturationUnit {
    private var amount: Float = 0, hiss: Float = 0
    private var wow = Glide()
    private var bump = (ToneFilter(), ToneFilter()), roll = (ToneFilter(), ToneFilter())
    private var lastAmount: Float = -1
    private var line: (DelayLine, DelayLine)
    private var slow = 0.0, fast = 0.0
    private var noise = NoiseSource(0x7A9E_0001)
    private var hissLow = SIMD2<Float>()

    override init(sampleRate: Double) {
        line = (DelayLine(Int(sampleRate * 0.012)), DelayLine(Int(sampleRate * 0.012)))
        super.init(sampleRate: sampleRate)
    }
    deinit { line.0.free(); line.1.free() }

    override func reset() {
        super.reset()
        bump.0.clear(); bump.1.clear(); roll.0.clear(); roll.1.clear(); line.0.clear(); line.1.clear()
        slow = 0; fast = 0; noise.reset(); hissLow = .zero; lastAmount = -1
    }

    override func update(_ v: EffectValues, snap: Bool) {
        let share = stepShare(0.03)
        amount = snap || abs(v[0] / 100 - amount) < 0.001 ? v[0] / 100 : amount + (v[0] / 100 - amount) * share
        wow.aim(v[1] / 100, stepShare(0.15), snap: snap)
        hiss = snap ? v[2] / 100 : hiss + (v[2] / 100 - hiss) * share
        if amount != lastAmount {
            shape(drive: 0.2 + 2 * amount, bias: 0)
            bump.0.set(.peak, 80, sr, gain: Double(2.5 * amount), q: 0.9); bump.1.set(.peak, 80, sr, gain: Double(2.5 * amount), q: 0.9)
            let top = 20_000 - 9000 * Double(amount)
            roll.0.set(.lowPass, top, sr, q: 0.6); roll.1.set(.lowPass, top, sr, q: 0.6)
            lastAmount = amount
        }
    }

    override func run(_ l: Samples, _ r: Samples, _ n: Int) {
        saturate(l, r, n)
        let ms = Float(sr / 1000)
        let slowStep = 2 * Double.pi * 0.5 / sr, fastStep = 2 * Double.pi * 6 / sr
        let tone = pole(1200)
        for i in 0..<n {
            let w = wow.next()
            slow += slowStep; if slow > 2 * Double.pi { slow -= 2 * Double.pi }
            fast += fastStep; if fast > 2 * Double.pi { fast -= 2 * Double.pi }
            let delay = 1 + w * ms * (2.1 + 2 * Float(sin(slow)) + 0.03 * Float(sin(fast)))
            line.0.push(roll.0.run(bump.0.run(l[i])))
            line.1.push(roll.1.run(bump.1.run(r[i])))
            var a = line.0.tap(delay), b = line.1.tap(delay)
            if hiss > 0 {
                // the low part is taken out, leaving a "sss" rather than a rumble
                let white = SIMD2(noise.bipolar(), noise.bipolar())
                hissLow += tone * (white - hissLow)
                a += (white.x - hissLow.x) * 0.012 * hiss
                b += (white.y - hissLow.y) * 0.012 * hiss
            }
            l[i] = a; r[i] = b
        }
    }
}
