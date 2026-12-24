import Foundation
import CoreAudio
import AudioToolbox

// DAC against DAC: one song on two outputs at once, one of them silent, switched instantly.
//
// Both outputs read the same decoded frames from one buffer. The one that is heard reads them in order, untouched by any timing
// correction. The silent one is moved, every buffer, to wherever the heard one is at that moment (using the latency each device
// reports). Two devices have two clocks that never agree exactly, so the difference is taken up only on the side nobody hears.

/// What both outputs share. The render side allocates nothing and takes no locks.
final class DACCompareCore: @unchecked Sendable {
    static let rampSeconds = 0.005
    private static let none = Int.min

    let rate: Double
    let capacity: Int
    private let data: UnsafeMutablePointer<Int32>
    private let written = Atomic<Int>(0)
    /// The source frame that would be heard at host time zero, as told by the heard side.
    private let anchor = Atomic<Int>(Int.min)
    private let head = Atomic<Int>(0)
    private let sideGains = [Atomic<UInt32>(0), Atomic<UInt32>(0)]
    let selected = Atomic<Int>(0)
    let playing = Atomic<Bool>(false)

    init(rate: Double, seconds: Double = 4) {
        self.rate = rate
        var c = 1
        while c < Int(rate * seconds) { c <<= 1 }
        capacity = c
        data = .allocate(capacity: c * 2)
        data.initialize(repeating: 0, count: c * 2)
    }
    deinit { data.deallocate() }

    /// Audio-thread state of one output.
    final class Side: @unchecked Sendable {
        let index: Int
        /// Seconds the device adds after the time of its buffer.
        let latency: Double
        fileprivate(set) var position = 0
        private(set) var level: Float = 0
        init(index: Int, latency: Double) { self.index = index; self.latency = latency }
        fileprivate func set(level v: Float) { level = v }
    }

    /// The linear gain of each side; never above 1.
    func setGain(_ g: Float, side: Int) {
        guard side == 0 || side == 1 else { return }
        sideGains[side].store((g.isFinite ? min(max(g, 0), 1) : 0).bitPattern, ordering: .relaxed)
    }

    /// Stereo level for each side from a common level and the user's offset: a positive offset turns A down, a negative one turns B down.
    static func gains(levelDB: Double, offsetDB: Double) -> (a: Float, b: Float) {
        let level = min(levelDB, 0)
        let a = level - max(0, offsetDB), b = level - max(0, -offsetDB)
        return (Float(pow(10, a / 20)), Float(pow(10, b / 20)))
    }

    var headFrame: Int { head.load(ordering: .relaxed) }
    var writtenFrames: Int { written.load(ordering: .acquiring) }

    /// Producer only. The caller keeps within `capacity` of the heard position.
    func append(_ src: UnsafePointer<Int32>, frames: Int) {
        let w = written.load(ordering: .relaxed)
        for i in 0..<frames {
            let j = ((w + i) % capacity) * 2
            data[j] = src[i * 2]; data[j + 1] = src[i * 2 + 1]
        }
        written.store(w + frames, ordering: .releasing)
    }

    /// Renders one buffer of one output. `time` is the host time of the buffer, in seconds.
    func render(_ side: Side, into out: UnsafeMutablePointer<Int32>, frames: Int, time: Double) {
        let heard = selected.load(ordering: .relaxed) == side.index
        let on = playing.load(ordering: .relaxed)
        let want: Float = on && heard ? Float(bitPattern: sideGains[side.index].load(ordering: .relaxed)) : 0
        var level = side.level
        let now = Int(((time + side.latency) * rate).rounded())
        let end = written.load(ordering: .acquiring)

        if !on && level <= 0 {
            if heard { anchor.store(Self.none, ordering: .relaxed) }
            for i in 0..<(frames * 2) { out[i] = 0 }
            return
        }
        if level <= 0 {                      // silent until now: go to where the heard side is before making any sound
            let a = anchor.load(ordering: .relaxed)
            if a != Self.none { side.position = a + now }
        }
        if !heard && level <= 0 {
            for i in 0..<(frames * 2) { out[i] = 0 }
            return
        }
        if heard && on {
            anchor.store(side.position - now, ordering: .relaxed)
            head.store(side.position, ordering: .relaxed)
        }
        let step = Float(1 / max(1, rate * Self.rampSeconds))
        var p = side.position
        for f in 0..<frames {
            if level < want { level = min(want, level + step) } else if level > want { level = max(want, level - step) }
            var l: Int32 = 0, r: Int32 = 0
            if p >= 0 && p < end && p >= end - capacity {
                let j = (p % capacity) * 2
                l = data[j]; r = data[j + 1]
            }
            if level != 1 {
                l = Int32(clamping: Int64((Double(l) * Double(level)).rounded()))
                r = Int32(clamping: Int64((Double(r) * Double(level)).rounded()))
            }
            out[f * 2] = l; out[f * 2 + 1] = r
            if p < end { p += 1 }
        }
        side.position = p
        side.set(level: level)
    }
}

/// Owns the two devices, their callbacks and the decoding thread of one comparison. Start and stop from one thread.
final class DACCompareEngine: @unchecked Sendable {
    let core: DACCompareCore
    let rate: Double
    let names: [String]
    let latencies: [Double]
    private let stream: ABXStream
    private var devices: [OutputDevice] = []
    private var procs: [(AudioDeviceID, AudioDeviceIOProcID)] = []
    private var scratch: [UnsafeMutablePointer<Int32>] = []
    private let stopFlag = Atomic<Bool>(false)
    private let exited = DispatchSemaphore(value: 0)
    private var running = false

    /// The rate both outputs can run: the file's own if possible.
    static func commonRate(file: Double, a: OutputDevice, b: OutputDevice) -> Double? {
        [file, 48_000, 44_100, 96_000].first { a.canRun(at: $0) && b.canRun(at: $0) }
    }

    init(path: String, a: AudioDeviceID, b: AudioDeviceID) throws {
        guard a != b else { throw AureonError.message("Choose two different outputs.") }
        guard let da = OutputDevice(id: a), let db = OutputDevice(id: b) else { throw AureonError.message("A chosen output is gone.") }
        let file = try openLossless(path: path).info
        guard let r = Self.commonRate(file: file.sampleRate, a: da, b: db) else { throw AureonError.message("The two outputs share no sample rate.") }
        rate = r
        stream = try ABXStream(path: path, rate: r)
        core = DACCompareCore(rate: r)
        devices = [da, db]
        names = [da.name, db.name]
        latencies = [da, db].map { d in
            let frames = getValue(d.id, addr(kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput), default: UInt32(0)) ?? 0
            var extra: UInt32 = 0
            if let s = d.outputStreams.first { extra = getValue(s, addr(kAudioStreamPropertyLatency), default: UInt32(0)) ?? 0 }
            return (Double(frames) + Double(extra)) / r
        }
    }

    deinit { stop() }

    var conversion: String? { stream.conversion }

    /// Device volumes are never touched: what you set on each device is what it plays at.
    func start() throws {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let tick = Double(tb.numer) / Double(tb.denom) / 1e9
        for d in devices {
            guard d.setRate(rate) else { devices.forEach { $0.restore() }; throw AureonError.message("\(d.name) does not run at \(formatRate(rate)).") }
            LabIO.requestInt32(d.id, kAudioObjectPropertyScopeOutput, rate: rate)
        }
        running = true
        let t = Thread { [self] in produce(); exited.signal() }
        t.name = "aureon.daccompare"
        t.qualityOfService = .userInteractive
        t.start()
        let core = self.core
        for (i, d) in devices.enumerated() {
            let side = DACCompareCore.Side(index: i, latency: latencies[i])
            let flags = LabIO.flags(d.id, kAudioObjectPropertyScopeOutput)
            let buf = UnsafeMutablePointer<Int32>.allocate(capacity: LabIO.maxFrames * 2)
            buf.initialize(repeating: 0, count: LabIO.maxFrames * 2)
            scratch.append(buf)
            var proc: AudioDeviceIOProcID?
            let status = AudioDeviceCreateIOProcIDWithBlock(&proc, d.id, nil) { _, _, _, outData, outTime in
                let list = UnsafeMutableAudioBufferListPointer(outData)
                let frames = LabIO.frames(of: list)
                core.render(side, into: buf, frames: frames, time: Double(outTime.pointee.mHostTime) * tick)
                LabIO.write(buf, frames: frames, to: list, flags: flags, first: 0)
            }
            guard status == noErr, let proc else { stop(); throw AureonError.message("Could not open \(d.name).") }
            procs.append((d.id, proc))
            guard AudioDeviceStart(d.id, proc) == noErr else { stop(); throw AureonError.message("Could not start \(d.name).") }
        }
    }

    private func produce() {
        let chunk = 2048
        let buf = UnsafeMutablePointer<Int32>.allocate(capacity: chunk * 2)
        defer { buf.deallocate() }
        let ahead = Int(rate * 1.5)
        stream.seek(to: 0)
        while !stopFlag.load(ordering: .acquiring) {
            if core.writtenFrames - core.headFrame > ahead { usleep(5_000); continue }
            let n = stream.read(into: buf, frames: chunk)
            if n == 0 { stream.seek(to: 0); usleep(1_000); continue }      // the song repeats
            core.append(buf, frames: n)
        }
    }

    func stop() {
        guard running else { return }
        running = false
        core.playing.store(false, ordering: .relaxed)
        usleep(40_000)                                                     // the ramp reaches silence before the devices stop
        for (id, p) in procs { AudioDeviceStop(id, p); AudioDeviceDestroyIOProcID(id, p) }
        procs = []
        stopFlag.store(true, ordering: .releasing)
        exited.wait()
        scratch.forEach { $0.deallocate() }
        scratch = []
        devices.forEach { $0.restore() }
    }
}

// MARK: - Level matching by microphone

enum DACLevelMatch {
    /// The offset to set (positive turns A down) from the two levels a microphone measured, in dB.
    static func offset(levelA: Double, levelB: Double) -> Double { min(max(levelA - levelB, -12), 12) }

    /// RMS level in dBFS of the left channel of an interleaved stereo recording over a frame range.
    static func level(_ samples: [Int32], from: Int, to: Int) -> Double {
        let end = min(to, samples.count / 2)
        guard end > from, from >= 0 else { return -200 }
        var sum = 0.0
        for f in from..<end { let v = Double(samples[f * 2]) / 2_147_483_648; sum += v * v }
        return 10 * log10(max(sum / Double(end - from), 1e-20))
    }

    /// Plays the same burst of noise on one output and returns what the microphone heard. Blocking.
    static func measure(output: AudioDeviceID, mic: AudioDeviceID, gain: Float, abort: Atomic<Bool>) throws -> Double {
        guard let out = OutputDevice(id: output), let inp = OutputDevice(id: mic) else { throw AureonError.message("A chosen device is gone.") }
        guard let rate = [48_000.0, 44_100, 96_000].first(where: { out.canRun(at: $0) && inp.canRun(at: $0) }) else { throw AureonError.message("The output and the microphone share no sample rate.") }
        defer { out.restore(); inp.restore() }
        guard out.setRate(rate), inp.setRate(rate) else { throw AureonError.message("Could not set the sample rate.") }
        let lead = Int(rate * 0.5), burst = Int(rate * 2)
        var play = [Int32](repeating: 0, count: lead * 2)
        play += LoopbackSignal.noise(frames: burst, bits: 24).map { Int32(clamping: Int64(Double($0) * Double(min(max(gain, 0), 1)))) }
        let take = try PlayRecorder.run(output: output, input: mic, rate: rate, play: play, recordFrames: lead + burst + Int(rate * 0.5), abort: abort)
        let quiet = level(take.samples, from: Int(rate * 0.1), to: lead - Int(rate * 0.05))
        let loud = level(take.samples, from: lead + Int(rate * 0.5), to: lead + burst - Int(rate * 0.2))
        guard loud > quiet + 10 else { throw AureonError.message("The microphone could barely hear the noise. Raise the comparison level or move the microphone closer.") }
        return loud
    }
}
