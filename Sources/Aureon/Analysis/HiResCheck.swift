import Foundation
import Accelerate

// "Is it really hi-res?": the long-term average spectrum of a file, taken from sections spread through it, and what its shape suggests.
// Everything here is an estimate from the sound alone, so every verdict is worded as "likely", and quiet or dull recordings get "cannot tell".

enum HiResVerdict: String, Codable {
    case genuine, upsampled, lossy, unclear
    var suspicious: Bool { self == .upsampled || self == .lossy }
}

/// Why a verdict is "cannot tell".
enum HiResReason: String, Codable { case none, quiet, dull, nothingAbove, lossyFile, dsd, unclearCut, tooShort }

struct HiResReport: Codable, Equatable {
    static let currentVersion = 1

    var verdict: HiResVerdict
    var reason: HiResReason = .none
    var cutoffHz: Double?
    var sampleRate: Double
    var sourceBits: Int
    var codec: String
    /// A 24-bit file whose lowest 8 bits were zero in every part checked.
    var paddedBits = false
    /// Level of each 250 Hz band in dB relative to a full-scale sine.
    var bands: [Float]
    var version = HiResReport.currentVersion

    private var spec: String { "\(sourceBits)/\(Int(sampleRate / 1000))" }
    private var overCD: Bool { sampleRate > 48_000 }
    private var cutText: String { cutoffHz.map { "\(Int(($0 / 1000).rounded())) kHz" } ?? "a low frequency" }
    private var codecName: String { codec.replacingOccurrences(of: " (lossy)", with: "").uppercased() }

    var headline: String {
        switch verdict {
        case .genuine:
            if paddedBits { return "Likely 16-bit inside" }
            return overCD ? "Looks like real hi-res" : "Nothing looks cut off"
        case .upsampled: return (cutoffHz ?? 0) <= 22_750 ? "Likely made from a CD" : "Likely upsampled"
        case .lossy: return "Likely made from a lossy file"
        case .unclear: return "Cannot tell"
        }
    }

    var sentence: String {
        var s: String
        switch verdict {
        case .genuine:
            s = overCD ? "There is music well above 22 kHz, more than a CD can hold." : "The spectrum reaches about as high as this format allows, with no sharp cut."
        case .upsampled:
            let stop = (cutoffHz ?? 0) <= 22_750 ? "where a CD stops" : "where a 48 kHz recording stops"
            s = "The file says \(spec), but almost everything stops near \(cutText), \(stop)."
        case .lossy:
            s = "The sound is cut off near \(cutText), which is typical of a lossy file saved again as \(codecName)."
        case .unclear:
            switch reason {
            case .quiet: s = "This recording is too quiet to judge."
            case .dull: s = "There is little high-frequency sound here, as with many old or soft recordings."
            case .nothingAbove: s = "There is nothing much above 24 kHz, but no sharp cut either. The recording may simply be like that."
            case .lossyFile: s = "This is a lossy file, so there is no lossless claim to check."
            case .dsd: s = "DSD files are not checked."
            case .unclearCut: s = "The sound stops near \(cutText). Some lossy files do that, and so do some studio filters."
            case .tooShort: s = "The file is too short to judge."
            case .none: s = "The spectrum does not point either way."
            }
        }
        if paddedBits { s += " It says 24-bit, but the lowest 8 bits were zero in every part checked, so it is likely 16-bit audio." }
        return s
    }

    var stamp: String {
        switch verdict {
        case .upsampled: return (cutoffHz ?? 0) <= 22_750 ? "\(spec), CD inside" : "\(spec), upsampled"
        case .lossy: return "\(codecName), lossy inside"
        default: return "\(codecName) \(spec)"
        }
    }

    var chartNote: String {
        switch verdict {
        case .genuine: return overCD ? "Music all the way up" : "No sharp cut"
        case .upsampled: return "Nothing above \(cutText)"
        case .lossy: return "Cut off at \(cutText)"
        case .unclear: return cutoffHz == nil ? "" : "Stops near \(cutText)"
        }
    }
}

/// The running average of the power spectrum over many Hann-windowed blocks.
final class SpectrumAccumulator {
    static let size = 8192
    static let bandHz = 250.0
    private let log2n = vDSP_Length(13)
    private let setup: FFTSetupD?
    private var window = [Double](repeating: 0, count: SpectrumAccumulator.size)
    private var power = [Double](repeating: 0, count: SpectrumAccumulator.size / 2)
    private var blocks = 0
    private var squares = 0.0
    private var samples = 0

    init() {
        setup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2))
        vDSP_hann_windowD(&window, vDSP_Length(Self.size), Int32(vDSP_HANN_DENORM))
    }
    deinit { if let setup { vDSP_destroy_fftsetupD(setup) } }

    /// Adds one block of exactly `size` samples of one channel.
    func add(_ x: [Double]) {
        let n = Self.size, half = Self.size / 2
        guard let setup, x.count == n else { return }
        var sq = 0.0
        vDSP_svesqD(x, 1, &sq, vDSP_Length(n))
        squares += sq; samples += n
        var y = [Double](repeating: 0, count: n)
        vDSP_vmulD(x, 1, window, 1, &y, 1, vDSP_Length(n))
        var re = [Double](repeating: 0, count: half), im = [Double](repeating: 0, count: half), mags = [Double](repeating: 0, count: half)
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                guard let rp = r.baseAddress, let ip = i.baseAddress else { return }
                var split = DSPDoubleSplitComplex(realp: rp, imagp: ip)
                y.withUnsafeBufferPointer { p in
                    p.baseAddress?.withMemoryRebound(to: DSPDoubleComplex.self, capacity: half) { vDSP_ctozD($0, 2, &split, 1, vDSP_Length(half)) }
                }
                vDSP_fft_zripD(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                vDSP_zvmagsD(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }
        mags[0] = 0                                             // DC and Nyquist are packed together here
        for k in 0..<half { power[k] += mags[k] }
        blocks += 1
    }

    var rmsDB: Double { samples > 0 && squares > 0 ? 10 * log10(squares / Double(samples)) : -200 }

    /// Mean level of each 250 Hz band; a full-scale sine reads about 0 dB in its bin.
    func bands(sampleRate: Double) -> [Float] {
        guard blocks > 0, sampleRate > 0 else { return [] }
        let binHz = sampleRate / Double(Self.size), count = Int(sampleRate / 2 / Self.bandHz)
        guard count > 0 else { return [] }
        let norm = pow(Double(Self.size) / 2, 2) * Double(blocks)
        return (0..<count).map { b in
            let lo = max(1, Int((Double(b) * Self.bandHz / binHz).rounded(.up)))
            let hi = min(Self.size / 2, Int((Double(b + 1) * Self.bandHz / binHz).rounded(.up)))
            guard hi > lo else { return -200 }
            var sum = 0.0
            for k in lo..<hi { sum += power[k] }
            return Float(10 * log10(max(sum / Double(hi - lo) / norm, 1e-20)))
        }
    }
}

enum HiResAnalyzer {
    static let sections = 16
    static let windowsPerSection = 8

    // MARK: judging

    /// Mean of the bands whose lower edge lies in `lo..<hi` Hz.
    private static func mean(_ bands: [Float], _ lo: Double, _ hi: Double) -> Double? {
        let a = max(0, Int((lo / SpectrumAccumulator.bandHz).rounded(.up)))
        let b = min(bands.count, Int((hi / SpectrumAccumulator.bandHz).rounded(.up)))
        guard b > a else { return nil }
        var sum = 0.0
        for i in a..<b { sum += Double(bands[i]) }
        return sum / Double(b - a)
    }

    /// The highest frequency whose band is louder than `level`.
    private static func top(_ bands: [Float], above level: Double) -> Double? {
        guard let i = bands.lastIndex(where: { Double($0) > level }) else { return nil }
        return Double(i + 1) * SpectrumAccumulator.bandHz
    }

    /// The sharpest shelf above 14 kHz, if there is one: a steep drop after which everything stays low.
    private static func cliff(_ bands: [Float], sampleRate: Double, reference: Double) -> Double? {
        let step = SpectrumAccumulator.bandHz, nyquist = sampleRate / 2
        var best: (edge: Double, drop: Double, below: Double)?
        var e = 14_000.0
        while e <= nyquist - 1_000 {
            defer { e += step }
            guard let below = mean(bands, e - 1_500, e - 250), let above = mean(bands, e + 750, min(e + 2_250, nyquist)) else { continue }
            let drop = below - above
            guard drop >= 30, below > reference - 50 else { continue }
            let first = Int(((e + 750) / step).rounded(.up))
            if first < bands.count, Double(bands[first...].max() ?? -200) > below - 24 { continue }
            if drop > (best?.drop ?? 0) { best = (e, drop, below) }
        }
        guard let best else { return nil }
        let start = max(0, Int((best.edge - 1_500) / step))
        for i in start..<bands.count where Double(bands[i]) < best.below - 20 { return Double(i) * step }
        return best.edge
    }

    static func judge(bands: [Float], sampleRate: Double, rmsDB: Double) -> (verdict: HiResVerdict, cutoff: Double?, reason: HiResReason) {
        if rmsDB < -55 { return (.unclear, nil, .quiet) }
        let step = SpectrumAccumulator.bandHz
        let low = Int(1_000 / step), high = Int(6_000 / step)
        guard bands.count > high else { return (.unclear, nil, .dull) }
        let middle = bands[low..<high].sorted()
        let reference = Double(middle[middle.count / 2])
        if reference < -120 { return (.unclear, nil, .quiet) }
        guard let upper = mean(bands, 12_000, 14_500), upper > reference - 45 else { return (.unclear, nil, .dull) }
        let hiRate = sampleRate > 48_000
        if let cut = cliff(bands, sampleRate: sampleRate, reference: reference) {
            let cd = (20_500...22_750).contains(cut) || (23_000...24_750).contains(cut)
            let lossyShelf = (15_000...16_750).contains(cut) || (18_250..<20_500).contains(cut)
            if hiRate {
                if cd { return (.upsampled, cut, .none) }
                if lossyShelf { return (.lossy, cut, .none) }
                if cut > 24_750 { return (.genuine, cut, .none) }
                return (.unclear, cut, .unclearCut)
            }
            // on a CD a roll-off at 20 kHz is as often a studio filter as a lossy source
            if lossyShelf, cut < 19_750 { return (.lossy, cut, .none) }
            if cut >= 20_500 { return (.genuine, cut, .none) }
            return (.unclear, cut, .unclearCut)
        }
        if hiRate {
            let ultra = mean(bands, 25_000, min(35_000, sampleRate / 2 - 1_000)) ?? -200
            if ultra > max(reference - 65, -150) { return (.genuine, top(bands, above: reference - 65), .none) }
            return (.unclear, top(bands, above: reference - 55), .nothingAbove)
        }
        if let m = mean(bands, 16_000, 18_000), m > reference - 50 { return (.genuine, top(bands, above: reference - 55), .none) }
        return (.unclear, nil, .dull)
    }

    /// True when a 24-bit file's samples (left-justified in 32 bits) never use their lowest 8 bits.
    static func paddedBits(nonZero: Int, usingLowByte: Int) -> Bool { nonZero > 1_000 && usingLowByte == 0 }

    static func countLowByte(_ x: UnsafePointer<Int32>, count: Int, nonZero: inout Int, usingLowByte: inout Int) {
        guard count > 0 else { return }
        for i in 0..<count where x[i] != 0 {
            nonZero += 1
            if UInt32(bitPattern: x[i]) & 0x0000_FF00 != 0 { usingLowByte += 1 }
        }
    }

    private static func report(_ acc: SpectrumAccumulator, sampleRate: Double, bits: Int, codec: String, padded: Bool) -> HiResReport {
        let bands = acc.bands(sampleRate: sampleRate)
        var j = judge(bands: bands, sampleRate: sampleRate, rmsDB: acc.rmsDB)
        if codec.lowercased().contains("lossy") { j = (.unclear, j.cutoff, .lossyFile) }
        return HiResReport(verdict: j.verdict, reason: j.reason, cutoffHz: j.cutoff, sampleRate: sampleRate, sourceBits: bits, codec: codec, paddedBits: padded, bands: bands)
    }

    /// Interleaved samples already in memory (tests).
    static func analyze(samples: [Float], sampleRate: Double, channels: Int = 1, bits: Int = 24, codec: String = "FLAC") -> HiResReport {
        let acc = SpectrumAccumulator(), n = SpectrumAccumulator.size
        let frames = samples.count / max(1, channels)
        var start = 0, taken = 0
        while start + n <= frames, taken < sections * windowsPerSection {
            for c in 0..<min(2, channels) { acc.add((0..<n).map { Double(samples[(start + $0) * channels + c]) }) }
            start += n / 2; taken += 1
        }
        if taken == 0 { return HiResReport(verdict: .unclear, reason: .tooShort, sampleRate: sampleRate, sourceBits: bits, codec: codec, bands: []) }
        return report(acc, sampleRate: sampleRate, bits: bits, codec: codec, padded: false)
    }

    /// Reads sections spread through a file. Call off the main thread; `cancelled` is polled between sections.
    static func analyze(path: String, cancelled: () -> Bool = { false }) -> HiResReport? {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "dsf" || ext == "dff" { return HiResReport(verdict: .unclear, reason: .dsd, sampleRate: 0, sourceBits: 1, codec: "DSD", bands: []) }
        guard let f = try? openLossless(path: path) else { return nil }
        let info = f.info, ch = info.channels, n = SpectrumAccumulator.size
        guard ch > 0, ch <= 32, info.sampleRate > 0, info.sampleRate <= 1_000_000 else { return nil }
        let length = n + (windowsPerSection - 1) * n / 2
        guard info.totalFrames >= Int64(n), info.sourceBits != 1 else {
            return HiResReport(verdict: .unclear, reason: info.sourceBits == 1 ? .dsd : .tooShort, sampleRate: info.sampleRate, sourceBits: info.sourceBits, codec: info.codec, bands: [])
        }
        let acc = SpectrumAccumulator()
        var buf = [Int32](repeating: 0, count: length * ch)
        var nonZero = 0, low = 0
        let count = info.totalFrames > Int64(length * sections) ? sections : max(1, Int(info.totalFrames / Int64(length)))
        for s in 0..<count {
            if cancelled() { return nil }
            let at = count == 1 ? 0.5 : 0.05 + 0.9 * Double(s) / Double(count - 1)
            let first = max(0, min(Int64(Double(info.totalFrames) * at) - Int64(length / 2), info.totalFrames - Int64(length)))
            f.seek(to: first)
            var got = 0
            buf.withUnsafeMutableBufferPointer { p in
                guard let base = p.baseAddress else { return }
                while got < length { let r = f.read(into: base + got * ch, frames: length - got); if r <= 0 { break }; got += r }
                if info.sourceBits == 24 { countLowByte(base, count: got * ch, nonZero: &nonZero, usingLowByte: &low) }
            }
            var w = 0
            while w + n <= got {
                for c in 0..<min(2, ch) { acc.add((0..<n).map { Double(buf[(w + $0) * ch + c]) / 2_147_483_648 }) }
                w += n / 2
            }
        }
        if acc.bands(sampleRate: info.sampleRate).isEmpty { return HiResReport(verdict: .unclear, reason: .tooShort, sampleRate: info.sampleRate, sourceBits: info.sourceBits, codec: info.codec, bands: []) }
        return report(acc, sampleRate: info.sampleRate, bits: info.sourceBits, codec: info.codec, padded: paddedBits(nonZero: nonZero, usingLowByte: low))
    }
}

/// Keeps finished checks on disk, keyed by path, modification time and size, so a file is only read once.
final class HiResCache: @unchecked Sendable {
    static let shared: HiResCache = {
        if ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil || ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil || ProcessInfo.processInfo.arguments.contains("selftest") {
            return HiResCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent("aureon-hires", isDirectory: true))
        }
        return HiResCache(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Aureon/HiRes", isDirectory: true))
    }()

    private struct Entry: Codable { var path: String; var mtime: Double; var size: Int; var result: HiResReport }
    private let dir: URL
    private let lock = NSLock()
    private var memory: [String: HiResReport] = [:]

    init(directory: URL) { dir = directory; try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

    private func stamp(_ path: String) -> (mtime: Double, size: Int)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return ((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, (a[.size] as? Int) ?? 0)
    }

    private func file(for path: String) -> URL {
        var h: UInt64 = 1469598103934665603
        for b in path.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return dir.appendingPathComponent(String(h, radix: 16) + ".json")
    }

    func cached(path: String) -> HiResReport? {
        guard let st = stamp(path) else { return nil }
        lock.lock(); defer { lock.unlock() }
        let key = "\(path)|\(st.mtime)|\(st.size)"
        if let m = memory[key] { return m }
        guard let d = try? Data(contentsOf: file(for: path)), let e = try? JSONDecoder().decode(Entry.self, from: d),
              e.path == path, e.mtime == st.mtime, e.size == st.size, e.result.version == HiResReport.currentVersion else { return nil }
        memory[key] = e.result
        return e.result
    }

    func store(_ r: HiResReport, path: String) {
        guard let st = stamp(path) else { return }
        lock.lock(); defer { lock.unlock() }
        memory["\(path)|\(st.mtime)|\(st.size)"] = r
        if let d = try? JSONEncoder().encode(Entry(path: path, mtime: st.mtime, size: st.size, result: r)) { try? d.write(to: file(for: path), options: .atomic) }
    }

    /// The check of a file, from the cache when it is current, else computed now.
    func analysis(path: String, cancelled: () -> Bool = { false }) -> HiResReport? {
        if let c = cached(path: path) { return c }
        guard let r = HiResAnalyzer.analyze(path: path, cancelled: cancelled) else { return nil }
        store(r, path: path)
        return r
    }
}

/// Which albums of the library are worth checking, and what a few checked songs say about an album.
enum HiResScan {
    static let songsPerAlbum = 3

    struct Candidate { var id: String; var title: String; var artist: String; var paths: [String] }

    /// Local lossless albums that claim more than CD quality, with their longest songs.
    static func candidates(_ tracks: [TrackDTO]) -> [Candidate] {
        var by: [String: [TrackDTO]] = [:]
        for t in tracks where !RemoteMedia.isRemote(t.path) && !DuplicateFinder.isLossy(t) && t.bitDepth != 1 && (t.bitDepth > 16 || t.sampleRate > 48_000) {
            by[t.releaseID ?? t.path, default: []].append(t)
        }
        return by.map { id, list in
            let longest = list.sorted { ($0.duration, $1.path) > ($1.duration, $0.path) }.prefix(songsPerAlbum)
            return Candidate(id: id, title: list[0].releaseTitle ?? list[0].title, artist: list[0].primaryArtistLine, paths: longest.map(\.path))
        }.sorted { ($0.artist.lowercased(), $0.title.lowercased()) < ($1.artist.lowercased(), $1.title.lowercased()) }
    }

    /// A short reason when most of the songs that could be judged look doubtful, else nil.
    static func flag(_ reports: [HiResReport]) -> String? {
        let judged = reports.filter { $0.verdict != .unclear }
        let bad = judged.filter { $0.verdict.suspicious || $0.paddedBits }
        guard !bad.isEmpty, bad.count * 2 > judged.count else { return nil }
        if bad.contains(where: { $0.verdict == .lossy }) { return "Likely made from a lossy file" }
        if bad.contains(where: { $0.verdict == .upsampled }) { return "Likely upsampled" }
        return "Likely 16-bit in a 24-bit file"
    }
}
