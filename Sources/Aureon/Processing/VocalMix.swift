import Foundation

/// The vocals level: 0 takes the voice out, 1 leaves the song alone, 2 leaves only the voice.
/// Written by the interface and read by the decode thread, never by the audio thread.
final class VocalControl: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Float = 1, changes = 0, kept = false
    var level: Float {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set {
            var v = newValue.isFinite ? max(0, min(2, newValue)) : 1
            if abs(v - 1) < 0.02 { v = 1 }          // a slider rarely lands on exactly 1, and only exactly 1 leaves the song untouched
            lock.lock(); if v != value { value = v; changes += 1 }; lock.unlock()
        }
    }
    /// Keeps the vocals stage in the chain even at level 1, so the voice can come and go without rebuilding it.
    var stays: Bool {
        get { lock.lock(); defer { lock.unlock() }; return kept }
        set { lock.lock(); if newValue != kept { kept = newValue; changes += 1 }; lock.unlock() }
    }
    /// Whether the vocals stage is wanted at all.
    var asked: Bool { lock.lock(); defer { lock.unlock() }; return value != 1 || kept }
    /// The player looks again at what it can mix with: a voice has been prepared, or removed.
    func reopen() { lock.lock(); changes += 1; lock.unlock() }
    var generation: Int { lock.lock(); defer { lock.unlock() }; return changes }
}

/// Puts the song back together from the original and the separated voice, which arrives `latency` frames late.
final class VocalMix {
    static func gains(_ level: Float) -> (music: Float, voice: Float) { level <= 1 ? (1, level) : (2 - level, 1) }

    private let ch: Int, latency: Int, rampFrames: Int
    private var delay: [Float]
    private var at = 0, skip = 0, left = 0
    private var now: (music: Float, voice: Float), goal: (music: Float, voice: Float), step: (music: Float, voice: Float) = (0, 0)

    init(channels: Int, rate: Double, latency: Int, level: Float) {
        ch = channels; self.latency = max(0, latency); rampFrames = max(1, Int(rate * 0.03))
        delay = [Float](repeating: 0, count: self.latency * channels)
        now = VocalMix.gains(level); goal = now
        skip = self.latency
    }

    /// After a jump in the song. The gains are kept, so a level changed just before is still ramped to.
    func reset() {
        for i in delay.indices { delay[i] = 0 }
        at = 0; skip = latency
    }

    /// `original` and `voice` are interleaved blocks from the same call. Returns the frames written to `out`: the first `latency`
    /// frames after a reset are dropped, so the output lines up with the song.
    func process(original: UnsafePointer<Float>, voice: UnsafePointer<Float>, frames: Int, level: Float, into out: UnsafeMutablePointer<Float>) -> Int {
        let t = VocalMix.gains(level)
        if t != goal {
            goal = t; left = rampFrames
            step = ((t.music - now.music) / Float(rampFrames), (t.voice - now.voice) / Float(rampFrames))
        }
        var n = 0
        for f in 0..<frames {
            if skip == 0 && left > 0 {
                left -= 1
                now = left == 0 ? goal : (now.music + step.music, now.voice + step.voice)
            }
            for c in 0..<ch {
                var o = original[f * ch + c]
                if latency > 0 { let i = at * ch + c; let old = delay[i]; delay[i] = o; o = old }
                let v = voice[f * ch + c]
                out[n * ch + c] = now.music * (o - v) + now.voice * v
            }
            if latency > 0 { at = (at + 1) % latency }
            if skip > 0 { skip -= 1 } else { n += 1 }
        }
        return n
    }
}
