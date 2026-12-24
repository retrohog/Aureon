import Foundation
import CoreAudio
import AudioToolbox

// Bit-perfect proof: a known pseudo-random signal goes out of one device and is recorded on a digital input (S/PDIF, AES or a loopback
// device); the two are lined up and compared sample for sample. The audio helpers here are shared by the other Lab tools.

// MARK: - Audio helpers

enum LabIO {
    static let maxFrames = 16_384

    static func streams(_ dev: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> [AudioStreamID] {
        getArray(dev, addr(kAudioDevicePropertyStreams, scope), of: AudioStreamID.self)
    }

    /// Asks every stream on one side of a device for packed 32-bit integers. A stream that refuses stays as it was.
    static func requestInt32(_ dev: AudioDeviceID, _ scope: AudioObjectPropertyScope, rate: Double) {
        for s in streams(dev, scope) {
            guard var f: AudioStreamBasicDescription = getValue(s, addr(kAudioStreamPropertyVirtualFormat), default: AudioStreamBasicDescription()) else { continue }
            f.mSampleRate = rate
            f.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
            f.mBitsPerChannel = 32
            f.mBytesPerFrame = 4 * f.mChannelsPerFrame
            f.mBytesPerPacket = f.mBytesPerFrame
            _ = setValue(s, addr(kAudioStreamPropertyVirtualFormat), f)
        }
    }

    /// Which buffers of the device's callback carry Float32 (one per stream). Made before the stream starts and only read while it runs.
    final class Flags: @unchecked Sendable {
        private let p: UnsafeMutablePointer<Bool>
        private let n: Int
        let anyFloat: Bool
        init(_ values: [Bool]) {
            let v = values.isEmpty ? [true] : values
            n = v.count
            p = .allocate(capacity: v.count)
            p.initialize(from: v, count: v.count)
            anyFloat = v.contains(true)
        }
        deinit { p.deallocate() }
        @inline(__always) func isFloat(_ buffer: Int) -> Bool { p[min(buffer, n - 1)] }
    }

    static func flags(_ dev: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Flags {
        Flags(streams(dev, scope).map { s in
            let f: AudioStreamBasicDescription? = getValue(s, addr(kAudioStreamPropertyVirtualFormat), default: AudioStreamBasicDescription())
            return (f?.mFormatFlags ?? kAudioFormatFlagIsFloat) & kAudioFormatFlagIsFloat != 0
        })
    }

    static func frames(of list: UnsafeMutableAudioBufferListPointer) -> Int {
        guard let b = list.first else { return 0 }
        return min(Int(b.mDataByteSize) / (max(Int(b.mNumberChannels), 1) * 4), maxFrames)
    }

    /// Writes stereo Int32 to device channels `first` and `first + 1`; every other channel gets silence.
    static func write(_ src: UnsafePointer<Int32>, frames: Int, to list: UnsafeMutableAudioBufferListPointer, flags: Flags, first: Int) {
        var base = 0
        for index in 0..<list.count {
            let b = list[index]
            let nch = max(Int(b.mNumberChannels), 1)
            if let raw = b.mData {
                let rows = Int(b.mDataByteSize) / (nch * 4)
                let float = flags.isFloat(index)
                for f in 0..<rows {
                    for c in 0..<nch {
                        let side = base + c - first
                        let v: Int32 = (side == 0 || side == 1) && f < frames ? src[f * 2 + side] : 0
                        if float { raw.assumingMemoryBound(to: Float.self)[f * nch + c] = Float(v) / 2_147_483_648 }
                        else { raw.assumingMemoryBound(to: Int32.self)[f * nch + c] = v }
                    }
                }
            }
            base += nch
        }
    }

    /// Reads device channels `first` and `first + 1` into stereo Int32. A device with a single channel fills both.
    static func read(_ list: UnsafeMutableAudioBufferListPointer, frames: Int, flags: Flags, first: Int, into dst: UnsafeMutablePointer<Int32>) {
        for i in 0..<(frames * 2) { dst[i] = 0 }
        var total = 0
        for index in 0..<list.count { total += Int(list[index].mNumberChannels) }
        var base = 0
        for index in 0..<list.count {
            let b = list[index]
            let nch = max(Int(b.mNumberChannels), 1)
            if let raw = b.mData {
                let rows = min(frames, Int(b.mDataByteSize) / (nch * 4))
                let float = flags.isFloat(index)
                for c in 0..<nch {
                    let side = total == 1 ? 0 : base + c - first
                    if side != 0 && side != 1 { continue }
                    for f in 0..<rows {
                        let v: Int32
                        if float {
                            let x = raw.assumingMemoryBound(to: Float.self)[f * nch + c]
                            v = x.isFinite ? Int32(max(-2_147_483_648.0, min(2_147_483_647.0, (Double(x) * 2_147_483_648.0).rounded()))) : 0
                        } else {
                            v = raw.assumingMemoryBound(to: Int32.self)[f * nch + c]
                        }
                        dst[f * 2 + side] = v
                        if total == 1 { dst[f * 2 + 1] = v }
                    }
                }
            }
            base += nch
        }
    }
}

// MARK: - Play and record

/// Plays a stereo buffer on one device while recording two channels of another (or the same one). Blocking: call it off the main thread.
enum PlayRecorder {
    struct Take: Sendable {
        /// Recorded frames, interleaved stereo.
        var samples: [Int32]
        var outputFloat: Bool
        var inputFloat: Bool
    }

    private final class State: @unchecked Sendable {
        let play: UnsafeMutablePointer<Int32>, record: UnsafeMutablePointer<Int32>
        let outScratch: UnsafeMutablePointer<Int32>, inScratch: UnsafeMutablePointer<Int32>
        let playFrames: Int, recordFrames: Int
        let played = Atomic<Int>(0), recorded = Atomic<Int>(0)

        init(_ samples: [Int32], recordFrames: Int) {
            playFrames = samples.count / 2
            self.recordFrames = recordFrames
            play = .allocate(capacity: max(1, samples.count))
            play.initialize(repeating: 0, count: max(1, samples.count))
            play.update(from: samples, count: samples.count)
            record = .allocate(capacity: max(1, recordFrames * 2))
            record.initialize(repeating: 0, count: max(1, recordFrames * 2))
            outScratch = .allocate(capacity: LabIO.maxFrames * 2)
            outScratch.initialize(repeating: 0, count: LabIO.maxFrames * 2)
            inScratch = .allocate(capacity: LabIO.maxFrames * 2)
            inScratch.initialize(repeating: 0, count: LabIO.maxFrames * 2)
        }
        deinit { play.deallocate(); record.deallocate(); outScratch.deallocate(); inScratch.deallocate() }
    }

    /// `abort` silences the output from the next buffer on and returns early with a `CancellationError`.
    static func run(output: AudioDeviceID, input: AudioDeviceID, outFirst: Int = 0, inFirst: Int = 0, rate: Double,
                    play: [Int32], recordFrames: Int, abort: Atomic<Bool>) throws -> Take {
        let state = State(play, recordFrames: recordFrames)
        let outFlags = LabIO.flags(output, kAudioObjectPropertyScopeOutput)
        let inFlags = LabIO.flags(input, kAudioObjectPropertyScopeInput)

        var inProc: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&inProc, input, nil) { _, inData, _, _, _ in
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            let at = state.recorded.load(ordering: .relaxed)
            let n = min(LabIO.frames(of: list), state.recordFrames - at)
            if n <= 0 { return }
            LabIO.read(list, frames: n, flags: inFlags, first: inFirst, into: state.inScratch)
            (state.record + at * 2).update(from: state.inScratch, count: n * 2)
            state.recorded.store(at + n, ordering: .releasing)
        }, "AudioDeviceCreateIOProcID (input)")
        guard let inProc else { throw AureonError.message("Could not open the input.") }
        defer { AudioDeviceStop(input, inProc); AudioDeviceDestroyIOProcID(input, inProc) }

        var outProc: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&outProc, output, nil) { _, _, _, outData, _ in
            let list = UnsafeMutableAudioBufferListPointer(outData)
            let frames = LabIO.frames(of: list)
            let at = state.played.load(ordering: .relaxed)
            let n = abort.load(ordering: .relaxed) ? 0 : max(0, min(frames, state.playFrames - at))
            if n > 0 { state.outScratch.update(from: state.play + at * 2, count: n * 2) }
            LabIO.write(state.outScratch, frames: n, to: list, flags: outFlags, first: outFirst)
            state.played.store(at + n, ordering: .releasing)
        }, "AudioDeviceCreateIOProcID (output)")
        guard let outProc else { throw AureonError.message("Could not open the output.") }
        defer { AudioDeviceStop(output, outProc); AudioDeviceDestroyIOProcID(output, outProc) }

        if abort.load(ordering: .relaxed) { throw CancellationError() }
        try check(AudioDeviceStart(input, inProc), "AudioDeviceStart (input)")
        try check(AudioDeviceStart(output, outProc), "AudioDeviceStart (output)")

        let limit = Double(recordFrames) / max(rate, 1) + 4
        let began = Date()
        while state.recorded.load(ordering: .acquiring) < recordFrames {
            if abort.load(ordering: .relaxed) { throw CancellationError() }
            if Date().timeIntervalSince(began) > limit { break }
            usleep(10_000)
        }
        let got = state.recorded.load(ordering: .acquiring)
        guard got > recordFrames / 2 else { throw AureonError.message("The input delivered no audio. Check that it is connected and that Aureon may use audio input.") }
        let samples = Array(UnsafeBufferPointer(start: state.record, count: got * 2))
        return Take(samples: samples, outputFloat: outFlags.anyFloat, inputFloat: inFlags.anyFloat)
    }
}

// MARK: - Test signal

enum LoopbackSignal {
    /// Seconds of silence, of noise and of silence again that are played.
    static let lead = 0.5, noiseSeconds = 4.0, tail = 0.5
    /// The part of the noise that is compared: the first moments are skipped while devices settle.
    static let skip = 0.25, compare = 3.5

    /// Stereo pseudo-random samples at `bits` (16 or 24), left-justified in Int32, about 12 dB below full scale. The two channels differ.
    static func noise(frames: Int, bits: Int, seed: UInt64 = 0x41_75_72_65_6F_6E) -> [Int32] {
        var x = seed
        func next() -> UInt64 {
            x &+= 0x9E37_79B9_7F4A_7C15
            var z = x
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        let depth = bits == 16 ? 16 : 24
        let span = Int64(1) << (depth - 2)                 // values in ±span/2
        let shift = 32 - depth
        var out = [Int32](repeating: 0, count: frames * 2)
        for i in 0..<out.count {
            let v = Int64(next() % UInt64(span)) - span / 2
            out[i] = Int32(truncatingIfNeeded: v << shift)
        }
        return out
    }
}

// MARK: - Comparison

enum LoopbackCause: Equatable, Sendable {
    case identical, notFound, polarity, truncated16, rounded16, gain, dither16, dither24
    case slip(Int)
    case processed, unknown

    var text: String {
        switch self {
        case .identical: "Every compared sample is identical."
        case .notFound: "The test signal was not found in the recording. Check the cable, the input source and channels, and that both sides run from the same clock. A sample-rate conversion on the way can also cause this."
        case .polarity: "The samples are intact but the polarity is inverted."
        case .truncated16: "The signal was cut to 16 bit: the lower bits are dropped."
        case .rounded16: "The signal was rounded to 16 bit."
        case .gain: "The level was changed (a volume control or gain somewhere in the path)."
        case .dither16: "Differences of about one 16-bit step: dither or rounding to 16 bit."
        case .dither24: "Differences of about one 24-bit step: dither or rounding at 24 bit."
        case .slip(let n): "Identical at first, then \(abs(n)) samples were \(n > 0 ? "added" : "dropped"): the two sides are probably not on the same clock."
        case .processed: "The samples were altered in a way that fits resampling, filtering or other processing."
        case .unknown: "The recording differs too much to name a likely cause."
        }
    }
}

struct LoopbackResult: Equatable, Sendable {
    var bits: Int
    /// Samples compared (both channels).
    var compared = 0
    var different = 0
    /// Frame of the first difference, counted from the start of the compared part.
    var firstDifference: Int?
    var delayFrames = 0
    var swapped = false
    var gainDB = 0.0
    var cause = LoopbackCause.notFound
}

enum LoopbackAnalysis {
    static let minimumMatch = 0.5

    /// `sent` and `received` are interleaved stereo; `start` and `count` pick the compared frames of `sent`.
    static func compare(sent: [Int32], received: [Int32], bits: Int, start: Int, count: Int) -> LoopbackResult {
        var out = LoopbackResult(bits: bits)
        let sentFrames = sent.count / 2, gotFrames = received.count / 2
        let probeFrames = min(16_384, count, sentFrames - start)
        guard start >= 0, probeFrames >= 1024, gotFrames > probeFrames else { return out }

        // where the start of the compared part turns up in the recording
        let probe: [Float] = (0..<probeFrames).map { Float(sent[(start + $0) * 2]) / 2_147_483_648 }
        var best = 0.0, bestAt = 0, bestChannel = 0
        for ch in 0..<2 {
            let got: [Float] = (0..<gotFrames).map { Float(received[$0 * 2 + ch]) / 2_147_483_648 }
            let r = ABXAlign.xcorr(got, probe)
            if r.isEmpty { continue }
            let last = min(r.count - 1, gotFrames - probeFrames)
            var peak: Float = 0, at = 0
            for k in 0...max(0, last) where abs(r[k]) > peak { peak = abs(r[k]); at = k }
            let match = abs(ABXAlign.normalizedCorrelation(probe, got, lag: at))
            if match > best + 1e-9 { best = match; bestAt = at; bestChannel = ch }
        }
        guard best >= minimumMatch else { return out }
        let lag = bestAt - start
        out.delayFrames = lag
        out.swapped = bestChannel == 1

        let n = min(count, sentFrames - start, gotFrames - start - lag)
        guard n > 0, start + lag >= 0 else { return out }
        let swapped = out.swapped
        func sentAt(_ f: Int, _ c: Int) -> Int64 { Int64(sent[f * 2 + c]) }
        func gotAt(_ f: Int, _ c: Int) -> Int64 { Int64(received[(f + lag) * 2 + (swapped ? 1 - c : c)]) }

        var different = 0, first: Int?
        var sumRS = 0.0, sumSS = 0.0, largest: Int64 = 0
        var inverted = true, truncated = true, rounded = true
        for f in start..<(start + n) {
            for c in 0..<2 {
                let a = sentAt(f, c), b = gotAt(f, c)
                if a != b { different += 1; if first == nil { first = f - start } }
                sumRS += Double(a) * Double(b); sumSS += Double(a) * Double(a)
                largest = max(largest, abs(a - b))
                if b != -a { inverted = false }
                if b != (a >> 16) << 16 && b != (a / 65_536) * 65_536 { truncated = false }
                if b != ((a + 32_768) >> 16) << 16 { rounded = false }
            }
        }
        out.compared = n * 2
        out.different = different
        out.firstDifference = first
        let gain = sumSS > 0 ? sumRS / sumSS : 0
        out.gainDB = abs(gain) > 0 ? 20 * log10(abs(gain)) : -200

        if different == 0 { out.cause = .identical; return out }
        if inverted { out.cause = .polarity; return out }
        if bits > 16 && truncated { out.cause = .truncated16; return out }
        if bits > 16 && rounded { out.cause = .rounded16; return out }

        // dropped or repeated samples: exact up to a point, then exact again at another delay
        if let first, first > 512 {
            let w = start + min(first + 2048, max(first, n - 256))
            if w + 256 <= start + n {
                for d in -2048...2048 where d != 0 {
                    var same = true
                    for f in w..<(w + 256) {
                        let g = f + lag + d
                        if g < 0 || g >= gotFrames || Int64(received[g * 2 + (swapped ? 1 : 0)]) != sentAt(f, 0) { same = false; break }
                    }
                    if same { out.cause = .slip(d); return out }
                }
            }
        }

        var errorEnergy = 0.0
        for f in start..<(start + n) {
            for c in 0..<2 {
                let e = Double(gotAt(f, c)) - gain * Double(sentAt(f, c))
                errorEnergy += e * e
            }
        }
        let residual = sumSS > 0 ? (errorEnergy / sumSS).squareRoot() : 1
        let unity = abs(gain - 1) < 0.000_05
        if unity && largest <= 512 { out.cause = .dither24 }
        else if unity && largest <= 131_072 { out.cause = .dither16 }
        else if gain > 0 && !unity && residual < 0.002 { out.cause = .gain }
        else if residual < 0.5 { out.cause = .processed }
        else { out.cause = .unknown }
        return out
    }
}

// MARK: - The run

struct LoopbackRateReport: Equatable, Sendable {
    var rate: Double
    var result: LoopbackResult?
    var notes: [String]

    var summary: String {
        guard let r = result else { return notes.joined(separator: " ") }
        if r.cause == .identical { return "Identical" }
        if r.cause == .notFound { return "Signal not found" }
        return "\(r.different) of \(r.compared) samples differ"
    }

    var lines: [String] {
        var out = ["\(Int(rate)) Hz: \(summary)"]
        if let r = result {
            out.append("  " + r.cause.text)
            if r.cause != .notFound {
                out.append("  Compared \(r.compared) samples (\(r.compared / 2) frames, stereo) at \(r.bits) bit; delay \(r.delayFrames) frames")
                if let f = r.firstDifference { out.append("  First difference at frame \(f) (\(String(format: "%.3f", Double(f) / rate)) s into the compared part)") }
                if r.cause == .gain { out.append(String(format: "  Level change %+.4f dB", r.gainDB)) }
                if r.swapped { out.append("  Left and right arrive swapped") }
            }
            out.append(contentsOf: notes.map { "  " + $0 })
        }
        return out
    }
}

enum LoopbackRun {
    static let rates: [Double] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000]

    /// Noise must never reach a speaker by mistake: outputs that are speakers or headphones by their nature are refused.
    static func refusal(for output: AudioDeviceID) -> String? {
        let t = getValue(output, addr(kAudioDevicePropertyTransportType), default: UInt32(0)) ?? 0
        if t == kAudioDeviceTransportTypeBuiltIn { return "The built-in output drives speakers or headphones. Choose a digital or loopback output." }
        if t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE || t == kAudioDeviceTransportTypeAirPlay {
            return "A wireless output is never bit-perfect and drives speakers or headphones. Choose a digital or loopback output."
        }
        return nil
    }

    /// One rate. Blocking. Device rates and exclusive access are restored before it returns.
    static func test(output: AudioDeviceID, input: AudioDeviceID, outFirst: Int, inFirst: Int, rate: Double, bits: Int, abort: Atomic<Bool>) throws -> LoopbackRateReport {
        if let why = refusal(for: output) { throw AureonError.message(why) }
        guard let out = OutputDevice(id: output), let inp = input == output ? out : OutputDevice(id: input) else { throw AureonError.message("A chosen device is gone.") }
        guard out.canRun(at: rate), inp.canRun(at: rate) else { return LoopbackRateReport(rate: rate, result: nil, notes: ["Not run: one of the devices does not offer this rate."]) }
        defer { out.restore(); if inp !== out { inp.restore() } }
        var notes: [String] = []
        guard out.setRate(rate), inp.setRate(rate) else { return LoopbackRateReport(rate: rate, result: nil, notes: ["Not run: a device would not switch to this rate."]) }
        notes.append(out.takeHog() ? "Exclusive access to \(out.name)" : "Shared access to \(out.name): other sounds can spoil the result")
        if let phys = out.negotiateIntegerFormat(rate: rate, bits: bits, channels: 2) { notes.append("Output physical format: \(phys)") }
        LabIO.requestInt32(output, kAudioObjectPropertyScopeOutput, rate: rate)
        LabIO.requestInt32(input, kAudioObjectPropertyScopeInput, rate: rate)

        let leadFrames = Int(rate * LoopbackSignal.lead), noiseFrames = Int(rate * LoopbackSignal.noiseSeconds), tailFrames = Int(rate * LoopbackSignal.tail)
        var sent = [Int32](repeating: 0, count: leadFrames * 2)
        sent += LoopbackSignal.noise(frames: noiseFrames, bits: bits)
        sent += [Int32](repeating: 0, count: tailFrames * 2)
        let take = try PlayRecorder.run(output: output, input: input, outFirst: outFirst, inFirst: inFirst, rate: rate,
                                        play: sent, recordFrames: sent.count / 2 + Int(rate), abort: abort)
        notes.append("Callback samples: output \(take.outputFloat ? "32-bit float" : "32-bit integer"), input \(take.inputFloat ? "32-bit float" : "32-bit integer")")
        let result = LoopbackAnalysis.compare(sent: sent, received: take.samples, bits: bits,
                                              start: leadFrames + Int(rate * LoopbackSignal.skip), count: Int(rate * LoopbackSignal.compare))
        return LoopbackRateReport(rate: rate, result: result, notes: notes)
    }
}
