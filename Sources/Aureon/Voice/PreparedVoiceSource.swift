import Foundation

/// The vocals control for a song whose voice is already kept: music is the song less the voice, sample for sample, with no delay.
final class PreparedVoiceSource: FrameSource {
    let info: StreamInfo
    private let upstream: FrameSource
    private let track: VoiceTrack
    private let control: VocalControl
    private let rampFrames: Int
    private var voice: [Int32] = []
    private var at = 0, left = 0
    private var now: (music: Float, voice: Float), goal: (music: Float, voice: Float), step: (music: Float, voice: Float) = (0, 0)

    /// nil when the kept voice does not fit this stream.
    init?(_ upstream: FrameSource, voice track: VoiceTrack, control: VocalControl) {
        let u = upstream.info
        guard u.channels == 2, !u.isDoP, !u.isLive, u.sampleRate == track.rate else { return nil }
        self.upstream = upstream; self.track = track; self.control = control
        rampFrames = max(1, Int(u.sampleRate * 0.03))
        now = VocalMix.gains(control.level); goal = now
        var i = u
        i.transparent = false
        info = i
    }

    func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
        let n = upstream.read(into: buf, frames: frames)
        guard n > 0 else { return n }
        if voice.count < n * 2 { voice = [Int32](repeating: 0, count: n * 2) }
        let have = voice.withUnsafeMutableBufferPointer { track.read(at: at, into: $0.baseAddress!, frames: n) }
        at += n
        let target = VocalMix.gains(control.level)
        if target != goal {
            goal = target; left = rampFrames
            step = ((target.music - now.music) / Float(rampFrames), (target.voice - now.voice) / Float(rampFrames))
        }
        for f in 0..<n {
            if left > 0 {
                left -= 1
                now = left == 0 ? goal : (now.music + step.music, now.voice + step.voice)
            }
            for c in 0..<2 {
                let k = f * 2 + c
                let v = f < have ? Double(voice[k]) : 0
                let out = (Double(now.music) * (Double(buf[k]) - v) + Double(now.voice) * v).rounded()
                buf[k] = out >= 2_147_483_647 ? .max : (out <= -2_147_483_648 ? .min : Int32(out))
            }
        }
        return n
    }

    func seek(to frame: Int64) {
        upstream.seek(to: frame)
        at = max(0, Int(frame))
    }
}
