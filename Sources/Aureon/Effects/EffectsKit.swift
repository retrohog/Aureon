import Foundation

/// Effects work in steps of this many frames: settings are read and filters recomputed only on a step boundary,
/// counted from the start of the stream, so the sound does not depend on how the callback cuts it into blocks.
let effectStep = 32

typealias Samples = UnsafeMutablePointer<Float>
/// The controls of one effect, in the order of `EffectKind.controls`.
typealias EffectValues = SIMD8<Float>

/// One effect on a stereo pair. Built on the control thread; everything else runs on the audio thread.
class EffectUnit {
    let sr: Double
    init(sampleRate: Double) { sr = sampleRate }
    /// Forgets all sound, so nothing old is heard when the effect comes back.
    func reset() {}
    /// Called on every step boundary. `snap` jumps to the values instead of gliding.
    func update(_ v: EffectValues, snap: Bool) {}
    /// At most `effectStep` frames, in place.
    func run(_ l: Samples, _ r: Samples, _ n: Int) {}

    /// The share of the way to a new value covered in one step, for a time constant in seconds.
    func stepShare(_ seconds: Double) -> Float { Float(1 - exp(-Double(effectStep) / (seconds * sr))) }
    /// One-pole low-pass coefficient.
    func pole(_ hz: Double) -> Float { Float(1 - exp(-2 * Double.pi * min(hz, sr * 0.49) / sr)) }
}

func zeroed(_ n: Int) -> Samples {
    let p = Samples.allocate(capacity: n)
    p.initialize(repeating: 0, count: n)
    return p
}

/// A value that moves in a straight line over each step towards where it was last aimed.
struct Glide {
    private(set) var value: Float = 0
    private var inc: Float = 0

    mutating func aim(_ target: Float, _ share: Float, snap: Bool) {
        if snap { value = target; inc = 0; return }
        // lands exactly, so that a control at rest costs nothing to compare
        if abs(target - value) < 1e-5 { value = target; inc = 0 } else { inc = (target - value) * share / Float(effectStep) }
    }
    @inline(__always) mutating func next() -> Float { value += inc; return value }
}

struct ToneFilter {
    private var c = BiquadSection()
    private var z1 = 0.0, z2 = 0.0

    mutating func set(_ kind: EQFilter.Kind, _ hz: Double, _ sr: Double, gain: Double = 0, q: Double = 0.707) {
        c = BiquadSection.coefficients(EQFilter(kind: kind, fc: min(hz, sr * 0.45), gainDB: gain, q: q), sampleRate: sr) ?? BiquadSection()
    }
    mutating func clear() { z1 = 0; z2 = 0 }

    @inline(__always) mutating func run(_ x: Float) -> Float {
        let v = Double(x), y = c.b0 * v + z1
        z1 = c.b1 * v - c.a1 * y + z2
        z2 = c.b2 * v - c.a2 * y
        // denormals in a ringing-out filter cost many times the normal price
        if abs(z1) < 1e-25 { z1 = 0 }
        if abs(z2) < 1e-25 { z2 = 0 }
        return Float(y)
    }
}

@inline(__always) func lowPass(_ state: inout Float, _ x: Float, _ a: Float) -> Float {
    state += a * (x - state)
    if abs(state) < 1e-20 { state = 0 }
    return state
}

/// A ring of past samples. `tap(d)` is the sample written `d` writes ago, 0 being the newest.
struct DelayLine {
    private let p: Samples
    private let mask: Int
    private var w = 0

    init(_ frames: Int) {
        var n = 16
        while n < frames + 4 { n <<= 1 }
        p = zeroed(n); mask = n - 1
    }
    func free() { p.deallocate() }
    mutating func clear() { p.update(repeating: 0, count: mask + 1); w = 0 }

    @inline(__always) mutating func push(_ x: Float) { w = (w &+ 1) & mask; p[w] = x }
    @inline(__always) func tap(_ d: Int) -> Float { p[(w &- d) & mask] }
    /// 4-point interpolation; `d` must be at least 1. Linear interpolation would dull the treble as the delay moves.
    @inline(__always) func tap(_ d: Float) -> Float {
        let i = Int(d), t = d - Float(i)
        let a = tap(i - 1), b = tap(i), c = tap(i + 1), e = tap(i + 2)
        return b + 0.5 * t * (c - a + t * (2 * a - 5 * b + 4 * c - e + t * (3 * (b - c) + e - a)))
    }
}

/// xorshift: repeatable noise, so a stream sounds the same every time.
struct NoiseSource {
    private let seed: UInt32
    private var s: UInt32
    init(_ seed: UInt32) { self.seed = seed; s = seed }
    mutating func reset() { s = seed }
    /// 0 up to 1.
    @inline(__always) mutating func unit() -> Float {
        s ^= s << 13; s ^= s >> 17; s ^= s << 5
        return Float(s >> 8) * (1 / 16_777_216)
    }
    /// -1 up to 1.
    @inline(__always) mutating func bipolar() -> Float { unit() * 2 - 1 }
}

/// Twice the rate and back through a 63-tap half-band filter, so distortion does not fold back into the audible range.
struct Oversampler {
    private static let half = 32
    private let taps: Samples
    private var up: Samples, even: Samples, odd: Samples
    private var i = 0

    init() {
        let h = Self.half
        taps = zeroed(h)
        func bessel(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0
            for k in 1..<30 { term *= (x / 2 / Double(k)) * (x / 2 / Double(k)); sum += term }
            return sum
        }
        var total = 0.0
        for j in 0..<h {
            let n = Double(2 * j - 31), w = bessel(8 * (1 - (n / 32) * (n / 32)).squareRoot()) / bessel(8)
            let v = sin(Double.pi * n / 2) / (Double.pi * n) * w
            taps[j] = Float(v); total += v
        }
        for j in 0..<h { taps[j] *= Float(0.5 / total) }
        // each history is stored twice over, so a run of past samples is always contiguous
        up = zeroed(2 * h); even = zeroed(2 * h); odd = zeroed(2 * h)
    }
    func free() { taps.deallocate(); up.deallocate(); even.deallocate(); odd.deallocate() }
    mutating func clear() {
        up.update(repeating: 0, count: 2 * Self.half); even.update(repeating: 0, count: 2 * Self.half); odd.update(repeating: 0, count: 2 * Self.half)
        i = 0
    }

    @inline(__always) mutating func run(_ x: Float, _ shape: (Float) -> Float) -> Float {
        let h = Self.half
        i = (i &+ h - 1) % h
        up[i] = x; up[i + h] = x
        var a: Float = 0
        for j in 0..<h { a += taps[j] * up[i + j] }
        let e = shape(2 * a), o = shape(up[i + 15])
        even[i] = e; even[i + h] = e; odd[i] = o; odd[i + h] = o
        var y: Float = 0
        for j in 0..<h { y += taps[j] * even[i + j] }
        return y + 0.5 * odd[i + 16]
    }
}
