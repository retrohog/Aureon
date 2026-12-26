import Foundation
#if canImport(CoreML)
import CoreML
#endif

/// One preparation, so that it can be stopped.
final class VoiceJob: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
}

/// Prepares one song at a time, away from playback: decode, bring to the model's rate, separate, bring back, keep.
final class VoicePreparer: @unchecked Sendable {
    static let modelRate = 44_100.0
    typealias Resample = (FrameSource, Double) -> FrameSource?

    private let cache: VoiceCache
    private let shape: VoiceShape
    private let load: () throws -> VoiceModel
    private let open: (String) throws -> FrameSource
    private let resample: Resample
    private let queue = DispatchQueue(label: "aureon.voice", qos: .utility)
    private var model: VoiceModel?                  // queue only
    private var jobs = 0                            // queue only: counts, so an old idle timer does nothing
    var idleSeconds = 60.0

    init(cache: VoiceCache, shape: VoiceShape = VoiceShape(), load: @escaping () throws -> VoiceModel,
         open: @escaping (String) throws -> FrameSource, resample: @escaping Resample) {
        self.cache = cache; self.shape = shape; self.load = load; self.open = open; self.resample = resample
    }

    func prepare(path: String, job: VoiceJob, progress: @escaping (Double, [VoiceRemoval.Column]) -> Void,
                 done: @escaping (Result<[VoiceRemoval.Column], Error>) -> Void) {
        queue.async { [self] in
            jobs += 1
            let this = jobs
            let result = Result { try autoreleasepoolIfAny { try run(path, job, progress) } }
            if !job.isCancelled { done(result) }
            queue.asyncAfter(deadline: .now() + idleSeconds) { [weak self] in if self?.jobs == this { self?.model = nil } }
        }
    }

    func unload() { queue.async { [self] in model = nil } }

    private struct Stopped: Error {}
    private struct Refused: LocalizedError { var errorDescription: String? }

    private func autoreleasepoolIfAny<T>(_ body: () throws -> T) rethrows -> T {
#if canImport(ObjectiveC)
        try autoreleasepool(invoking: body)
#else
        try body()
#endif
    }

    private func check(_ job: VoiceJob) throws {
        if job.isCancelled { throw Stopped() }
    }

    /// Between segments: a hot Mac gets a pause, a very hot one waits.
    private func cool(_ job: VoiceJob) throws {
#if canImport(Darwin)
        if ProcessInfo.processInfo.thermalState == .serious { Thread.sleep(forTimeInterval: 2) }
        while ProcessInfo.processInfo.thermalState == .critical { try check(job); Thread.sleep(forTimeInterval: 1) }
#endif
        try check(job)
    }

    private func run(_ path: String, _ job: VoiceJob, _ progress: @escaping (Double, [VoiceRemoval.Column]) -> Void) throws -> [VoiceRemoval.Column] {
        try check(job)
        let song = Counting(try open(path))
        let rate = song.info.sampleRate
        guard song.info.channels == 2, !song.info.isDoP, !song.info.isLive else { throw Refused(errorDescription: "Only stereo songs can be prepared") }
        var source: FrameSource = song
        if rate != Self.modelRate {
            guard let r = resample(song, Self.modelRate) else { throw Refused(errorDescription: "The rate of this song cannot be converted") }
            source = r
        }
        let loaded: VoiceModel
        if let model { loaded = model } else { loaded = try load(); model = loaded }

        guard let kept = try cache.writer(path: path, rate: rate) else { throw Refused(errorDescription: "The song could not be read") }
        // at another rate the voice is first written at the model's rate, then read back through the converter
        let middle = rate == Self.modelRate ? nil : VoiceCache(directory: cache.directory.appendingPathComponent("work", isDirectory: true), version: { "work" })
        defer { middle?.removeAll(); kept.discard() }
        let atModel = try middle?.writer(path: path, rate: Self.modelRate)

        let expected = max(1, Double(source.info.totalFrames))
        var meter = Meter(total: Int(expected))
        var mix: [Float] = []                       // the song at the model's rate, not yet answered
        var answered = 0
        let overlap = VoiceOverlap(shape: shape, separate: { [self] pair in
            try cool(job)
            return try autoreleasepoolIfAny { try loaded.voice(left: pair.left, right: pair.right) }
        }, emit: { voice in
            var out = [Float](repeating: 0, count: voice.left.count * 2)
            for f in voice.left.indices { out[f * 2] = voice.left[f]; out[f * 2 + 1] = voice.right[f] }
            try (atModel ?? kept).append(out)
            meter.add(voice: out, song: mix)
            mix.removeFirst(min(mix.count, out.count))
            answered += voice.left.count
            progress(min(0.99, Double(answered) / expected), meter.columns(upTo: answered))
        })

        var raw = [Int32](repeating: 0, count: 65_536 * 2)
        while true {
            try check(job)
            let n = raw.withUnsafeMutableBufferPointer { source.read(into: $0.baseAddress!, frames: 65_536) }
            if n == 0 { break }
            var left = [Float](repeating: 0, count: n), right = left
            for f in 0..<n { left[f] = Float(raw[f * 2]) / 2_147_483_648; right[f] = Float(raw[f * 2 + 1]) / 2_147_483_648; mix.append(left[f]); mix.append(right[f]) }
            try overlap.push(left: left, right: right)
        }
        try overlap.finish()
        try check(job)
        meter.total = answered
        let columns = meter.columns(upTo: answered, all: true)

        if let atModel, let middle {
            try atModel.commit(columns: columns)
            guard let voice = middle.track(path: path), let back = resample(VoiceTrackSource(voice), rate) else { throw Refused(errorDescription: "The voice could not be converted back") }
            // the two conversions can be a frame or two out in length: the voice is cut or padded to the song's
            var left = song.frames
            var out = [Int32](repeating: 0, count: 65_536 * 2)
            while left > 0 {
                try check(job)
                var n = out.withUnsafeMutableBufferPointer { back.read(into: $0.baseAddress!, frames: min(65_536, left)) }
                if n == 0 { n = min(65_536, left); for k in 0..<(n * 2) { out[k] = 0 } }
                try kept.append(out[0..<(n * 2)].map { Float($0) / 2_147_483_648 })
                left -= n
            }
        }
        try kept.commit(columns: columns)
        return columns
    }

    /// Why a song cannot be prepared, or nil when it can. Opens the file.
    static func unsupported(_ path: String) -> String? {
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return "Not available for radio and streams" }
        if !FileManager.default.fileExists(atPath: path) { return "Only songs on this Mac can be prepared" }
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "dsf" || ext == "dff" { return "Not available for DSD" }
#if canImport(AudioToolbox)
        guard let f = try? openLossless(path: path) else { return "This song could not be read" }
        if f.info.channels != 2 { return "Works on stereo songs only" }
#endif
        return nil
    }

    /// Counts what is read, so the true length of the song is known.
    private final class Counting: FrameSource {
        private let upstream: FrameSource
        private var at = 0
        private(set) var frames = 0
        var info: StreamInfo { upstream.info }
        init(_ upstream: FrameSource) { self.upstream = upstream }
        func read(into buf: UnsafeMutablePointer<Int32>, frames n: Int) -> Int {
            let got = upstream.read(into: buf, frames: n)
            at += got; frames = max(frames, at)
            return got
        }
        func seek(to frame: Int64) { upstream.seek(to: frame); at = Int(frame) }
    }

    /// Loudness of voice and music in equal slices of the song.
    private struct Meter {
        var total: Int
        private var at = 0
        private var sums: [(voice: Double, music: Double, count: Int)] = Array(repeating: (0, 0, 0), count: VoiceRemoval.columnCount)
        init(total: Int) { self.total = max(1, total) }

        mutating func add(voice: [Float], song: [Float]) {
            for f in 0..<(voice.count / 2) {
                let i = min(VoiceRemoval.columnCount - 1, at * VoiceRemoval.columnCount / total)
                for c in 0..<2 {
                    let v = Double(voice[f * 2 + c]), m = Double(f * 2 + c < song.count ? song[f * 2 + c] : 0) - v
                    sums[i].voice += v * v; sums[i].music += m * m
                }
                sums[i].count += 2
                at += 1
            }
        }

        func columns(upTo frames: Int, all: Bool = false) -> [VoiceRemoval.Column] {
            // -48 dB and below reads as nothing
            func level(_ sum: Double, _ count: Int) -> Float { count == 0 || sum <= 0 ? 0 : Float(max(0, min(1, (10 * log10(sum / Double(count)) + 48) / 48))) }
            let n = all ? VoiceRemoval.columnCount : min(VoiceRemoval.columnCount, frames * VoiceRemoval.columnCount / total)
            return sums[0..<n].map { VoiceRemoval.Column(voice: level($0.voice, $0.count), music: level($0.music, $0.count)) }
        }
    }
}

/// A kept voice read back as a stream.
final class VoiceTrackSource: FrameSource {
    private let track: VoiceTrack
    private var at = 0
    let info: StreamInfo
    init(_ track: VoiceTrack) {
        self.track = track
        info = StreamInfo(sampleRate: track.rate, channels: 2, sourceBits: 16, totalFrames: Int64(track.frames), codec: "PCM")
    }
    func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
        let n = track.read(at: at, into: buf, frames: frames)
        at += n
        return n
    }
    func seek(to frame: Int64) { at = max(0, min(Int(frame), track.frames)) }
}

#if canImport(CoreML) && canImport(AudioToolbox)
extension VoicePreparer {
    static let shared = VoicePreparer(cache: .shared, load: { try CoreMLVoiceModel(url: try VoiceModelStore.shared.compiled()) },
                                      open: { try openLossless(path: $0) }, resample: { ResamplingSource($0, outRate: $1, config: .standard) })
}

final class CoreMLVoiceModel: VoiceModel {
    private let model: MLModel
    private let stft = VoiceSTFT()

    init(url: URL) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndGPU               // not the Neural Engine
        model = try MLModel(contentsOf: url, configuration: cfg)
    }

    private func layout(_ a: MLMultiArray) -> VoiceLayout {
        VoiceLayout(part: a.strides[1].intValue, bin: a.strides[2].intValue, frame: a.strides[3].intValue)
    }

    func voice(left: [Float], right: [Float]) throws -> (left: [Float], right: [Float]) {
        let shape = [1, 4, stft.shape.bins, stft.shape.frames].map { NSNumber(value: $0) }
        let input = try MLMultiArray(shape: shape, dataType: .float32)
        let x = input.dataPointer.assumingMemoryBound(to: Float.self)
        stft.forward(left, channel: 0, into: x, layout: layout(input))
        stft.forward(right, channel: 1, into: x, layout: layout(input))
        let result = try model.prediction(from: try MLDictionaryFeatureProvider(dictionary: ["spec": MLFeatureValue(multiArray: input)]))
        guard let out = result.featureValue(for: "voice")?.multiArrayValue, out.dataType == .float32, out.shape == shape else {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "The voice model is not the expected kind"])
        }
        let y = out.dataPointer.assumingMemoryBound(to: Float.self), l = layout(out)
        return withExtendedLifetime(out) { (stft.inverse(y, channel: 0, layout: l), stft.inverse(y, channel: 1, layout: l)) }
    }
}
#endif
