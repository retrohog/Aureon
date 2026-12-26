import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// The sizes the model was made for. Tests use small ones so they run quickly.
struct VoiceShape: Equatable {
    var size = 2048, hop = 441, segment = 352_800, step = 176_400, fade = 35_280
    var bins: Int { size / 2 + 1 }
    var frames: Int { 1 + segment / hop }
    /// What is mirrored onto each end of a long enough song, so its edges sit in the middle of a segment like the rest.
    var border: Int { segment - step }
}

/// The one thing that differs between platforms: a complex FFT of a fixed power-of-two length, in place, the inverse scaled by 1/n.
protocol VoiceFFT {
    func transform(_ re: inout [Double], _ im: inout [Double], inverse: Bool)
}

/// Plain radix-2 transform: the reference the fast one is checked against.
struct PlainFFT: VoiceFFT {
    func transform(_ re: inout [Double], _ im: inout [Double], inverse: Bool) {
        let n = re.count
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j |= bit
            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= n {
            let angle = (inverse ? 2 : -2) * Double.pi / Double(len)
            for k in 0..<(len / 2) {
                let wr = cos(angle * Double(k)), wi = sin(angle * Double(k))
                for i in stride(from: k, to: n, by: len) {
                    let o = i + len / 2
                    let r = re[o] * wr - im[o] * wi, m = re[o] * wi + im[o] * wr
                    re[o] = re[i] - r; im[o] = im[i] - m
                    re[i] += r; im[i] += m
                }
            }
            len <<= 1
        }
        if inverse { for i in 0..<n { re[i] /= Double(n); im[i] /= Double(n) } }
    }
}

#if canImport(Accelerate)
final class FastFFT: VoiceFFT {
    private let setup: FFTSetupD, log2n: vDSP_Length
    init(size: Int) {
        log2n = vDSP_Length(size.trailingZeroBitCount)
        setup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2))!
    }
    deinit { vDSP_destroy_fftsetupD(setup) }

    func transform(_ re: inout [Double], _ im: inout [Double], inverse: Bool) {
        let n = re.count
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zipD(setup, &split, 1, log2n, FFTDirection(inverse ? kFFTDirection_Inverse : kFFTDirection_Forward))
            }
        }
        if inverse { for k in 0..<n { re[k] /= Double(n); im[k] /= Double(n) } }
    }
}
#endif

/// Where [channel part, bin, frame] sits in a model array of shape [1, 4, bins, frames]. Core ML may pad rows, so strides are never assumed.
struct VoiceLayout: Equatable {
    var part: Int, bin: Int, frame: Int
    init(part: Int, bin: Int, frame: Int) { self.part = part; self.bin = bin; self.frame = frame }
    init(packed shape: VoiceShape) { part = shape.bins * shape.frames; bin = shape.frames; frame = 1 }
    func callAsFunction(_ p: Int, _ b: Int, _ t: Int) -> Int { p * part + b * bin + t * frame }
}

/// Short-time Fourier transform of one stereo segment, as the model expects it: periodic Hann, not normalised, centred by mirroring.
struct VoiceSTFT {
    let shape: VoiceShape
    private let fft: VoiceFFT
    private let window: [Double]

    init(shape: VoiceShape = VoiceShape(), fft: VoiceFFT? = nil) {
        self.shape = shape
#if canImport(Accelerate)
        self.fft = fft ?? FastFFT(size: shape.size)
#else
        self.fft = fft ?? PlainFFT()
#endif
        window = (0..<shape.size).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(shape.size)) }
    }

    /// `audio` holds `shape.segment` samples. Writes parts `channel * 2` (real) and `channel * 2 + 1` (imaginary).
    func forward(_ audio: [Float], channel: Int, into out: UnsafeMutablePointer<Float>, layout: VoiceLayout) {
        let n = shape.size, half = n / 2, length = shape.segment
        var re = [Double](repeating: 0, count: n), im = re
        for t in 0..<shape.frames {
            let start = t * shape.hop - half
            for i in 0..<n {
                var k = start + i
                if k < 0 { k = -k } else if k >= length { k = 2 * length - 2 - k }
                re[i] = Double(audio[k]) * window[i]; im[i] = 0
            }
            fft.transform(&re, &im, inverse: false)
            for b in 0...half {
                out[layout(channel * 2, b, t)] = Float(re[b])
                out[layout(channel * 2 + 1, b, t)] = Float(im[b])
            }
        }
    }

    /// Overlap-add divided by the summed squared window.
    func inverse(_ spec: UnsafePointer<Float>, channel: Int, layout: VoiceLayout) -> [Float] {
        let n = shape.size, half = n / 2
        var sum = [Double](repeating: 0, count: n + shape.hop * (shape.frames - 1)), envelope = sum
        var re = [Double](repeating: 0, count: n), im = re
        for t in 0..<shape.frames {
            for b in 0...half {
                re[b] = Double(spec[layout(channel * 2, b, t)])
                // a real signal has no imaginary part at 0 Hz and at the top
                im[b] = b == 0 || b == half ? 0 : Double(spec[layout(channel * 2 + 1, b, t)])
            }
            for b in 1..<half { re[n - b] = re[b]; im[n - b] = -im[b] }
            fft.transform(&re, &im, inverse: true)
            let at = t * shape.hop
            for i in 0..<n { sum[at + i] += re[i] * window[i]; envelope[at + i] += window[i] * window[i] }
        }
        return (0..<shape.segment).map { Float(sum[half + $0] / envelope[half + $0]) }
    }
}

/// Something that takes one stereo segment of `VoiceShape.segment` samples and gives back the voice in it.
protocol VoiceModel: AnyObject {
    func voice(left: [Float], right: [Float]) throws -> (left: [Float], right: [Float])
}

/// Cuts a song of unknown length into overlapping segments, separates each and joins the answers, holding only about one segment at a time.
final class VoiceOverlap {
    typealias Pair = (left: [Float], right: [Float])
    private let shape: VoiceShape
    private let separate: (Pair) throws -> Pair
    private let emit: (Pair) throws -> Void
    private var x: Pair = ([], [])                 // the song (with its mirrored head) from the current segment's start on
    private var acc: Pair = ([], [])
    private var weights: [Float] = []
    private var headed = false, first = true
    private var skip = 0                           // mirrored head still to be dropped from the output
    private var received = 0, sent = 0
    /// Segments separated so far.
    private(set) var segments = 0

    init(shape: VoiceShape = VoiceShape(), separate: @escaping (Pair) throws -> Pair, emit: @escaping (Pair) throws -> Void) {
        self.shape = shape; self.separate = separate; self.emit = emit
    }

    func push(left: [Float], right: [Float]) throws {
        x.left += left; x.right += right; received += left.count
        if !headed && received > 2 * shape.border { addHead() }
        // only once there is more than a whole segment is it certain that this one is not the last
        while headed && x.left.count > shape.segment { try run(last: false) }
    }

    func finish() throws {
        guard received > 0 else { return }
        if headed {
            mirrorTail(shape.border)
        } else {
            headed = true                          // too short to mirror
        }
        while x.left.count > shape.segment { try run(last: false) }
        try run(last: true)
    }

    private func addHead() {
        headed = true
        let b = shape.border
        x.left = x.left[1...b].reversed() + x.left
        x.right = x.right[1...b].reversed() + x.right
        skip = b
    }

    private func mirrorTail(_ count: Int) {
        let n = x.left.count
        x.left += x.left[(n - 1 - count)..<(n - 1)].reversed()
        x.right += x.right[(n - 1 - count)..<(n - 1)].reversed()
    }

    /// A tail shorter than a segment is mirrored when it is over half of one, else padded with silence.
    private func padded(_ a: [Float]) -> [Float] {
        let n = min(a.count, shape.segment)
        var s = Array(a[0..<n])
        if n == shape.segment { return s }
        if n > shape.segment / 2 {
            for i in 0..<(shape.segment - n) { s.append(a[n - 2 - i]) }
        } else {
            s += [Float](repeating: 0, count: shape.segment - n)
        }
        return s
    }

    private func run(last: Bool) throws {
        let n = min(x.left.count, shape.segment), fade = shape.fade
        let y = try separate((padded(x.left), padded(x.right)))
        segments += 1
        if acc.left.count < n {
            let more = [Float](repeating: 0, count: n - acc.left.count)
            acc.left += more; acc.right += more; weights += more
        }
        for i in 0..<n {
            var w: Float = 1
            if !first && i < fade { w = Float(i) / Float(fade - 1) }
            if !last && i >= shape.segment - fade { w = Float(shape.segment - 1 - i) / Float(fade - 1) }
            acc.left[i] += y.left[i] * w; acc.right[i] += y.right[i] * w; weights[i] += w
        }
        first = false
        let done = last ? n : shape.step
        var out: Pair = ([], [])
        for i in 0..<done {
            if skip > 0 { skip -= 1; continue }
            if sent == received { break }          // the mirrored tail
            let w = max(weights[i], 1e-12)
            out.left.append(acc.left[i] / w); out.right.append(acc.right[i] / w)
            sent += 1
        }
        if !out.left.isEmpty { try emit(out) }
        x.left.removeFirst(done); x.right.removeFirst(done)
        acc.left.removeFirst(done); acc.right.removeFirst(done); weights.removeFirst(done)
    }
}
