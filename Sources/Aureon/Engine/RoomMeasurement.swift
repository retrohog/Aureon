import Foundation
import CoreAudio

// Room correction from sweeps: a logarithmic sweep is played and recorded, the impulse response is found by dividing the spectra, the
// smoothed responses of several listening spots are averaged, and a minimum-phase filter is designed that the convolution stage loads.
// The arithmetic is pure so it can be tested; only `capture` touches a device.

/// Why a recording cannot be used.
enum RoomRecordingProblem: Equatable {
    case clipped, tooQuiet
    var text: String {
        switch self {
        case .clipped: "The recording clipped. Lower the sweep level or the microphone gain and measure again."
        case .tooQuiet: "The sweep was too quiet over the room's noise. Raise the level or the microphone gain and measure again."
        }
    }
}

struct RoomDesign: Equatable {
    var freqs: [Double]
    /// Average measured response, dB around the target.
    var before: [Double]
    /// The measured response with the filter's own response added: a prediction, not a measurement.
    var after: [Double]
    var filter: [Float]
    var rate: Double
}

enum RoomMath {
    static let lowHz = 20.0
    static let maxBoostDB = 3.0
    static let maxCutDB = 15.0

    // MARK: Signals

    /// A logarithmic sine sweep from `f0` to `f1`, amplitude 1, with short fades at both ends.
    static func sweep(rate: Double, seconds: Double, f0: Double = 20, f1: Double = 20_000) -> [Double] {
        let n = Int(rate * seconds)
        let top = min(f1, rate * 0.45)
        let k = log(top / f0)
        let fadeIn = max(1, Int(rate * 0.05)), fadeOut = max(1, Int(rate * 0.01))
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / rate
            let phase = 2 * Double.pi * f0 * seconds / k * (exp(t / seconds * k) - 1)
            var g = 1.0
            if i < fadeIn { g = 0.5 - 0.5 * cos(Double.pi * Double(i) / Double(fadeIn)) }
            if n - 1 - i < fadeOut { g *= 0.5 - 0.5 * cos(Double.pi * Double(n - 1 - i) / Double(fadeOut)) }
            out[i] = sin(phase) * g
        }
        return out
    }

    static func powerOfTwo(_ n: Int) -> Int { var s = 1; while s < n { s <<= 1 }; return s }

    /// The impulse response that turns `sweep` into `recorded` (regularised spectral division). Circular, length a power of two.
    static func impulse(recorded: [Double], sweep: [Double]) -> [Double] {
        let size = powerOfTwo(recorded.count + sweep.count)
        var xr = sweep + [Double](repeating: 0, count: size - sweep.count), xi = [Double](repeating: 0, count: size)
        var yr = recorded + [Double](repeating: 0, count: size - recorded.count), yi = [Double](repeating: 0, count: size)
        DSPMath.fft(&xr, &xi, inverse: false)
        DSPMath.fft(&yr, &yi, inverse: false)
        var peak = 0.0
        for k in 0..<size { peak = max(peak, xr[k] * xr[k] + xi[k] * xi[k]) }
        let eps = max(peak * 1e-7, 1e-20)
        var hr = [Double](repeating: 0, count: size), hi = [Double](repeating: 0, count: size)
        for k in 0..<size {
            let d = xr[k] * xr[k] + xi[k] * xi[k] + eps
            hr[k] = (yr[k] * xr[k] + yi[k] * xi[k]) / d
            hi[k] = (yi[k] * xr[k] - yr[k] * xi[k]) / d
        }
        DSPMath.fft(&hr, &hi, inverse: true)
        return hr
    }

    static func peakIndex(_ h: [Double]) -> Int {
        var best = 0.0, at = 0
        for (i, v) in h.enumerated() where abs(v) > best { best = abs(v); at = i }
        return at
    }

    /// The direct sound and half a second of the room, with soft edges.
    static func windowed(_ h: [Double], rate: Double) -> [Double] {
        let n = h.count
        guard n > 0 else { return [] }
        // the lead is long enough for low notes and far shorter than the gap to the sweep's distortion products
        let pre = min(n, Int(rate * 0.05)), post = min(n - pre, Int(rate * 0.5))
        let fade = max(1, min(post, Int(rate * 0.1)))
        let start = peakIndex(h) - pre
        var out = [Double](repeating: 0, count: pre + post)
        for i in 0..<out.count {
            var g = 1.0
            if i < pre / 2 { g = 0.5 - 0.5 * cos(Double.pi * Double(i) / Double(max(1, pre / 2))) }
            let left = out.count - 1 - i
            if left < fade { g *= 0.5 - 0.5 * cos(Double.pi * Double(left) / Double(fade)) }
            out[i] = h[((start + i) % n + n) % n] * g
        }
        return out
    }

    // MARK: Curves

    static func grid(low: Double = 20, high: Double = 20_000, perOctave: Double = 24) -> [Double] {
        var out: [Double] = []
        var i = 0.0
        while true {
            let f = low * pow(2, i / perOctave)
            if f > high { break }
            out.append(f); i += 1
        }
        return out
    }

    /// The magnitude response of `h` in dB at each grid frequency, power-averaged over `octaves` around it.
    static func response(_ h: [Double], rate: Double, freqs: [Double], octaves: Double) -> [Double] {
        let size = powerOfTwo(max(h.count, 65_536))
        var re = h + [Double](repeating: 0, count: size - h.count), im = [Double](repeating: 0, count: size)
        DSPMath.fft(&re, &im, inverse: false)
        var sums = [0.0]
        sums.reserveCapacity(size / 2 + 2)
        for k in 0...(size / 2) { sums.append(sums[k] + re[k] * re[k] + im[k] * im[k]) }
        let perHz = Double(size) / rate
        return freqs.map { f in
            let lo = max(0, min(size / 2, Int((f * pow(2, -octaves / 2) * perHz).rounded())))
            let hi = max(lo, min(size / 2, Int((f * pow(2, octaves / 2) * perHz).rounded())))
            let mean = (sums[hi + 1] - sums[lo]) / Double(hi - lo + 1)
            return 10 * log10(max(mean, 1e-20))
        }
    }

    /// The power average of several curves on one grid.
    static func average(_ curves: [[Double]]) -> [Double] {
        guard let first = curves.first else { return [] }
        return first.indices.map { i in
            var sum = 0.0
            for c in curves { sum += pow(10, c[i] / 10) }
            return 10 * log10(max(sum / Double(curves.count), 1e-20))
        }
    }

    // MARK: Microphone calibration

    struct CalibrationPoint: Equatable { var freq: Double; var db: Double }

    /// Lines of "frequency dB", separated by spaces, tabs, commas or semicolons. Other lines are ignored.
    static func parseCalibration(_ text: String) -> [CalibrationPoint] {
        var out: [CalibrationPoint] = []
        for line in text.split(whereSeparator: \.isNewline).prefix(20_000) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," || $0 == ";" })
            guard parts.count >= 2, let f = Double(parts[0]), let d = Double(parts[1]), f.isFinite, d.isFinite, f > 0, f < 1_000_000, abs(d) <= 60 else { continue }
            out.append(CalibrationPoint(freq: f, db: d))
        }
        return out.sorted { $0.freq < $1.freq }
    }

    /// Linear in log frequency, held at the ends. 0 with no points.
    static func calibrationDB(_ points: [CalibrationPoint], at f: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if f <= first.freq { return first.db }
        if f >= last.freq { return last.db }
        guard let i = points.firstIndex(where: { $0.freq >= f }), i > 0 else { return first.db }
        let a = points[i - 1], b = points[i]
        let span = log(b.freq / a.freq)
        return span > 0 ? a.db + (b.db - a.db) * log(f / a.freq) / span : b.db
    }

    // MARK: Correction

    /// The level the correction aims at: the median of the response in the corrected range.
    static func target(_ freqs: [Double], _ response: [Double], upperHz: Double) -> Double {
        let inside = freqs.indices.filter { freqs[$0] >= 30 && freqs[$0] <= upperHz }.map { response[$0] }.sorted()
        return inside.isEmpty ? 0 : inside[inside.count / 2]
    }

    /// The correction in dB per grid point. `fine` is lightly smoothed, `broad` heavily. Cuts follow `fine`; boosts follow `broad`, stay
    /// within `maxBoostDB` and are left out where there is a deep narrow dip. Nothing outside `lowHz`…`upperHz`.
    static func correction(freqs: [Double], fine: [Double], broad: [Double], target: Double, upperHz: Double) -> [Double] {
        freqs.indices.map { i in
            let f = freqs[i]
            guard f >= lowHz, f <= upperHz else { return 0 }
            var c = target - fine[i]
            if c > 0 {
                let dip = fine[i] < broad[i] - 6
                c = dip ? 0 : min(c, max(0, target - broad[i]), maxBoostDB)
            }
            c = max(c, -maxCutDB)
            // eases to nothing over the last third of an octave at the top and the first few hertz at the bottom
            let top = min(1, max(0, log2(upperHz / f) * 3))
            let bottom = min(1, max(0, log2(f / lowHz) * 3))
            return c * top * bottom
        }
    }

    /// A minimum-phase FIR with the magnitude of the correction curve (cepstrum method).
    static func filter(freqs: [Double], correctionDB: [Double], rate: Double) -> [Float] {
        let size = rate > 100_000 ? 262_144 : 131_072
        let points = zip(freqs, correctionDB).map { CalibrationPoint(freq: $0.0, db: $0.1) }
        let low = freqs.first ?? lowHz, high = freqs.last ?? 20_000
        var re = [Double](repeating: 0, count: size), im = [Double](repeating: 0, count: size)
        for k in 0...(size / 2) {
            let f = Double(k) * rate / Double(size)
            let d = f < low || f > high ? 0 : calibrationDB(points, at: f)
            let v = d * log(10) / 20
            re[k] = v
            if k > 0 && k < size / 2 { re[size - k] = v }
        }
        DSPMath.fft(&re, &im, inverse: true)
        var cr = [Double](repeating: 0, count: size), ci = [Double](repeating: 0, count: size)
        cr[0] = re[0]
        for k in 1..<(size / 2) { cr[k] = 2 * re[k] }
        cr[size / 2] = re[size / 2]
        DSPMath.fft(&cr, &ci, inverse: false)
        for k in 0..<size { let m = exp(cr[k]), p = ci[k]; cr[k] = m * cos(p); ci[k] = m * sin(p) }
        DSPMath.fft(&cr, &ci, inverse: true)
        let taps = min(size / 2, Int(rate * 0.34))
        let fade = taps / 4
        return (0..<taps).map { i in
            let left = taps - 1 - i
            let g = left < fade ? 0.5 - 0.5 * cos(Double.pi * Double(left) / Double(fade)) : 1
            return Float(cr[i] * g)
        }
    }

    /// From the measured spots (each a fine and a broad curve on `freqs`) to the filter and the predicted result.
    static func design(freqs: [Double], fine: [[Double]], broad: [[Double]], upperHz: Double, rate: Double) -> RoomDesign? {
        guard !fine.isEmpty, fine.count == broad.count, !freqs.isEmpty else { return nil }
        let upper = min(max(upperHz, 40), 20_000)
        let f = average(fine), b = average(broad)
        let goal = target(freqs, f, upperHz: upper)
        let curve = correction(freqs: freqs, fine: f, broad: b, target: goal, upperHz: upper)
        let taps = filter(freqs: freqs, correctionDB: curve, rate: rate)
        let own = response(taps.map { Double($0) }, rate: rate, freqs: freqs, octaves: 1.0 / 6)
        let before = f.map { $0 - goal }
        return RoomDesign(freqs: freqs, before: before, after: zip(before, own).map { $0.0 + $0.1 }, filter: taps, rate: rate)
    }

    // MARK: Files and checks

    /// A mono 32-bit float WAV.
    static func wav(_ samples: [Float], rate: Double) -> Data {
        var d = Data()
        func le32(_ v: Int) { for k in 0..<4 { d.append(UInt8(truncatingIfNeeded: v >> (8 * k))) } }
        func le16(_ v: Int) { for k in 0..<2 { d.append(UInt8(truncatingIfNeeded: v >> (8 * k))) } }
        d.append(contentsOf: Array("RIFF".utf8)); le32(36 + samples.count * 4)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); le32(16)
        le16(3); le16(1); le32(Int(rate)); le32(Int(rate) * 4); le16(4); le16(32)
        d.append(contentsOf: Array("data".utf8)); le32(samples.count * 4)
        for s in samples { le32(Int(s.bitPattern)) }
        return d
    }

    /// `recorded` starts with `lead` frames of room noise, followed by the sweep.
    static func problem(_ recorded: [Double], lead: Int, sweepFrames: Int) -> RoomRecordingProblem? {
        guard lead > 0, recorded.count > lead else { return .tooQuiet }
        var peak = 0.0
        for v in recorded { peak = max(peak, abs(v)) }
        if peak >= 0.99 { return .clipped }
        func rms(_ a: Int, _ b: Int) -> Double {
            guard b > a else { return 0 }
            var s = 0.0
            for i in a..<b { s += recorded[i] * recorded[i] }
            return (s / Double(b - a)).squareRoot()
        }
        let noise = rms(lead / 5, lead * 4 / 5)
        let signal = rms(lead, min(recorded.count, lead + sweepFrames))
        if peak < 0.006 || signal < noise * 5.6 { return .tooQuiet }            // under -44 dBFS peak, or less than 15 dB over the noise
        return nil
    }

    // MARK: Capture

    struct Spot: Sendable {
        var fine: [Double]
        var broad: [Double]
        var rate: Double
    }

    static let sweepSeconds = 6.0

    static func rate(output: AudioDeviceID, mic: AudioDeviceID) -> Double? {
        guard let out = OutputDevice(id: output), let inp = OutputDevice(id: mic) else { return nil }
        return [48_000.0, 44_100, 96_000].first { out.canRun(at: $0) && inp.canRun(at: $0) }
    }

    /// Plays one sweep on the output's first two channels and records the microphone. Blocking. Device volumes are not touched.
    static func capture(output: AudioDeviceID, mic: AudioDeviceID, levelDB: Double, calibration: [CalibrationPoint], rate: Double, abort: Atomic<Bool>) throws -> Spot {
        guard let out = OutputDevice(id: output), let inp = output == mic ? out : OutputDevice(id: mic) else { throw AureonError.message("A chosen device is gone.") }
        defer { out.restore(); if inp !== out { inp.restore() } }
        guard out.setRate(rate), inp.setRate(rate) else { throw AureonError.message("Could not set \(Int(rate)) Hz on both devices.") }
        let amplitude = pow(10, min(max(levelDB, -60), -12) / 20)
        let tone = sweep(rate: rate, seconds: sweepSeconds)
        let lead = Int(rate * 0.6)
        var play = [Int32](repeating: 0, count: lead * 2)
        play.reserveCapacity((lead + tone.count) * 2)
        for v in tone { let s = Int32(v * amplitude * 2_147_483_000); play.append(s); play.append(s) }
        let take = try PlayRecorder.run(output: output, input: mic, rate: rate, play: play, recordFrames: lead + tone.count + Int(rate * 1.2), abort: abort)
        let recorded: [Double] = (0..<(take.samples.count / 2)).map { Double(take.samples[$0 * 2]) / 2_147_483_648 }
        if let p = problem(recorded, lead: lead, sweepFrames: tone.count) { throw AureonError.message(p.text) }
        let h = windowed(impulse(recorded: recorded, sweep: tone.map { $0 * amplitude }), rate: rate)
        let freqs = grid()
        let cal = freqs.map { calibrationDB(calibration, at: $0) }
        let fine = zip(response(h, rate: rate, freqs: freqs, octaves: 1.0 / 6), cal).map { $0.0 - $0.1 }
        let broad = zip(response(h, rate: rate, freqs: freqs, octaves: 1), cal).map { $0.0 - $0.1 }
        return Spot(fine: fine, broad: broad, rate: rate)
    }
}
