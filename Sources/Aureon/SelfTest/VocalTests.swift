import Foundation

/// Interleaved stereo held in memory.
private final class VocalTestSong: FrameSource {
    let samples: [Int32]
    let info: StreamInfo
    private var pos = 0
    init(_ samples: [Int32], rate: Double = 44_100, channels: Int = 2) {
        self.samples = samples
        info = StreamInfo(sampleRate: rate, channels: channels, sourceBits: 24, totalFrames: Int64(samples.count / channels), codec: "PCM")
    }
    func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
        let ch = info.channels, n = max(0, min(min(frames, 1000), samples.count / ch - pos))       // short reads, as a stream gives them
        for k in 0..<(n * ch) { buf[k] = samples[pos * ch + k] }
        pos += n
        return n
    }
    func seek(to frame: Int64) { pos = max(0, min(Int(frame), samples.count / info.channels)) }
}

/// Stands in for the separation: the "voice" is half the input, `latency` frames late.
private final class VocalTestIsolator {
    let latency: Int
    var fails = false
    private var line: [Float]
    init(_ latency: Int) { self.latency = latency; line = [Float](repeating: 0, count: latency * 2) }
    func reset() { line = [Float](repeating: 0, count: latency * 2) }
    func render(_ input: UnsafePointer<Float>, _ output: UnsafeMutablePointer<Float>) -> Bool {
        if fails { return false }
        for k in 0..<(VocalSource.block * 2) { line.append(input[k] / 2); output[k] = line[k] }
        line.removeFirst(VocalSource.block * 2)
        return true
    }
}

#if canImport(AudioToolbox)
/// Takes audio in real time and, like a device, plays silence for whatever is not there (stereo at 44.1 kHz).
private final class DeviceLikeSink: AudioSink, @unchecked Sendable {
    let deviceName = "Device-like sink"
    let supportedRates: [Double] = []
    private let lock = NSLock(), on = Atomic<Bool>(true), exited = DispatchSemaphore(value: 0)
    private var out: [Int32] = [], running = false
    var samples: [Int32] { lock.lock(); defer { lock.unlock() }; return out }
    var frameCount: Int { lock.lock(); defer { lock.unlock() }; return out.count / 2 }
    func configure(for info: StreamInfo, options: PlayerOptions) -> SinkReport { SinkReport(lines: [], bitPerfect: true) }
    func start(renderer: Renderer) throws {
        running = true
        Thread { [self] in
            var buf = [Int32](repeating: 0, count: 2048), began = false
            while on.load(ordering: .relaxed) {
                let n = buf.withUnsafeMutableBufferPointer { renderer.render(into: $0.baseAddress!, frames: 1024) }
                began = began || n > 0
                if began {
                    for i in (n * 2)..<2048 { buf[i] = 0 }
                    lock.lock(); out += buf; lock.unlock()
                    usleep(23_220)
                } else { usleep(300) }
            }
            exited.signal()
        }.start()
    }
    func stop() { if running { running = false; on.store(false, ordering: .relaxed); exited.wait() } }
    func shutdown() {}
}
#endif

struct VocalTests {
    static let song: [Int32] = (0..<20_000).map { Int32(($0 * 7919) % 8_000_000 - 4_000_000) << 8 }

    private func source(_ level: Float, latency: Int, fails: Bool = false) -> (VocalSource, VocalControl) {
        let control = VocalControl(); control.level = level
        let fake = VocalTestIsolator(latency); fake.fails = fails
        return (VocalSource(VocalTestSong(Self.song), control: control, latency: latency, reset: { fake.reset() }, isolate: { fake.render($0, $1) }), control)
    }

    /// Every sample is `gain` times the song's, to within rounding in Float.
    private func scaled(_ out: [Int32], _ gain: Double, from: Int = 0) -> Bool {
        out.count == Self.song.count - from && out.indices.allSatisfy { abs(Double(out[$0]) - gain * Double(Self.song[from + $0])) <= 512 }
    }

    func gainsFollowTheLevel() {
        expect(VocalMix.gains(0) == (1, 0) && VocalMix.gains(1) == (1, 1) && VocalMix.gains(2) == (0, 1))
        expect(VocalMix.gains(0.25) == (1, 0.25) && VocalMix.gains(1.5) == (0.5, 1))
        let c = VocalControl()
        expect(c.level == 1 && c.generation == 0, "always starts untouched")
        c.level = 1.005
        expect(c.level == 1 && c.generation == 0, "near 1 is 1")
        c.level = 7
        expect(c.level == 2 && c.generation == 1)
    }

    func changesAreRamped() {
        let mix = VocalMix(channels: 1, rate: 1000, latency: 0, level: 1)          // 30 ms is 30 frames here
        let original = [Float](repeating: 1, count: 100), voice = [Float](repeating: 0.25, count: 100)
        var out = [Float](repeating: 0, count: 100)
        let n = mix.process(original: original, voice: voice, frames: 100, level: 0, into: &out)
        expect(n == 100 && abs(out[99] - 0.75) < 1e-6 && abs(out[29] - 0.75) < 1e-6, "\(out[29]) \(out[99])")
        expect(out[0] > 0.98 && (1..<100).allSatisfy { abs(out[$0] - out[$0 - 1]) < 0.01 }, "no step")
    }

    func sourceStaysInStep() {
        for latency in [0, 700, 9000] {
            expect(scaled(readAll(source(0, latency: latency).0), 0.5), "voice out, latency \(latency)")
            expect(scaled(readAll(source(2, latency: latency).0), 0.5), "voice only, latency \(latency)")
            expect(scaled(readAll(source(1.5, latency: latency).0), 0.75), "music half down, latency \(latency)")
        }
        let (s, _) = source(0.5, latency: 700)
        expect(!s.info.transparent)
        _ = readAll(s)
        s.seek(to: 1234)
        expect(scaled(readAll(s), 0.75, from: 1234 * 2), "after a seek the output is still lined up")
    }

    func failedSeparationLeavesTheSong() {
        expect(scaled(readAll(source(0, latency: 700, fails: true).0), 1))
    }

    func unsuitableStreamsAreDeclined() {
        expect(VocalSource.blocker(VocalTestSong([]).info) == nil && VocalSource.blocker(VocalTestSong([], rate: 48_000).info) == nil)
        expect(VocalSource.blocker(VocalTestSong([], rate: 96_000).info) != nil && VocalSource.blocker(VocalTestSong([], channels: 1).info) != nil)
        var dop = VocalTestSong([]).info; dop.isDoP = true
        expect(VocalSource.blocker(dop) != nil)
    }

#if canImport(AudioToolbox)
    func offIsBitExact() {
        let url = writeWAV(tempDir("vocals").appendingPathComponent("v.wav"), rate: 44_100, bits: 24, frames: 20_000) { f, c in (f * 997 + c * 31) % 4_000_000 - 2_000_000 }
        let sink = RecordingSink(rates: [], speed: 0)
        var o = PlayerOptions(); o.sinkFactory = { _ in sink }
        let p = Player()
        p.vocals.level = 0; p.vocals.level = 1
        p.setQueue([url.path]); p.start(options: o)
        expect(p.waitUntilFinished(timeout: 15))
        expect(sink.samples == readAll(try! LosslessFile(path: url.path)), "at level 1 the song is untouched")
        expect(!p.status.vocalsActive && p.status.transparentStream)
    }

    /// The voice switched in and out while playing: the output is the file, with no silence and nothing missing or twice.
    func switchingIsGapless() {
        let dir = tempDir("vocals-switch")
        let url = writeWAV(dir.appendingPathComponent("v.wav"), rate: 44_100, bits: 24, frames: 53_000) { f, c in (f * 997 + c * 31) % 4_000_000 - 2_000_000 }
        let cache = VoiceCache(directory: dir.appendingPathComponent("kept"), version: { "1" })
        let w = try! cache.writer(path: url.path, rate: 44_100)!
        try! w.append((0..<106_000).map { Float($0 % 200) / 1000 - 0.1 })
        try! w.commit(columns: (0..<VoiceRemoval.columnCount).map { _ in VoiceRemoval.Column(voice: 0.5, music: 0.5) })
        let sink = DeviceLikeSink()
        var o = PlayerOptions(); o.sinkFactory = { _ in sink }
        let p = Player()
        p.preparedVoice = { cache.track(path: $0) }
        p.vocals.stays = true
        expect(p.vocals.asked && p.vocals.level == 1)
        p.setQueue([url.path]); p.start(options: o)
        for (k, at) in [6_000, 14_000, 22_000, 30_000, 38_000].enumerated() {
            let end = Date().addingTimeInterval(5)
            while sink.frameCount < at && Date() < end { usleep(2_000) }
            if k < 4 { p.vocals.stays = k % 2 == 1 } else { p.vocals.reopen() }      // the last one keeps the stage and only moves it
        }
        expect(p.waitUntilFinished(timeout: 15))
        let file = readAll(try! LosslessFile(path: url.path)), out = sink.samples
        expect(Array(out.prefix(file.count)) == file && out.dropFirst(file.count).allSatisfy { $0 == 0 },
               "differs at sample \(zip(out, file).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? -1)")
    }

    func systemSeparationKeepsSilence() {
        let control = VocalControl(); control.level = 0
        guard let s = VocalSource.make(VocalTestSong([Int32](repeating: 0, count: 88_200)), control: control) else {
            print("      (this Mac has no voice separation: not checked)"); return
        }
        let out = readAll(s)
        expect(out.count == 88_200 && out.allSatisfy { abs(Int64($0)) < 1 << 16 }, "silence in, silence out: \(out.count)")
    }
#endif
}

func vocalTests() -> [(String, TestFn)] {
    let v = VocalTests()
    var t: [(String, TestFn)] = [("vocals.gains", v.gainsFollowTheLevel), ("vocals.ramp", v.changesAreRamped), ("vocals.aligned", v.sourceStaysInStep),
                                 ("vocals.failure", v.failedSeparationLeavesTheSong), ("vocals.declined", v.unsuitableStreamsAreDeclined)]
#if canImport(AudioToolbox)
    t += [("vocals.offIsExact", v.offIsBitExact), ("vocals.gapless", v.switchingIsGapless), ("vocals.systemUnit", v.systemSeparationKeepsSilence)]
#endif
    return t
}
