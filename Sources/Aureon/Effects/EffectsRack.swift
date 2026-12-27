import Foundation

/// The listener's effects as one stage of the output chain. `apply` is for the control thread, `process` for the audio thread.
final class EffectsRack: RTProcessor {
    let sampleRate: Double
    let channels: Int
    let latencyFrames = 0
    private(set) var name = "Effects: none"

    private static let kinds = EffectKind.allCases.filter(\.ordered)
    private static let count = kinds.count
    /// Above this level the limiter starts to round peaks off: -1 dBFS.
    private static let knee: Float = 0.891

    /// What the audio thread is asked to do. Never changed after it is published.
    private final class Plan {
        let order = UnsafeMutablePointer<Int>.allocate(capacity: EffectsRack.count)
        let on = UnsafeMutablePointer<Bool>.allocate(capacity: EffectsRack.count)
        let values = UnsafeMutablePointer<EffectValues>.allocate(capacity: EffectsRack.count)
        let units = UnsafeMutablePointer<Unmanaged<EffectUnit>?>.allocate(capacity: EffectsRack.count)
        /// Keeps the units alive for as long as a plan points at them.
        var held: [EffectUnit] = []
        deinit { order.deallocate(); on.deallocate(); values.deallocate(); units.deallocate() }
    }

    private struct Slot {
        var values = EffectValues()
        var unit: Unmanaged<EffectUnit>?
        var target: Float = 0       // switched on or off
        var gain: Float = 0         // how far it has faded in
    }

    private let box = RCUBox<Plan>()
    private let bypassed = Atomic<Bool>(false)
    // control thread only
    private var made: [EffectKind: EffectUnit] = [:]
    // audio thread only
    private let slots = UnsafeMutablePointer<Slot>.allocate(capacity: EffectsRack.count)
    private let order = UnsafeMutablePointer<Int>.allocate(capacity: EffectsRack.count)
    private let wanted = UnsafeMutablePointer<Int>.allocate(capacity: EffectsRack.count)
    private let work = zeroed(effectStep * 7)
    private var phase = 0
    private var mix: Float = 1          // 0 = the untouched input
    private var mixTarget: Float = 1
    private let fade: Float

    init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = max(1, min(2, channels))
        fade = Float(1 / (0.02 * sampleRate))
        slots.initialize(repeating: Slot(), count: Self.count)
        for i in 0..<Self.count { order[i] = i; wanted[i] = i }
    }

    deinit { box.publish(nil); slots.deallocate(); order.deallocate(); wanted.deallocate(); work.deallocate() }

    var bypass: Bool {
        get { bypassed.load(ordering: .relaxed) }
        set { bypassed.store(newValue, ordering: .relaxed) }
    }

    /// A control at the value where it does nothing switches its effect off altogether, which keeps the sound exact.
    private static func engaged(_ s: EffectState) -> Bool {
        guard s.on else { return false }
        switch s.kind {
        case .bass: return s["gain"] > 0
        case .wide: return s["amount"] != 100
        default: return s["amount"] > 0
        }
    }

    private func makeUnit(_ kind: EffectKind) -> EffectUnit {
        switch kind {
        case .reverb: ReverbUnit(sampleRate: sampleRate)
        case .bass: BassUnit(sampleRate: sampleRate)
        case .tube: TubeUnit(sampleRate: sampleRate)
        case .tape: TapeUnit(sampleRate: sampleRate)
        case .vinyl: VinylUnit(sampleRate: sampleRate)
        case .lofi: LofiUnit(sampleRate: sampleRate)
        case .radio: RadioUnit(sampleRate: sampleRate)
        case .echo: EchoUnit(sampleRate: sampleRate)
        case .chorus: ChorusUnit(sampleRate: sampleRate)
        case .eightD: EightDUnit(sampleRate: sampleRate)
        case .wide: WideUnit(sampleRate: sampleRate)
        case .night: NightUnit(sampleRate: sampleRate)
        case .speed: EffectUnit(sampleRate: sampleRate)        // not a live effect
        }
    }

    func apply(_ s: EffectsSettings, ownReverb: PreparedIR?) {
        let plan = Plan()
        var names: [String] = []
        let ordered = s.items.filter(\.kind.ordered)
        for (position, state) in ordered.enumerated() {
            let k = Self.kinds.firstIndex(of: state.kind)!
            let on = Self.engaged(state)
            if on, made[state.kind] == nil { made[state.kind] = makeUnit(state.kind) }
            var v = EffectValues()
            for (i, c) in state.kind.controls.enumerated() { v[i] = Float(state[c.id]) }
            if state.kind == .reverb {
                let reverb = made[.reverb] as? ReverbUnit
                if on, s.space == .own { reverb?.load(ownReverb) }
                let space = s.space == .own && ownReverb == nil ? .hall : s.space
                v[5] = Float(ReverbSpace.allCases.firstIndex(of: space)!)
                if on { names.append("Reverb (\(space == .own ? "own" : space.title))") }
            } else if on {
                names.append(state.kind.title)
            }
            let unit = made[state.kind]
            plan.order[position] = k
            plan.on[k] = on
            plan.values[k] = v
            plan.units[k] = unit.map { Unmanaged.passUnretained($0) }
            if let unit { plan.held.append(unit) }
        }
        name = "Effects: " + (names.isEmpty ? "none" : names.joined(separator: ", "))
        box.publish(plan)
    }

    // MARK: - Audio thread

    private func readPlan() {
        _ = box.read { plan in
            for k in 0..<Self.count {
                wanted[k] = plan.order[k]
                slots[k].unit = plan.units[k]
                slots[k].values = plan.values[k]
                slots[k].target = plan.on[k] ? 1 : 0
            }
        }
    }

    /// Whether the effects that can be heard now would run in another order.
    private func orderChanged() -> Bool {
        var j = 0
        for i in 0..<Self.count {
            let k = order[i]
            if slots[k].gain == 0 { continue }
            while j < Self.count, slots[wanted[j]].gain == 0 { j += 1 }
            if j == Self.count || wanted[j] != k { return true }
            j += 1
        }
        return false
    }

    private func boundary() {
        readPlan()
        let off = bypassed.load(ordering: .relaxed)
        // a reorder is hidden behind a short dip to the untouched sound
        let reorder = orderChanged()
        mixTarget = off || (reorder && mix > 0) ? 0 : 1
        if off, mix == 0 { for k in 0..<Self.count { slots[k].gain = 0; slots[k].target = 0 } }
        if !reorder || mix == 0 { order.update(from: wanted, count: Self.count) }
        for k in 0..<Self.count {
            guard let unit = slots[k].unit?.takeUnretainedValue() else { continue }
            if slots[k].gain > 0 {
                unit.update(slots[k].values, snap: false)
            } else if slots[k].target > 0 {
                unit.reset()
                unit.update(slots[k].values, snap: true)
            }
        }
    }

    func process(_ x: UnsafeMutablePointer<Float>, frames: Int) {
        var done = 0
        while done < frames {
            if phase == 0 { boundary() }
            let n = min(effectStep - phase, frames - done)
            chunk(x + done * channels, n)
            phase = (phase + n) % effectStep
            done += n
        }
    }

    private func chunk(_ x: Samples, _ n: Int) {
        var busy = false
        for k in 0..<Self.count where slots[k].gain > 0 || slots[k].target > 0 { busy = true }
        // nothing to hear: the input is left exactly as it came
        if !busy || (mix == 0 && mixTarget == 0) {
            mix = mixTarget
            return
        }
        let l = work, r = work + effectStep, dl = work + 2 * effectStep, dr = work + 3 * effectStep
        let inL = work + 4 * effectStep, inR = work + 5 * effectStep, level = work + 6 * effectStep
        let right = channels - 1
        for i in 0..<n {
            var a = x[i * channels], b = x[i * channels + right]
            // one bad sample must not stay in a feedback loop for ever
            if !(abs(a) < 8) { a = 0 }
            if !(abs(b) < 8) { b = 0 }
            l[i] = a; r[i] = b; inL[i] = a; inR[i] = b; level[i] = 0
        }
        for i in 0..<Self.count {
            let k = order[i]
            guard slots[k].gain > 0 || slots[k].target > 0, let unit = slots[k].unit?.takeUnretainedValue() else { continue }
            dl.update(from: l, count: n); dr.update(from: r, count: n)
            unit.run(l, r, n)
            var g = slots[k].gain
            let target = slots[k].target
            for f in 0..<n {
                g = target > g ? min(target, g + fade) : max(target, g - fade)
                if g < 1 { l[f] = dl[f] + g * (l[f] - dl[f]); r[f] = dr[f] + g * (r[f] - dr[f]) }
                level[f] = max(level[f], g)
            }
            slots[k].gain = g
        }
        var m = mix
        for f in 0..<n {
            m = mixTarget > m ? min(mixTarget, m + fade) : max(mixTarget, m - fade)
            var a = limit(l[f], level[f]), b = limit(r[f], level[f])
            if m < 1 { a = inL[f] + m * (a - inL[f]); b = inR[f] + m * (b - inR[f]) }
            if channels == 2 { x[f * 2] = a; x[f * 2 + 1] = b } else { x[f] = 0.5 * (a + b) }
        }
        mix = m
    }

    /// Leaves everything under the knee alone and bends the rest so it never passes full scale.
    /// `amount` follows the effects' fade, so the limiter does not arrive with a step.
    @inline(__always) private func limit(_ x: Float, _ amount: Float) -> Float {
        var y = x
        let a = abs(x)
        if a > Self.knee {
            let room = 1 - Self.knee
            let soft = Self.knee + room * tanhf((a - Self.knee) / room)
            y = x + amount * ((x < 0 ? -soft : soft) - x)
        }
        if !(abs(y) <= 1) { y = y > 0 ? 1 : (y < 0 ? -1 : 0) }
        return y
    }
}
