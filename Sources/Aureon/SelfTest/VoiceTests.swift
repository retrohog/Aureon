import Foundation

private final class VoiceTestSong: FrameSource {
    let samples: [Int32]
    let info: StreamInfo
    private var pos = 0
    init(_ samples: [Int32], rate: Double = 44_100) {
        self.samples = samples
        info = StreamInfo(sampleRate: rate, channels: 2, sourceBits: 24, totalFrames: Int64(samples.count / 2), codec: "PCM")
    }
    func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
        let n = max(0, min(min(frames, 1000), samples.count / 2 - pos))
        for k in 0..<(n * 2) { buf[k] = samples[pos * 2 + k] }
        pos += n
        return n
    }
    func seek(to frame: Int64) { pos = max(0, min(Int(frame), samples.count / 2)) }
}

/// The "voice" is half of what it is given.
private final class HalfModel: VoiceModel {
    func voice(left: [Float], right: [Float]) throws -> (left: [Float], right: [Float]) { (left.map { $0 / 2 }, right.map { $0 / 2 }) }
}

private let small = VoiceShape(size: 64, hop: 16, segment: 800, step: 400, fade: 80)

private func noise(_ n: Int, seed: Int = 1) -> [Float] {
    var x = UInt32(seed)
    return (0..<n).map { _ in x = x &* 1_664_525 &+ 1_013_904_223; return Float(x >> 16) / 65_536 - 0.5 }
}

private func emptyDir(_ name: String) -> URL {
    let d = tempDir(name)
    _ = try? FileManager.default.removeItem(at: d)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

/// The joining as the model's own code does it, over whole arrays.
private func wholeSong(_ mix: [Float], _ s: VoiceShape, _ separate: (Int, [Float]) -> [Float]) -> [Float] {
    let length = mix.count
    if length == 0 { return [] }
    let border = length > 2 * s.border ? s.border : 0
    var x = mix
    if border > 0 { x = Array(mix[1...border].reversed()) + mix + Array(mix[(length - 1 - border)..<(length - 1)].reversed()) }
    var starts = [0]
    while starts.last! + s.segment < x.count { starts.append(starts.last! + s.step) }
    var acc = [Float](repeating: 0, count: x.count), weights = acc
    for (k, at) in starts.enumerated() {
        var seg = Array(x[at..<min(at + s.segment, x.count)])
        let n = seg.count
        if n < s.segment {
            if n > s.segment / 2 { seg += (0..<(s.segment - n)).map { seg[n - 2 - $0] } } else { seg += [Float](repeating: 0, count: s.segment - n) }
        }
        let y = separate(k, seg)
        var w = [Float](repeating: 1, count: s.segment)
        for i in 0..<s.fade {
            if k > 0 { w[i] = Float(i) / Float(s.fade - 1) }
            if k < starts.count - 1 { w[s.segment - 1 - i] = Float(i) / Float(s.fade - 1) }
        }
        for i in 0..<n { acc[at + i] += y[i] * w[i]; weights[at + i] += w[i] }
    }
    return (border..<(border + length)).map { acc[$0] / max(weights[$0], 1e-12) }
}

private func joined(_ mix: [Float], _ separate: @escaping (Int, [Float]) -> [Float]) -> [Float] {
    var out: [Float] = [], k = 0
    let o = VoiceOverlap(shape: small, separate: { p in defer { k += 1 }; return (separate(k, p.left), separate(k, p.right)) }, emit: { out += $0.left })
    var at = 0, piece = 1
    while at < mix.count {
        let n = min(piece, mix.count - at)
        try! o.push(left: Array(mix[at..<(at + n)]), right: Array(mix[at..<(at + n)]))
        at += n; piece = piece * 3 % 1009
    }
    try! o.finish()
    return out
}

struct VoiceTests {
    func transformRoundTrip() {
        let stft = VoiceSTFT(shape: small, fft: PlainFFT())
        // rows padded as Core ML may pad them
        let layout = VoiceLayout(part: small.bins * 56, bin: 56, frame: 1)
        var spec = [Float](repeating: 0, count: 4 * layout.part)
        let audio = [noise(small.segment), noise(small.segment, seed: 2)]
        spec.withUnsafeMutableBufferPointer { s in
            for c in 0..<2 { stft.forward(audio[c], channel: c, into: s.baseAddress!, layout: layout) }
            for c in 0..<2 {
                let back = stft.inverse(s.baseAddress!, channel: c, layout: layout)
                expect(back.count == small.segment && zip(back, audio[c]).allSatisfy { abs($0 - $1) < 1e-5 }, "channel \(c) comes back")
            }
        }
#if canImport(Accelerate)
        var fast = [Float](repeating: 0, count: spec.count)
        fast.withUnsafeMutableBufferPointer { s in
            for c in 0..<2 { VoiceSTFT(shape: small).forward(audio[c], channel: c, into: s.baseAddress!, layout: layout) }
        }
        expect(zip(fast, spec).allSatisfy { abs($0 - $1) < 1e-4 }, "the fast transform agrees with the plain one")
#endif
    }

    func overlapMatchesTheReference() {
        let s = small
        // one length of each kind: empty, tiny, under and over half a segment, whole segments, exact multiples of the step
        for n in [0, 1, 7, 399, 400, 401, 799, 800, 801, 1200, 1600, 1601, 4000, 4321] {
            let mix = noise(n, seed: n + 1)
            let same = joined(mix) { _, seg in seg }
            expect(same.count == n && zip(same, mix).allSatisfy { abs($0 - $1) < 1e-6 }, "\(n) frames come back, got \(same.count)")
            // an answer that differs from segment to segment shows the weights
            let marked: (Int, [Float]) -> [Float] = { k, seg in seg.map { $0 + Float(k) } }
            let a = joined(mix, marked), b = wholeSong(mix, s, marked)
            expect(a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-5 }, "weights at \(n) frames")
        }
    }

    private func keep(_ voice: [Float], in cache: VoiceCache, for song: URL, rate: Double = 44_100) -> VoiceTrack? {
        let w = try! cache.writer(path: song.path, rate: rate)!
        try! w.append(voice)
        try! w.commit(columns: (0..<VoiceRemoval.columnCount).map { VoiceRemoval.Column(voice: Float($0) / 100, music: 0.5) })
        return cache.track(path: song.path)
    }

    private func song(_ dir: URL, _ name: String) -> URL {
        let u = dir.appendingPathComponent(name)
        try! Data(name.utf8).write(to: u)
        return u
    }

    func cacheKeepsLimitsAndChecks() {
        let dir = emptyDir("voice-cache")
        var version: String? = "1"
        let cache = VoiceCache(directory: dir.appendingPathComponent("kept"), version: { version })
        let voice = noise(2000)
        let a = song(dir, "a"), b = song(dir, "b"), c = song(dir, "c")
        let t = keep(voice, in: cache, for: a)!
        expect(t.frames == 1000 && t.rate == 44_100 && t.columns.count == VoiceRemoval.columnCount && t.columns[51].voice == 0.51)
        var out = [Int32](repeating: 0, count: 2000)
        expect(out.withUnsafeMutableBufferPointer { t.read(at: 990, into: $0.baseAddress!, frames: 1000) } == 10)
        expect(abs(Double(out[0]) / 2_147_483_648 - Double(voice[1980])) < 1.0 / 32_000)
        version = "2"
        expect(cache.track(path: a.path) == nil, "another model, another voice")
        version = nil
        expect(cache.track(path: a.path) == nil && (try! cache.writer(path: a.path, rate: 44_100)) == nil)
        version = "1"

        _ = keep(voice, in: cache, for: b)
        cache.limit = cache.totalBytes + 100                        // room for two
        // the dates decide; set apart so the clock's steps do not matter
        for name in try! FileManager.default.contentsOfDirectory(atPath: cache.directory.path) {
            try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: cache.directory.appendingPathComponent(name).path)
        }
        _ = cache.track(path: a.path)                               // a is used, so b is the oldest
        _ = keep(voice, in: cache, for: c)
        expect(cache.track(path: a.path) != nil && cache.track(path: b.path) == nil && cache.track(path: c.path) != nil, "least recently used goes first")

        cache.removeAll()
        expect(cache.totalBytes == 0)
        _ = keep(voice, in: cache, for: a)
        let file = cache.directory.appendingPathComponent(try! FileManager.default.contentsOfDirectory(atPath: cache.directory.path)[0])
        try! Data(contentsOf: file).dropLast(3).write(to: file)
        expect(cache.track(path: a.path) == nil && !FileManager.default.fileExists(atPath: file.path), "a damaged file is removed")
    }

    private func finish(_ store: VoiceModelStore) {
        let done = DispatchSemaphore(value: 0)
        Task.detached { await store.wait(); done.signal() }
        expect(done.wait(timeout: .now() + 10) == .success)
    }

    func storeStates() {
        let info = VoiceModelInfo(url: "https://example.invalid/model.zip", bytes: 10, sha256: "AB", version: "t")
        let empty = VoiceModelStore(info: VoiceModelInfo(url: "", bytes: 0, sha256: "", version: "1"), directory: emptyDir("voice-none"))
        expect(empty.state == .unavailable && !empty.available && empty.version == nil)
        expect(VoiceModelStore(info: info, directory: emptyDir("voice-intel"), supported: false).state == .unavailable)

        final class Seen: @unchecked Sendable { var starts: [Int] = []; var digest = "ab"; var free: Int64 = 1000 }
        let seen = Seen()
        var system = VoiceModelStore.System()
        system.fetch = { _, partial, progress in
            let have = (try? Data(contentsOf: partial)) ?? Data()
            seen.starts.append(have.count)
            // the line drops after six bytes the first time
            let end = have.isEmpty ? 6 : 10
            try (have + Data(repeating: 7, count: end - have.count)).write(to: partial)
            progress(Int64(end))
            if end < 10 { throw URLError(.networkConnectionLost) }
        }
        system.digest = { _ in seen.digest }
        system.unpack = { _, folder in try FileManager.default.createDirectory(at: folder.appendingPathComponent("x/m.mlpackage"), withIntermediateDirectories: true) }
        system.freeBytes = { _ in seen.free }
        let store = VoiceModelStore(info: info, directory: emptyDir("voice-store"), system: system)
        expect(store.state == .missing)
        store.download(); finish(store)
        expect(store.state == .failed(.offline), "\(store.state)")
        store.download(); finish(store)
        expect(store.state == .ready && seen.starts == [0, 6], "\(store.state) \(seen.starts)")
        expect(FileManager.default.fileExists(atPath: store.package.path))
        store.delete()
        expect(store.state == .missing)

        seen.free = 5
        store.download(); finish(store)
        expect(store.state == .failed(.noSpace(needed: 30)), "\(store.state)")
        seen.free = 1000; seen.digest = "cd"; seen.starts = []
        store.download(); finish(store)
        store.download(); finish(store)
        expect(store.state == .failed(.damaged) && seen.starts == [0, 6], "\(store.state) \(seen.starts)")
        store.download(); finish(store)
        expect(seen.starts.last == 0, "a damaged download is not continued")
    }

    static let music: [Int32] = (0..<20_000).map { Int32(($0 * 7919) % 8_000_000 - 4_000_000) << 8 }

    func preparedVoiceMixesAndSeeks() {
        let dir = emptyDir("voice-mix")
        let cache = VoiceCache(directory: dir.appendingPathComponent("kept"), version: { "1" })
        let track = keep(noise(Self.music.count, seed: 5).map { $0 / 4 }, in: cache, for: song(dir, "a"))!
        func played(_ level: Float, from: Int = 0) -> [Int32] {
            let control = VocalControl(); control.level = level
            let s = PreparedVoiceSource(VoiceTestSong(Self.music), voice: track, control: control)!
            if from > 0 { _ = readAll(s); s.seek(to: Int64(from)) }
            return readAll(s)
        }
        var voice = [Int32](repeating: 0, count: Self.music.count)
        _ = voice.withUnsafeMutableBufferPointer { track.read(at: 0, into: $0.baseAddress!, frames: track.frames) }
        let without = played(0), alone = played(2)
        expect(alone == voice)
        expect(without.count == Self.music.count && without.indices.allSatisfy { without[$0] &+ alone[$0] == Self.music[$0] }, "music and voice add up to the song")
        expect(played(1) == Self.music)
        expect(played(0, from: 1234) == Array(without[2468...]), "a seek lands on the same frame of both")
        expect(PreparedVoiceSource(VoiceTestSong(Self.music, rate: 48_000), voice: track, control: VocalControl()) == nil)
    }

    private func prepared(_ samples: [Int32], rate: Double, resample: @escaping VoicePreparer.Resample) -> VoiceTrack? {
        let dir = emptyDir("voice-prepare")
        let cache = VoiceCache(directory: dir.appendingPathComponent("kept"), version: { "1" })
        let file = song(dir, "a")
        let p = VoicePreparer(cache: cache, shape: small, load: { HalfModel() }, open: { _ in VoiceTestSong(samples, rate: rate) }, resample: resample)
        let done = DispatchSemaphore(value: 0)
        var steps: [Double] = []
        p.prepare(path: file.path, job: VoiceJob(), progress: { at, _ in steps.append(at) }, done: { r in
            if case .failure(let e) = r { expect(false, "\(e)") }
            done.signal()
        })
        expect(done.wait(timeout: .now() + 30) == .success)
        expect(steps == steps.sorted() && steps.allSatisfy { $0 >= 0 && $0 <= 1 })
        return cache.track(path: file.path)
    }

    private func samples(_ t: VoiceTrack) -> [Int32] { readAll(VoiceTrackSource(t)) }

    func preparingKeepsLengthAndPlace() {
        for frames in [0, 500, 1600, Self.music.count / 2] {
            let song = Array(Self.music[0..<(frames * 2)])
            guard let t = prepared(song, rate: 44_100, resample: { _, _ in nil }) else { expect(false, "nothing kept for \(frames)"); continue }
            let out = samples(t)
            expect(t.frames == frames && out.indices.allSatisfy { abs(Int64(out[$0]) - Int64(song[$0]) / 2) <= 1 << 16 }, "\(frames) frames")
        }
#if canImport(Accelerate)
        for rate in [48_000.0, 96_000.0] {
            let tone = (0..<30_001).flatMap { f -> [Int32] in let v = Int32(0.5 * sin(2 * Double.pi * 440 * Double(f) / rate) * 2_147_483_647); return [v, v] }
            guard let t = prepared(tone, rate: rate, resample: { ResamplingSource($0, outRate: $1, config: .standard) }) else { expect(false, "nothing kept at \(rate)"); continue }
            let out = samples(t)
            expect(t.frames == 30_001 && t.rate == rate, "\(t.frames) frames at \(t.rate)")
            expect((2000..<56_000).allSatisfy { abs(Double(out[$0]) - Double(tone[$0]) / 2) < 2_147_483_648 * 0.001 }, "lined up after two conversions at \(rate)")
        }
#endif
    }

    func stoppedPreparationKeepsNothing() {
        let dir = emptyDir("voice-stop")
        let cache = VoiceCache(directory: dir.appendingPathComponent("kept"), version: { "1" })
        let file = song(dir, "a")
        let p = VoicePreparer(cache: cache, shape: small, load: { HalfModel() }, open: { _ in VoiceTestSong(Self.music) }, resample: { _, _ in nil })
        let job = VoiceJob(), done = DispatchSemaphore(value: 0)
        p.prepare(path: file.path, job: job, progress: { _, _ in job.cancel() }, done: { _ in expect(false, "a stopped job reports nothing") })
        p.prepare(path: dir.appendingPathComponent("gone").path, job: VoiceJob(), progress: { _, _ in }, done: { _ in done.signal() })
        expect(done.wait(timeout: .now() + 30) == .success)
        expect(cache.track(path: file.path) == nil && cache.totalBytes == 0)
        expect(VoicePreparer.unsupported("https://example.invalid/a") != nil && VoicePreparer.unsupported(dir.appendingPathComponent("gone").path) != nil)
    }

#if canImport(Combine)
    func keptVoiceIsNotPreparedAgain() {
        let dir = emptyDir("voice-screen")
        let a = writeWAV(dir.appendingPathComponent("a.wav"), rate: 44_100, bits: 16, frames: 1000) { f, _ in f }
        let b = writeWAV(dir.appendingPathComponent("b.wav"), rate: 44_100, bits: 16, frames: 1000) { f, _ in -f }
        let cache = VoiceCache(directory: dir.appendingPathComponent("kept"), version: { "1" })
        let columns = keep(noise(2000), in: cache, for: a)!.columns
        let store = VoiceModelStore(info: VoiceModelInfo(url: "", bytes: 0, sha256: "", version: "1"), directory: dir, override: dir.path)
        let preparer = VoicePreparer(cache: cache, shape: small, load: { expect(false, "the model must not start"); return HalfModel() },
                                     open: { _ in VoiceTestSong([]) }, resample: { _, _ in nil })
        MainActor.assumeIsolated {
            let screen = VoiceRemoval(store: store, cache: cache, preparer: preparer)
            screen.follow(a.path)
            screen.prepare()                        // before the lookup of the change of song has answered
            expect(screen.song == .ready && screen.columns == columns, "\(screen.song)")
            screen.follow(b.path)
            screen.found(a.path, nil, columns)      // that lookup, ending late
            expect(screen.song == .notPrepared && screen.columns.isEmpty, "the new song is left alone: \(screen.song)")
        }
    }
#endif

#if canImport(AudioToolbox)
    func playerUsesTheKeptVoice() {
        let dir = emptyDir("voice-player")
        let url = writeWAV(dir.appendingPathComponent("v.wav"), rate: 96_000, bits: 24, frames: 20_000) { f, c in (f * 997 + c * 31) % 4_000_000 - 2_000_000 }
        let cache = VoiceCache(directory: dir.appendingPathComponent("kept"), version: { "1" })
        _ = keep(noise(40_000).map { $0 / 4 }, in: cache, for: url, rate: 96_000)
        let sink = RecordingSink(rates: [], speed: 0)
        var o = PlayerOptions(); o.sinkFactory = { _ in sink }
        let p = Player()
        p.preparedVoice = { cache.track(path: $0) }
        p.vocals.level = 0
        p.setQueue([url.path]); p.start(options: o)
        expect(p.waitUntilFinished(timeout: 15))
        let expected = readAll(PreparedVoiceSource(try! LosslessFile(path: url.path), voice: cache.track(path: url.path)!, control: p.vocals)!)
        expect(sink.samples == expected, "the player mixes with the kept voice, without delay")
    }
#endif

#if canImport(CoreML) && canImport(AudioToolbox)
    /// Only with AUREON_VOICE_MODEL: the real model, how long a segment takes and how much memory it needs.
    func realModel() {
        let store = VoiceModelStore(info: .published, directory: tempDir("voice-real"), override: ProcessInfo.processInfo.environment["AUREON_VOICE_MODEL"])
        do {
            let model = try CoreMLVoiceModel(url: try store.compiled())
            let shape = VoiceShape()
            let left = noise(shape.segment), right = noise(shape.segment, seed: 2)
            for i in 0..<3 {
                let started = Date()
                let y = try model.voice(left: left, right: right)
                print(String(format: "      segment %d: %.2f s for %.1f s of sound", i, Date().timeIntervalSince(started), Double(shape.segment) / 44_100))
                expect(y.left.count == shape.segment && y.right.allSatisfy { $0.isFinite })
            }
            var use = rusage()
            getrusage(RUSAGE_SELF, &use)
            print("      peak memory: \(use.ru_maxrss >> 20) MB")
        } catch { expect(false, "\(error)") }
    }
#endif
}

func voiceTests() -> [(String, TestFn)] {
    let v = VoiceTests()
    var t: [(String, TestFn)] = [("voice.transform", v.transformRoundTrip), ("voice.overlap", v.overlapMatchesTheReference), ("voice.cache", v.cacheKeepsLimitsAndChecks),
                                 ("voice.store", v.storeStates), ("voice.mix", v.preparedVoiceMixesAndSeeks), ("voice.prepare", v.preparingKeepsLengthAndPlace),
                                 ("voice.stop", v.stoppedPreparationKeepsNothing)]
#if canImport(Combine)
    t += [("voice.kept", v.keptVoiceIsNotPreparedAgain)]
#endif
#if canImport(AudioToolbox)
    t += [("voice.player", v.playerUsesTheKeptVoice)]
#endif
#if canImport(CoreML) && canImport(AudioToolbox)
    if ProcessInfo.processInfo.environment["AUREON_VOICE_MODEL"] != nil { t += [("voice.model", v.realModel)] }
#endif
    return t
}
