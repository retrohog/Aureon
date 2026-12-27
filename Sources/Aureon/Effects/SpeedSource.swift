import Foundation

/// A file played slower, faster or in another key, looking to the rest of the player like a longer or shorter file.
final class SpeedSource: FrameSource {
    /// Silence around the file, so the time stretcher's fade-in and unfinished last grain fall outside the music.
    private final class Padded: FrameSource {
        let base: FrameSource
        let lead: Int64
        let info: StreamInfo
        private var pos: Int64 = 0
        private var ended: Int64 = .max

        init(_ base: FrameSource, lead: Int64) { self.base = base; self.lead = lead; info = base.info }

        func seek(to frame: Int64) {
            pos = max(0, frame)
            base.seek(to: max(0, pos - lead))
            ended = .max
        }

        func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
            let ch = info.channels
            if pos < lead {
                let n = Int(min(Int64(frames), lead - pos))
                buf.update(repeating: 0, count: n * ch)
                pos += Int64(n)
                return n
            }
            if ended == .max {
                let n = base.read(into: buf, frames: frames)
                if n > 0 { pos += Int64(n); return n }
                ended = pos
            }
            let n = lead == 0 ? 0 : Int(max(0, min(Int64(frames), ended + 16_384 - pos)))
            buf.update(repeating: 0, count: n * ch)
            pos += Int64(n)
            return n
        }
    }

    /// Output frames thrown away after a seek: the stretcher's first half grain.
    private static let settle = 1024

    let info: StreamInfo
    private let inner: VarispeedSource
    private let ratio: Double
    private let skip: Int
    private let lead: Int64
    private var pos: Int64 = 0
    private var primed = false
    private let scrap: UnsafeMutablePointer<Int32>

    init(_ base: FrameSource, speed: PlaybackSpeed) {
        let control = VarispeedControl()
        control.ratio = speed.ratio
        control.keyLock = speed.keepsPitch
        control.keyShift = speed.semitones
        ratio = control.ratio
        // the stretcher only runs when the pitch has to differ from what plain resampling would give
        let stretches = speed.keepsPitch ? ratio != 1 || control.keyShift != 0 : control.keyShift != 0
        skip = stretches ? Self.settle : 0
        lead = stretches ? Int64((Double(Self.settle) * ratio).rounded()) : 0
        inner = VarispeedSource(Padded(base, lead: lead), control: control)
        var i = base.info
        i.totalFrames = Int64((Double(base.info.totalFrames) / ratio).rounded())
        i.transparent = false
        info = i
        scrap = .allocate(capacity: Self.settle * base.info.channels)
    }
    deinit { scrap.deallocate() }

    func seek(to frame: Int64) {
        pos = max(0, min(frame, info.totalFrames))
        inner.seek(to: Int64((Double(pos) * ratio).rounded()))
        primed = false
    }

    func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
        if !primed {
            var left = skip
            while left > 0 {
                let n = inner.read(into: scrap, frames: left)
                if n == 0 { break }
                left -= n
            }
            primed = true
        }
        let want = info.isLive ? frames : Int(max(0, min(Int64(frames), info.totalFrames - pos)))
        var done = 0
        while done < want {
            let n = inner.read(into: buf + done * info.channels, frames: want - done)
            if n == 0 { break }
            done += n
        }
        // the promised length exactly, so the next track joins where this one is said to end
        if !info.isLive, done < want {
            (buf + done * info.channels).update(repeating: 0, count: (want - done) * info.channels)
            done = want
        }
        pos += Int64(done)
        return done
    }
}
