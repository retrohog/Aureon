import Foundation
import CoreAudio
import AudioToolbox

/// Listens to a microphone for the singer. The sound is measured as it arrives and dropped: nothing is kept or written anywhere.
final class KaraokeMic: @unchecked Sendable {
    struct Reading { var level: Float = 0; var singing = false; var lost = false }

    let device: InputDeviceInfo
    private var proc: AudioDeviceIOProcID?
    private var timer: DispatchSourceTimer?
    private var scratch: UnsafeMutablePointer<Float>?
    private let queue = DispatchQueue(label: "aureon.karaoke.mic", qos: .userInteractive)
    private let lock = NSLock()
    private var current = Reading()
    private var detector = SingDetector(rate: 48_000)
    private var stereo = [Float](repeating: 0, count: 4096 * 2), mono = [Float](repeating: 0, count: 4096)
    private var ticks = 0, lost = false

    var reading: Reading { lock.lock(); defer { lock.unlock() }; return current }

    init(device: InputDeviceInfo) { self.device = device }
    deinit { stop() }

    /// The Mac's own microphone when there is one: opening a Bluetooth headset's microphone would drop its sound to call quality.
    static func preferred(_ inputs: [InputDeviceInfo]) -> InputDeviceInfo? {
        inputs.first { getValue($0.id, addr(kAudioDevicePropertyTransportType), default: UInt32(0)) == kAudioDeviceTransportTypeBuiltIn }
            ?? InputDeviceInfo.defaultInput() ?? inputs.first
    }

    func start() throws {
        let maxFrames = 16_384
        let s = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames * 2); s.initialize(repeating: 0, count: maxFrames * 2); scratch = s
        let ring = FloatRing(frames: Int(device.rate))
        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, device.id, nil) { _, inData, _, _, _ in
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            guard let b = abl.first, let data = b.mData else { return }
            let ch = max(Int(b.mNumberChannels), 1)
            let frames = min(Int(b.mDataByteSize) / (ch * 4), maxFrames)
            let p = data.assumingMemoryBound(to: Float.self)
            for i in 0..<frames { s[i * 2] = p[i * ch]; s[i * 2 + 1] = p[i * ch] }
            ring.write(s, frames: frames)
        }, "AudioDeviceCreateIOProcID")
        guard let procID else { throw AureonError.message("could not create the input callback") }
        proc = procID
        do { try check(AudioDeviceStart(device.id, procID), "AudioDeviceStart") }
        catch { stop(); throw error }

        detector = SingDetector(rate: device.rate)
        ticks = 0
        let id = device.id
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.015, repeating: 0.015, leeway: .milliseconds(3))
        t.setEventHandler { [weak self] in self?.drain(ring, id) }
        timer = t
        t.resume()
    }

    /// Runs on the reader's queue only.
    private func drain(_ ring: FloatRing, _ id: AudioDeviceID) {
        while true {
            let n = stereo.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, frames: $0.count / 2) }
            if n == 0 { break }
            for i in 0..<n { mono[i] = stereo[i * 2] }
            mono.withUnsafeBufferPointer { detector.feed(UnsafeBufferPointer(rebasing: $0[0..<n])) }
        }
        ticks += 1
        if ticks % 32 == 0, getValue(id, addr(kAudioDevicePropertyDeviceIsAlive), default: UInt32(0)) != 1 { lost = true }
        lock.lock(); current = Reading(level: detector.level, singing: detector.singing, lost: lost); lock.unlock()
    }

    /// The callback stops first, then the reader, then the memory goes. Safe to call twice.
    func stop() {
        if let p = proc { AudioDeviceStop(device.id, p); AudioDeviceDestroyIOProcID(device.id, p); proc = nil }
        if let t = timer { t.cancel(); timer = nil; queue.sync {} }
        scratch?.deallocate(); scratch = nil
    }
}
