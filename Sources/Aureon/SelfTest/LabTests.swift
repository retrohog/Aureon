import Foundation

// The Lab tools' arithmetic, on signals made up in memory.

private let frames = 40_000
private let start = 2_000
private let count = 30_000

/// The test signal behind `delay` frames of silence, each sample passed through `alter`.
private func recording(_ sent: [Int32], delay: Int, alter: (Int32) -> Int32 = { $0 }) -> [Int32] {
    var out = [Int32](repeating: 0, count: delay * 2)
    out += sent.map(alter)
    out += [Int32](repeating: 0, count: 2_000)
    return out
}

private func analyse(_ sent: [Int32], _ got: [Int32]) -> LoopbackResult {
    LoopbackAnalysis.compare(sent: sent, received: got, bits: 24, start: start, count: count)
}

private func loopbackIdentical() {
    let s = LoopbackSignal.noise(frames: frames, bits: 24)
    expect(s.allSatisfy { $0 & 0xFF == 0 }, "24-bit values")
    let r = analyse(s, recording(s, delay: 1_234))
    expect(r.cause == .identical && r.different == 0, "an exact copy is identical: \(r.cause)")
    expect(r.delayFrames == 1_234 && r.compared == count * 2, "delay \(r.delayFrames), compared \(r.compared)")
}

private func loopbackCauses() {
    let s = LoopbackSignal.noise(frames: frames, bits: 24)
    let gain = analyse(s, recording(s, delay: 77) { Int32((Double($0) * 0.5 / 256).rounded()) * 256 })
    expect(gain.cause == .gain, "gain: \(gain.cause)")
    expect(abs(gain.gainDB + 6.0206) < 0.001, "gain in dB \(gain.gainDB)")
    expect(analyse(s, recording(s, delay: 77) { ($0 >> 16) << 16 }).cause == .truncated16, "truncation")
    expect(analyse(s, recording(s, delay: 77) { Int32(((Int64($0) + 32_768) >> 16) << 16) }).cause == .rounded16, "rounding")
    expect(analyse(s, recording(s, delay: 77) { -$0 }).cause == .polarity, "polarity")
    var k = 0
    let dithered = recording(s, delay: 77) { v in k += 1; return v + (k % 3 == 0 ? 256 : 0) }
    let d = analyse(s, dithered)
    expect(d.cause == .dither24 && d.different > 0 && d.firstDifference != nil, "dither: \(d.cause)")
}

private func loopbackSlipSwapAndAbsent() {
    let s = LoopbackSignal.noise(frames: frames, bits: 24)
    var slipped = recording(s, delay: 100)
    let cut = (100 + start + 15_000) * 2
    slipped.removeSubrange(cut..<(cut + 10))              // five frames lost
    let a = analyse(s, slipped)
    expect(a.cause == .slip(-5), "slip: \(a.cause)")
    var swapped = recording(s, delay: 100)
    for f in 0..<(swapped.count / 2) { swapped.swapAt(f * 2, f * 2 + 1) }
    let b = analyse(s, swapped)
    expect(b.swapped && b.cause == .identical, "swapped channels: \(b.cause)")
    let other = LoopbackSignal.noise(frames: frames, bits: 24, seed: 99)
    expect(analyse(s, other).cause == .notFound, "another signal is not found")
}

private func compareGains() {
    let g = DACCompareCore.gains(levelDB: -20, offsetDB: 6)
    expect(abs(20 * log10(Double(g.a)) + 26) < 0.01 && abs(20 * log10(Double(g.b)) + 20) < 0.01, "positive offset turns A down")
    let h = DACCompareCore.gains(levelDB: 6, offsetDB: -3)
    expect(h.a == 1 && h.b < 1, "nothing is ever raised above unity")
    expect(DACLevelMatch.offset(levelA: -20, levelB: -23) == 3 && DACLevelMatch.offset(levelA: 0, levelB: -40) == 12, "offset from levels")
}

private func compareFollows() {
    let rate = 48_000.0
    let core = DACCompareCore(rate: rate, seconds: 1)
    var source = [Int32](repeating: 0, count: 20_000 * 2)
    for f in 0..<20_000 { source[f * 2] = Int32(f); source[f * 2 + 1] = Int32(f) }
    source.withUnsafeBufferPointer { core.append($0.baseAddress!, frames: 20_000) }
    core.setGain(1, side: 0); core.setGain(1, side: 1)
    core.playing.store(true, ordering: .relaxed)
    let a = DACCompareCore.Side(index: 0, latency: 0), b = DACCompareCore.Side(index: 1, latency: 0.01)
    let out = UnsafeMutablePointer<Int32>.allocate(capacity: 1024)
    defer { out.deallocate() }
    var time = 100.0
    for _ in 0..<10 {
        core.render(a, into: out, frames: 512, time: time)
        core.render(b, into: out, frames: 512, time: time)
        expect((0..<1024).allSatisfy { out[$0] == 0 }, "the side not chosen is silent")
        time += 512 / rate
    }
    core.selected.store(1, ordering: .relaxed)
    core.render(b, into: out, frames: 512, time: time)
    // B's sound reaches the ear 10 ms later than its buffer time, so it reads 480 frames ahead of A
    expect(abs(Int(out[1022]) - (10 * 512 + 480 + 511)) <= 2, "B is lined up by its latency: \(out[1022])")
}

private func roomImpulse() {
    let rate = 8_000.0
    let tone = RoomMath.sweep(rate: rate, seconds: 1, f1: 3_500)
    var recorded = [Double](repeating: 0, count: 100)
    recorded += tone.map { $0 * 0.5 }
    recorded += [Double](repeating: 0, count: 2_000)
    let h = RoomMath.impulse(recorded: recorded, sweep: tone)
    expect(RoomMath.peakIndex(h) == 100, "the delay is found: \(RoomMath.peakIndex(h))")
    let w = RoomMath.windowed(h, rate: rate)
    let r = RoomMath.response(w, rate: rate, freqs: [500, 1_000, 2_000], octaves: 1.0 / 6)
    expect(r.allSatisfy { abs($0 + 6.02) < 0.5 }, "half amplitude is -6 dB: \(r)")
}

private func roomLimits() {
    let freqs = RoomMath.grid()
    var fine = [Double](repeating: 0, count: freqs.count)
    var broad = fine
    for (i, f) in freqs.enumerated() {
        if f > 40 && f < 50 { fine[i] = 12; broad[i] = 6 }          // a peak
        if f > 80 && f < 100 { fine[i] = -5; broad[i] = -5 }        // a wide shallow dip
        if f > 150 && f < 160 { fine[i] = -20; broad[i] = -3 }      // a deep narrow dip
        if f > 2_000 { fine[i] = 10; broad[i] = 10 }                // above the limit
    }
    let c = RoomMath.correction(freqs: freqs, fine: fine, broad: broad, target: 0, upperHz: 500)
    for (i, f) in freqs.enumerated() {
        expect(c[i] <= RoomMath.maxBoostDB && c[i] >= -RoomMath.maxCutDB, "limits at \(f)")
        if f > 500 { expect(c[i] == 0, "nothing above the limit at \(f)") }
        if f > 45 && f < 48 { expect(c[i] < -10, "the peak is cut at \(f)") }
        if f > 85 && f < 95 { expect(c[i] == 3, "the wide dip gets 3 dB at \(f)") }
        if f > 151 && f < 159 { expect(c[i] == 0, "the narrow dip is left at \(f)") }
    }
}

private func roomFilterAndWav() {
    let freqs = RoomMath.grid()
    let curve = freqs.map { $0 > 60 && $0 < 120 ? -6.0 : 0 }
    let taps = RoomMath.filter(freqs: freqs, correctionDB: curve, rate: 48_000)
    let r = RoomMath.response(taps.map { Double($0) }, rate: 48_000, freqs: [30, 85, 1_000], octaves: 1.0 / 12)
    expect(abs(r[0]) < 1 && abs(r[1] + 6) < 1 && abs(r[2]) < 0.2, "the filter follows the curve: \(r)")
    let url = tempDir("aureon-lab").appendingPathComponent("ir.wav")
    do {
        try RoomMath.wav(taps, rate: 48_000).write(to: url)
        let ir = try IRLoader.readWAV(path: url.path)
        expect(ir.sampleRate == 48_000 && ir.channels.count == 1 && ir.channels[0] == taps, "the convolution stage reads it back")
    } catch {
        expect(false, "\(error)")
    }
}

private func roomChecks() {
    let cal = RoomMath.parseCalibration("* a mic\n20 -2\n1000,0\n20000;4\nnonsense 3\n")
    expect(cal.count == 3, "three points: \(cal.count)")
    expect(RoomMath.calibrationDB(cal, at: 10) == -2 && RoomMath.calibrationDB(cal, at: 1_000) == 0 && RoomMath.calibrationDB(cal, at: 30_000) == 4, "held at the ends")
    let lead = 1_000
    func take(_ noise: Double, _ signal: Double) -> [Double] { (0..<3_000).map { ($0 % 2 == 0 ? 1.0 : -1.0) * ($0 < lead ? noise : signal) } }
    expect(RoomMath.problem(take(0.001, 0.2), lead: lead, sweepFrames: 2_000) == nil, "a good take")
    expect(RoomMath.problem(take(0.001, 1.0), lead: lead, sweepFrames: 2_000) == .clipped, "clipping")
    expect(RoomMath.problem(take(0.001, 0.002), lead: lead, sweepFrames: 2_000) == .tooQuiet, "quiet")
    expect(RoomMath.problem(take(0.1, 0.2), lead: lead, sweepFrames: 2_000) == .tooQuiet, "noisy room")
}

func labTests() -> [(String, TestFn)] {
    [("lab.loopbackIdentical", loopbackIdentical), ("lab.loopbackCauses", loopbackCauses), ("lab.loopbackSlip", loopbackSlipSwapAndAbsent),
     ("lab.compareGains", compareGains), ("lab.compareFollows", compareFollows),
     ("lab.roomImpulse", roomImpulse), ("lab.roomLimits", roomLimits), ("lab.roomFilter", roomFilterAndWav), ("lab.roomChecks", roomChecks)]
}
