import Foundation

/// A feedback delay network: delay lines that feed each other through an orthogonal (Hadamard) matrix, behind all-pass
/// diffusers, with early reflections that differ per space. "Open your own" swaps the whole network for a convolution.
final class ReverbUnit: EffectUnit {
    /// Shortest and longest delay line in ms, per `ReverbSpace` (the last is unused: `own` has no network).
    private static let lineRange: [(Double, Double)] = [(15, 49), (13, 43), (29, 83), (41, 127), (53, 151), (13, 61), (29, 83)]
    /// Early reflections per space: time in ms, then gain to the left and to the right ear.
    private static let echoes: [[(Double, Float, Float)]] = [
        [(2.9, 0.34, 0.10), (4.3, 0.08, 0.32), (7.1, 0.26, 0.14), (9.7, 0.12, 0.24), (13.3, 0.18, 0.08), (17.9, 0.07, 0.16)],
        [(7.3, 0.30, 0.09), (11.9, 0.10, 0.30), (19.1, 0.22, 0.12), (26.3, 0.08, 0.22), (33.7, 0.16, 0.10), (43.1, 0.09, 0.14)],
        [(12.7, 0.26, 0.08), (21.1, 0.09, 0.25), (29.9, 0.19, 0.11), (41.3, 0.08, 0.18), (57.7, 0.13, 0.09), (76.9, 0.07, 0.11)],
        [(23.3, 0.20, 0.07), (37.1, 0.08, 0.20), (52.9, 0.15, 0.09), (71.3, 0.07, 0.14), (94.7, 0.11, 0.07), (118.9, 0.06, 0.09)],
        [(43.0, 0.22, 0.06), (79.0, 0.07, 0.20), (113.0, 0.14, 0.09), (241.0, 0.34, 0.10), (397.0, 0.08, 0.25), (619.0, 0.15, 0.13)],
        [],
        [],
    ]
    private static let diffuserMs = [4.77, 3.59, 12.73, 9.31]
    private static let tapCount = 6

    private let n: Int
    private let ownIndex = ReverbSpace.allCases.firstIndex(of: .own)!
    private let lines: UnsafeMutablePointer<DelayLine>
    private let lengths: UnsafeMutablePointer<Int>              // [space * n + line]
    private let damp: Samples, gain: Samples, treble: Samples, state: Samples, mixed: Samples
    private let wobble: UnsafeMutablePointer<Glide>
    private let angle: UnsafeMutablePointer<Double>
    private let diffusers: UnsafeMutablePointer<DelayLine>      // 4 left, then 4 right
    private let diffuserLength: UnsafeMutablePointer<Int>
    private var pre: (DelayLine, DelayLine)
    private let tapTime: UnsafeMutablePointer<Int>
    private let tapGain: UnsafeMutablePointer<SIMD2<Float>>
    private var cut = (ToneFilter(), ToneFilter())
    private var lastCut: Float = 0

    // the shape in use and the one being faded to
    private var space = 2, nextSpace = 2
    private var preDelay = 0, nextPreDelay = 0
    private var cross: Float = 1

    private var amount = Glide()
    private var seconds: Float = 2, bright: Float = 0.6, low: Float = 150
    private var input: Float = 0
    private var diffusion: Float = 0.7

    // own impulse response
    private let store = RCUBox<ConvolutionProcessor>()
    private var loaded: PreparedIR?                              // control thread
    private let version = Atomic<Int>(0)
    private var seen = 0
    private var ownMix = Glide()
    private var wantsOwn = false
    private let block = zeroed(effectStep * 2)

    override init(sampleRate: Double) {
        n = sampleRate > 96_000 ? 8 : 16
        let spaces = Self.lineRange.count
        lines = .allocate(capacity: n); lengths = .allocate(capacity: spaces * n)
        for i in 0..<n { (lines + i).initialize(to: DelayLine(Int(sampleRate * 0.17))) }
        func prime(_ x: Int) -> Int {
            var p = x | 1
            while true {
                var d = 3, ok = true
                while d * d <= p { if p % d == 0 { ok = false; break }; d += 2 }
                if ok { return p }
                p += 2
            }
        }
        for (s, range) in Self.lineRange.enumerated() {
            var last = 0
            for i in 0..<n {
                let ms = range.0 * pow(range.1 / range.0, Double(i) / Double(n - 1))
                last = prime(max(last + 2, Int(ms * sampleRate / 1000)))
                lengths[s * n + i] = last
            }
        }
        damp = zeroed(n); gain = zeroed(n); treble = zeroed(n); state = zeroed(n); mixed = zeroed(n)
        wobble = .allocate(capacity: n); wobble.initialize(repeating: Glide(), count: n)
        angle = .allocate(capacity: n); angle.initialize(repeating: 0, count: n)
        diffusers = .allocate(capacity: 8); diffuserLength = .allocate(capacity: 8)
        for i in 0..<8 {
            diffuserLength[i] = max(2, Int(Self.diffuserMs[i % 4] * (i < 4 ? 1 : 1.07) * sampleRate / 1000))
            (diffusers + i).initialize(to: DelayLine(diffuserLength[i]))
        }
        pre = (DelayLine(Int(sampleRate * 0.8)), DelayLine(Int(sampleRate * 0.8)))
        let taps = spaces * Self.tapCount
        tapTime = .allocate(capacity: taps); tapGain = .allocate(capacity: taps)
        tapTime.initialize(repeating: 0, count: taps); tapGain.initialize(repeating: .zero, count: taps)
        for (s, list) in Self.echoes.enumerated() {
            for (i, t) in list.enumerated() {
                tapTime[s * Self.tapCount + i] = Int(t.0 * sampleRate / 1000)
                tapGain[s * Self.tapCount + i] = SIMD2(t.1, t.2)
            }
        }
        super.init(sampleRate: sampleRate)
    }

    deinit {
        for i in 0..<n { lines[i].free() }
        for i in 0..<8 { diffusers[i].free() }
        pre.0.free(); pre.1.free()
        lines.deallocate(); lengths.deallocate(); wobble.deallocate(); angle.deallocate()
        diffusers.deallocate(); diffuserLength.deallocate(); tapTime.deallocate(); tapGain.deallocate()
        for p in [damp, gain, treble, state, mixed, block] { p.deallocate() }
    }

    /// Control thread. The same response again keeps the running convolution and its tail.
    func load(_ ir: PreparedIR?) {
        guard ir !== loaded else { return }
        loaded = ir
        store.publish(ir.map { ConvolutionProcessor(ir: $0, channels: 2) })
        version.add(1, ordering: .sequentiallyConsistent)
    }

    override func reset() {
        for i in 0..<n { lines[i].clear(); damp[i] = 0; angle[i] = Double(i) * 2.399 }
        for i in 0..<8 { diffusers[i].clear() }
        pre.0.clear(); pre.1.clear(); cut.0.clear(); cut.1.clear()
        lastCut = 0; cross = 1
        // a convolution has its own history that cannot be cleared here; its old tail has faded with the effect
    }

    override func update(_ v: EffectValues, snap: Bool) {
        let share = stepShare(0.02)
        amount.aim(v[0] / 100, share, snap: snap)
        seconds = snap ? v[1] : seconds + (v[1] - seconds) * share
        bright = snap ? v[2] / 100 : bright + (v[2] / 100 - bright) * share
        low = snap || abs(v[4] - low) < 0.5 ? v[4] : low + (v[4] - low) * share
        if low != lastCut {
            cut.0.set(.highPass, Double(low), sr); cut.1.set(.highPass, Double(low), sr)
            lastCut = low
        }
        let asked = Int(v[5])
        wantsOwn = asked == ownIndex
        let wantedSpace = wantsOwn ? nextSpace : asked
        let wantedPre = Int(Double(v[3]) * sr / 1000)
        if snap {
            space = wantedSpace; nextSpace = wantedSpace; preDelay = wantedPre; nextPreDelay = wantedPre; cross = 1
            seen = version.load(ordering: .sequentiallyConsistent)
        } else if cross >= 1, wantedSpace != nextSpace || wantedPre != nextPreDelay {
            space = nextSpace; preDelay = nextPreDelay
            nextSpace = wantedSpace; nextPreDelay = wantedPre; cross = 0
        }
        // a new response comes in only after the old one has faded out
        let latest = version.load(ordering: .sequentiallyConsistent)
        if ownMix.value < 0.001 { seen = latest }
        ownMix.aim(wantsOwn && seen == latest ? 1 : 0, stepShare(0.015), snap: snap)

        diffusion = nextSpace == 5 ? 0.76 : 0.68
        var mean = 0.0
        let t60 = Double(max(0.1, seconds)), high = t60 * Double(0.18 + 0.75 * bright)
        for i in 0..<n {
            let d = Double(lengths[nextSpace * n + i]) / sr
            let g = pow(10, -3 * d / t60)
            gain[i] = Float(g)
            treble[i] = Float(pow(10, -3 * d / high) / g)
            mean += g
            angle[i] += 2 * Double.pi * (0.13 + 0.047 * Double(i)) * Double(effectStep) / sr
            wobble[i].aim(Float(sin(angle[i]) * 0.00012 * sr), 1, snap: snap)
        }
        mean /= Double(n)
        // keeps the total loudness of the tail about the same whatever its length
        input = Float((max(0.0005, 1 - mean * mean) * 2 / Double(n)).squareRoot())
    }

    @inline(__always) private func diffuse(_ first: Int, _ x: Float) -> Float {
        var v = x
        for i in first..<(first + 4) {
            let g = i - first < 2 ? diffusion : diffusion - 0.1
            let d = diffusers[i].tap(diffuserLength[i] - 1)
            let y = d - g * v
            diffusers[i].push(v + g * y)
            v = y
        }
        return v
    }

    private func early(_ space: Int, _ delay: Int) -> (Float, Float) {
        var l: Float = 0, r: Float = 0
        for i in (space * Self.tapCount)..<((space + 1) * Self.tapCount) {
            let at = delay + tapTime[i], g = tapGain[i]
            l += pre.0.tap(at) * g.x; r += pre.1.tap(at) * g.y
        }
        return (l, r)
    }

    override func run(_ l: Samples, _ r: Samples, _ frames: Int) {
        let damping = pole(1800 + 7000 * Double(bright))
        let crossStep = Float(1 / (0.12 * sr))
        let ownOn = wantsOwn || ownMix.value > 0
        if ownOn {
            // the convolution runs on a copy: its one block of delay belongs to the reverberation alone
            var c = cut
            for f in 0..<frames { block[2 * f] = c.0.run(l[f]); block[2 * f + 1] = c.1.run(r[f]) }
            _ = store.read { $0.process(block, frames: frames) }
        }
        let network = !wantsOwn || ownMix.value < 1
        for f in 0..<frames {
            let a = amount.next(), own = ownMix.next()
            pre.0.push(cut.0.run(l[f])); pre.1.push(cut.1.run(r[f]))
            var wetL: Float = 0, wetR: Float = 0
            if network {
                cross = min(1, cross + crossStep)
                var inL = pre.0.tap(nextPreDelay), inR = pre.1.tap(nextPreDelay)
                var (eL, eR) = early(nextSpace, nextPreDelay)
                if cross < 1 {
                    inL = inL * cross + pre.0.tap(preDelay) * (1 - cross)
                    inR = inR * cross + pre.1.tap(preDelay) * (1 - cross)
                    let old = early(space, preDelay)
                    eL = eL * cross + old.0 * (1 - cross); eR = eR * cross + old.1 * (1 - cross)
                }
                inL = diffuse(0, inL) * input; inR = diffuse(4, inR) * input
                for i in 0..<n {
                    let m = i & 1 == 1 ? wobble[i].next() : 0
                    let len = lengths[nextSpace * n + i]
                    var v = m == 0 ? lines[i].tap(len - 1) : lines[i].tap(Float(len - 1) + m)
                    if cross < 1 {
                        let was = lengths[space * n + i]
                        let o = m == 0 ? lines[i].tap(was - 1) : lines[i].tap(Float(was - 1) + m)
                        v = v * cross + o * (1 - cross)
                    }
                    wetL += i & 2 == 0 ? v : -v
                    wetR += i & 4 == 0 ? v : -v
                    let low = lowPass(&damp[i], v, damping)
                    mixed[i] = gain[i] * (low + treble[i] * (v - low))
                }
                var half = 1
                while half < n {
                    var i = 0
                    while i < n {
                        for j in i..<(i + half) {
                            let x = mixed[j], y = mixed[j + half]
                            mixed[j] = x + y; mixed[j + half] = x - y
                        }
                        i += 2 * half
                    }
                    half *= 2
                }
                let norm: Float = n == 16 ? 0.25 : 0.35355339
                for i in 0..<n {
                    lines[i].push(mixed[i] * norm + (i & 1 == 0 ? inL : inR))
                }
                wetL += eL; wetR += eR
            }
            if ownOn {
                wetL += (block[2 * f] - wetL) * own
                wetR += (block[2 * f + 1] - wetR) * own
            }
            let dry = 1 - 0.2 * a
            l[f] = l[f] * dry + wetL * a
            r[f] = r[f] * dry + wetR * a
        }
    }
}
