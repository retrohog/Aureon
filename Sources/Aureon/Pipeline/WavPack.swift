import Foundation

// WavPack (.wv), versions 4 and 5: lossless and hybrid-lossy PCM, 8 to 32-bit integer and 32-bit float, any channel count.
// Each block carries everything needed to decode it, so seeking is a block lookup. Every block's CRC is checked; a block that
// fails plays as silence. A correction file (.wvc) is not read, so hybrid files are reported as lossy. DSD WavPack is not decoded.

/// Opens the formats decoded in the app itself. Nil means the path is not one of them.
func openExtraFormat(path: String) throws -> FrameSource? {
    switch (path as NSString).pathExtension.lowercased() {
    case "wv": return try WavPackSource(path: path)
    case "opus": return try OggOpusSource(path: path)
    default: return nil
    }
}

private enum WVFlag {
    static let mono: UInt32 = 0x4, hybrid: UInt32 = 0x8, joint: UInt32 = 0x10, float: UInt32 = 0x80, int32: UInt32 = 0x100
    static let hybridBitrate: UInt32 = 0x200, hybridBalance: UInt32 = 0x400, initial: UInt32 = 0x800, final: UInt32 = 0x1000
    static let falseStereo: UInt32 = 0x4000_0000, dsd: UInt32 = 0x8000_0000
}

private struct WVHeader {
    var index: Int64        // first frame of the block
    var samples: Int
    var flags: UInt32
    var crc: UInt32
    var length: Int         // the whole block, header included
}

private struct WVBlock {
    var samples: [Int32]    // interleaved, left-justified
    var channels: Int
    var rate: Double
    var bits: Int
    var lossy: Bool
}

final class WavPackSource: FrameSource {
    private struct Segment { var start: Int64; var count: Int; var offset: Int }

    let info: StreamInfo
    private let data: Data
    private let path: String
    private let segments: [Segment]
    private var position: Int64 = 0
    private var cachedIndex = -1
    private var cache: [Int32] = []

    init(path: String) throws {
        let name = (path as NSString).lastPathComponent
        let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        var found: [Segment] = []
        var offset = 0, first: Int64 = 0, end: Int64 = 0
        var open = false                                  // the last segment still waits for its final block
        while let h = Self.header(data, at: offset) {
            if h.samples > 0 {
                if h.flags & WVFlag.initial != 0 {
                    if found.isEmpty { first = h.index }
                    let start = h.index - first
                    // blocks must run forward; a huge hole means a damaged index
                    if open || start < end || start - end > 1 << 22 { break }
                    found.append(Segment(start: start, count: h.samples, offset: offset))
                    end = start + Int64(h.samples)
                    open = true
                }
                if h.flags & WVFlag.final != 0 { open = false }
            }
            offset += h.length
        }
        if open, !found.isEmpty { found.removeLast() }    // cut off in the middle of a multichannel group
        guard let head = found.first, let last = found.last else { throw AureonError.message("\(name) is not a WavPack file that can be read") }
        guard let block = Self.decodeSegment(data, at: head.offset, count: head.count) else { throw AureonError.message("\(name): this kind of WavPack cannot be decoded, or the file is damaged") }
        self.data = data
        self.path = path
        segments = found
        cache = block.samples
        cachedIndex = 0
        info = StreamInfo(sampleRate: block.rate, channels: block.channels, sourceBits: block.bits, totalFrames: last.start + Int64(last.count),
                          codec: block.lossy ? "WavPack (lossy)" : "WavPack", transparent: !block.lossy)
        FileUse.shared.opened(path)
    }

    deinit { FileUse.shared.closed(path) }

    func seek(to frame: Int64) { position = max(0, min(frame, info.totalFrames)) }

    func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
        let ch = info.channels
        var done = 0
        while done < frames && position < info.totalFrames {
            var lo = 0, hi = segments.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if segments[mid].start <= position { lo = mid } else { hi = mid - 1 }
            }
            let s = segments[lo]
            let inside = Int(position - s.start)
            var n: Int
            if inside < s.count {
                load(lo)
                n = min(frames - done, s.count - inside)
                cache.withUnsafeBufferPointer { p in
                    if let base = p.baseAddress { (buf + done * ch).update(from: base + inside * ch, count: n * ch) }
                }
            } else {                                      // a hole between blocks
                let next = lo + 1 < segments.count ? segments[lo + 1].start : info.totalFrames
                n = Int(min(Int64(frames - done), next - position))
                if n <= 0 { break }
                (buf + done * ch).update(repeating: 0, count: n * ch)
            }
            done += n
            position += Int64(n)
        }
        return done
    }

    private func load(_ i: Int) {
        if i == cachedIndex { return }
        _ = DiskStats.reads.n.add(1, ordering: .relaxed)
        let s = segments[i]
        if let block = Self.decodeSegment(data, at: s.offset, count: s.count), block.channels == info.channels {
            cache = block.samples
        } else {
            cache = [Int32](repeating: 0, count: s.count * info.channels)
        }
        cachedIndex = i
    }

    // MARK: Container

    private static func header(_ d: Data, at offset: Int) -> WVHeader? {
        guard offset >= 0, offset + 32 <= d.count else { return nil }
        let b = [UInt8](d.subdata(in: offset..<(offset + 32)))
        func u32(_ i: Int) -> UInt32 { UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 }
        guard b[0] == 0x77, b[1] == 0x76, b[2] == 0x70, b[3] == 0x6B else { return nil }      // "wvpk"
        let size = Int(u32(4)), version = Int(b[8]) | Int(b[9]) << 8
        let samples = Int(u32(20))
        guard size >= 24, size <= 1 << 24, (0x402...0x410).contains(version), samples <= 131_072, offset + 8 + size <= d.count else { return nil }
        let index = Int64(u32(16)) | Int64(b[10]) << 32
        return WVHeader(index: index, samples: samples, flags: u32(24), crc: u32(28), length: 8 + size)
    }

    /// Decodes the blocks that together hold one stretch of time (one block for mono and stereo).
    private static func decodeSegment(_ d: Data, at start: Int, count: Int) -> WVBlock? {
        var offset = start
        var parts: [WVBlock] = []
        var channels = 0
        while true {
            guard let h = header(d, at: offset) else { return nil }
            if h.samples > 0 {
                guard h.samples == count, let block = decodeBlock([UInt8](d.subdata(in: offset..<(offset + h.length))), h) else { return nil }
                parts.append(block)
                channels += block.channels
                if channels > 32 { return nil }
                if h.flags & WVFlag.final != 0 { break }
            }
            offset += h.length
        }
        guard var out = parts.first else { return nil }
        if parts.count == 1 { return out }
        var all = [Int32](repeating: 0, count: count * channels)
        var c = 0
        for p in parts {
            for f in 0..<count { for k in 0..<p.channels { all[f * channels + c + k] = p.samples[f * p.channels + k] } }
            c += p.channels
        }
        out.samples = all
        out.channels = channels
        return out
    }

    // MARK: Block

    private static let standardRates: [Double] = [6000, 8000, 9600, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000, 64000, 88200, 96000, 192000]

    private static func decodeBlock(_ b: [UInt8], _ h: WVHeader) -> WVBlock? {
        let flags = h.flags
        if flags & WVFlag.dsd != 0 { return nil }

        var meta: [Int: Range<Int>] = [:]
        var p = 32
        while p + 2 <= b.count {
            let id = Int(b[p])
            var words = Int(b[p + 1]), head = 2
            if id & 0x80 != 0 {
                guard p + 4 <= b.count else { return nil }
                words |= Int(b[p + 2]) << 8 | Int(b[p + 3]) << 16
                head = 4
            }
            let length = words * 2 - (id & 0x40 != 0 ? 1 : 0)
            guard length >= 0, p + head + words * 2 <= b.count else { return nil }
            meta[id & 0x3F] = (p + head)..<(p + head + length)
            p += head + words * 2
        }
        if meta[0x2C] != nil { return nil }               // the newer extension stream is not supported

        let stored = flags & (WVFlag.mono | WVFlag.falseStereo) != 0 ? 1 : 2
        let outChannels = flags & WVFlag.mono != 0 ? 1 : 2
        let mono = stored == 1

        var rate: Double = 0
        let rateIndex = Int((flags >> 23) & 0xF)
        if rateIndex < 15 {
            rate = standardRates[rateIndex]
        } else if let r = meta[0x27], r.count >= 3 {
            var v = 0
            for (i, byte) in b[r].prefix(4).enumerated() { v |= Int(byte) << (8 * i) }
            rate = Double(v & 0x7FFF_FFFF)
        }
        guard rate >= 1, rate <= 16_000_000 else { return nil }

        guard var passes = readPasses(b, meta, mono: mono), let vars = meta[0x05], vars.count == 6 * stored,
              let bitstream = meta[0x0A] else { return nil }

        var entropy = WVEntropy(flags: flags, mono: mono)
        var q = vars.lowerBound
        for c in 0..<stored {
            for n in 0..<3 {
                entropy.channel[c].median[n] = UInt32(truncatingIfNeeded: WVMath.exp2s(Int(b[q]) | Int(b[q + 1]) << 8))
                q += 2
            }
        }
        if flags & WVFlag.hybrid != 0 {
            guard let r = meta[0x06], entropy.readProfile(b, r) else { return nil }
        }

        var bits = WVBits(b, bitstream)
        guard var buf = entropy.decode(&bits, count: h.samples * stored), !bits.overrun else { return nil }

        for i in passes.indices { passes[i].run(&buf, channels: stored) }
        if !mono && flags & WVFlag.joint != 0 {
            for f in 0..<h.samples {
                buf[2 * f + 1] &-= buf[2 * f] >> 1
                buf[2 * f] &+= buf[2 * f + 1]
            }
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for x in buf { crc = crc &* 3 &+ UInt32(bitPattern: x) }
        guard crc == h.crc else { return nil }

        let bytes = Int(flags & 3) + 1
        var sourceBits = bytes * 8
        if flags & WVFlag.float != 0 {
            guard let r = meta[0x08], r.count >= 4, floatValues(&buf, b, info: r, extra: meta[0x0C]) else { return nil }
            sourceBits = 32
        } else {
            var shift = Int((flags >> 13) & 0x1F)
            sourceBits = max(1, sourceBits - shift)
            if flags & WVFlag.int32 != 0 {
                guard let r = meta[0x09], r.count >= 4, int32Values(&buf, b, info: r, extra: meta[0x0C], shift: &shift) else { return nil }
            }
            guard shift < 32 else { return nil }
            let align = 32 - 8 * bytes
            if flags & WVFlag.hybrid != 0 {
                let low = (Int32.min >> Int32(align)) >> Int32(shift), high = (Int32.max >> Int32(align)) >> Int32(shift)
                for i in buf.indices { buf[i] = max(low, min(high, buf[i])) }
            }
            let total = Int32((shift + align) & 31)
            if total != 0 { for i in buf.indices { buf[i] = buf[i] &<< total } }
        }

        if outChannels > stored {
            var wide = [Int32](repeating: 0, count: buf.count * 2)
            for i in buf.indices { wide[2 * i] = buf[i]; wide[2 * i + 1] = buf[i] }
            buf = wide
        }
        return WVBlock(samples: buf, channels: outChannels, rate: rate, bits: sourceBits, lossy: flags & WVFlag.hybrid != 0)
    }

    private static func readPasses(_ b: [UInt8], _ meta: [Int: Range<Int>], mono: Bool) -> [WVPass]? {
        var passes: [WVPass] = []
        if let r = meta[0x02] {
            guard r.count <= 16 else { return nil }
            for byte in b[r].reversed() {                 // stored last pass first
                let term = Int(byte & 0x1F) - 5
                guard term != 0, term >= -3, !(term > 8 && term < 17), term <= 18, !(mono && term < 0) else { return nil }
                passes.append(WVPass(term: term, delta: Int32(byte >> 5)))
            }
        }
        if let r = meta[0x03] {
            let per = mono ? 1 : 2
            let supplied = r.count / per
            guard supplied <= passes.count else { return nil }
            func restore(_ byte: UInt8) -> Int32 {
                var w = Int32(Int8(bitPattern: byte)) << 3
                if w > 0 { w += (w + 64) >> 7 }
                return w
            }
            var q = r.lowerBound
            for k in 0..<supplied {
                let i = passes.count - 1 - k
                passes[i].weightA = restore(b[q])
                if !mono { passes[i].weightB = restore(b[q + 1]) }
                q += per
            }
        }
        if let r = meta[0x04] {
            var q = r.lowerBound
            func take() -> Int32 {
                guard q + 2 <= r.upperBound else { q = r.upperBound; return 0 }
                let v = Int(Int16(bitPattern: UInt16(b[q]) | UInt16(b[q + 1]) << 8))
                q += 2
                return WVMath.exp2s(v)
            }
            var i = passes.count - 1
            while i >= 0 && q < r.upperBound {
                let term = passes[i].term
                if term > 8 {
                    passes[i].a[0] = take(); passes[i].a[1] = take()
                    if !mono { passes[i].b[0] = take(); passes[i].b[1] = take() }
                } else if term < 0 {
                    passes[i].a[0] = take(); passes[i].b[0] = take()
                } else {
                    for m in 0..<term {
                        passes[i].a[m] = take()
                        if !mono { passes[i].b[m] = take() }
                    }
                }
                i -= 1
            }
        }
        return passes
    }

    // MARK: Extended integers and float

    private static func int32Values(_ buf: inout [Int32], _ b: [UInt8], info r: Range<Int>, extra: Range<Int>?, shift: inout Int) -> Bool {
        let s = r.lowerBound
        let sent = Int(b[s]), zeros = Int(b[s + 1]), ones = Int(b[s + 2]), dups = Int(b[s + 3])
        guard sent < 32, zeros < 32, ones < 32, dups < 32 else { return false }
        func widen(_ x: Int32) -> Int32 {
            if zeros > 0 { return x &<< Int32(zeros) }
            if ones > 0 { return ((x &+ 1) &<< Int32(ones)) &- 1 }
            if dups > 0 { let low = x & 1; return ((x &+ low) &<< Int32(dups)) &- low }
            return x
        }
        if let e = extra {
            guard e.count >= 4 else { return false }
            let expected = le32(b, e.lowerBound)
            var bits = WVBits(b, (e.lowerBound + 4)..<e.upperBound)
            var crc: UInt32 = 0xFFFF_FFFF
            for i in buf.indices {
                var x = buf[i]
                if sent > 0 { x = (x &<< Int32(sent)) | Int32(truncatingIfNeeded: bits.get(sent)) }
                x = widen(x)
                buf[i] = x
                let u = UInt32(bitPattern: x)
                crc = crc &* 9 &+ (u & 0xFFFF) &* 3 &+ (u >> 16)
            }
            return crc == expected && !bits.overrun
        }
        if sent == 0 && zeros + ones + dups > 0 {
            for i in buf.indices { buf[i] = widen(buf[i]) }
        } else {
            shift += zeros + sent + ones + dups
        }
        return true
    }

    private static func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }

    /// Rebuilds IEEE floats from the stored integers, then scales them to 32-bit integers (1.0 is full scale).
    private static func floatValues(_ buf: inout [Int32], _ b: [UInt8], info r: Range<Int>, extra: Range<Int>?) -> Bool {
        let s = r.lowerBound
        let flags = Int(b[s]), floatShift = Int(b[s + 1]) & 31, maxExp = Int(b[s + 2])
        let shiftOnes = flags & 0x01 != 0, shiftSame = flags & 0x02 != 0, shiftSent = flags & 0x04 != 0
        let zerosSent = flags & 0x08 != 0, negativeZeros = flags & 0x10 != 0, exceptions = flags & 0x20 != 0
        var bits = WVBits(b, 0..<0)
        var expected: UInt32 = 0
        var exact = false
        if let e = extra {
            guard e.count >= 4 else { return false }
            expected = le32(b, e.lowerBound)
            bits = WVBits(b, (e.lowerBound + 4)..<e.upperBound)
            exact = true
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for i in buf.indices {
            var exponent = maxExp
            var mantissa: UInt32 = 0, expField: UInt32 = 0, sign: UInt32 = 0
            var value = buf[i]
            if value == 0 {
                if exact && zerosSent {
                    if bits.bit() != 0 {
                        mantissa = bits.get(23)
                        if maxExp >= 25 { expField = bits.get(8) }
                        sign = bits.bit()
                    } else if negativeZeros {
                        sign = bits.bit()
                    }
                }
            } else {
                value = value &<< Int32(floatShift)
                if value < 0 { value = 0 &- value; sign = 1 }
                if exact && value == 0x100_0000 {
                    if exceptions && bits.bit() != 0 { mantissa = bits.get(23) }
                    expField = 255
                } else {
                    var shifted = 0
                    if !exact && value >= 0x100_0000 {
                        while value & 0xF00_0000 != 0 { value >>= 1; exponent += 1 }
                    } else if exponent > 0 {
                        while value & 0x80_0000 == 0 {
                            exponent -= 1
                            if exponent == 0 { break }
                            shifted += 1
                            value = value &<< 1
                        }
                    }
                    if shifted > 0 && shifted < 32 {
                        let fill = Int32(bitPattern: (UInt32(1) << UInt32(shifted)) &- 1)
                        if shiftOnes || (exact && shiftSame && bits.bit() != 0) { value |= fill }
                        else if exact && shiftSent { value |= Int32(truncatingIfNeeded: bits.get(shifted)) & fill }
                    }
                    mantissa = UInt32(bitPattern: value) & 0x7F_FFFF
                    expField = UInt32(exponent & 0xFF)
                }
            }
            crc = crc &* 27 &+ mantissa &* 9 &+ expField &* 3 &+ sign
            let f = Float(bitPattern: sign << 31 | expField << 23 | mantissa)
            var scaled = f.isFinite ? (Double(f) * 2_147_483_648.0).rounded() : 0
            scaled = max(-2_147_483_648.0, min(2_147_483_647.0, scaled))
            buf[i] = Int32(scaled)
        }
        return !exact || (crc == expected && !bits.overrun)
    }
}

// MARK: - Bit stream, entropy coder and decorrelation

/// Bits read from the least significant end of each byte.
private struct WVBits {
    private let bytes: [UInt8]
    private var pos: Int
    private let end: Int
    private(set) var overrun = false

    init(_ bytes: [UInt8], _ range: Range<Int>) {
        self.bytes = bytes
        pos = range.lowerBound * 8
        end = range.upperBound * 8
    }

    mutating func bit() -> UInt32 {
        guard pos < end else { overrun = true; return 0 }
        let v = (bytes[pos >> 3] >> UInt8(pos & 7)) & 1
        pos += 1
        return UInt32(v)
    }

    mutating func get(_ n: Int) -> UInt32 {
        var v: UInt32 = 0
        for i in 0..<min(n, 32) { v |= bit() << UInt32(i) }
        return v
    }

    /// A count written as its bit length in ones, a zero, then the bits below the top one.
    mutating func elias() -> UInt32? {
        var n = 0
        while n < 33 && bit() != 0 { n += 1 }
        if n == 33 { return nil }
        if n < 2 { return UInt32(n) }
        return get(n - 1) | UInt32(1) << UInt32(n - 1)
    }

    /// A value from 0 to `maximum`, all about equally likely.
    mutating func code(_ maximum: UInt32) -> UInt32 {
        if maximum < 2 { return maximum == 1 ? bit() : 0 }
        let n = 32 - maximum.leadingZeroBitCount
        let extras = (UInt64(1) << UInt64(n)) - UInt64(maximum) - 1
        var v = UInt64(get(n - 1))
        if v >= extras { v = (v << 1) - extras + UInt64(bit()) }
        return UInt32(truncatingIfNeeded: v)
    }
}

private enum WVMath {
    static let exp2Table: [Int32] = (0..<256).map { Int32(((pow(2.0, Double($0) / 256.0) - 1.0) * 256.0).rounded()) }
    static let log2Table: [UInt32] = (0..<256).map { UInt32((log2(1.0 + Double($0) / 256.0) * 256.0).rounded()) }

    static func exp2s(_ log: Int) -> Int32 {
        if log < 0 { return 0 &- exp2s(-log) }
        let value = exp2Table[log & 0xFF] | 0x100
        let e = log >> 8
        if e <= 9 { return value >> Int32(9 - e) }
        return value &<< Int32((e - 9) & 31)
    }

    static func log2u(_ value: UInt32) -> UInt32 {
        let a = value &+ (value >> 9)
        let n = 32 - a.leadingZeroBitCount
        let index = n <= 8 ? (a << UInt32(9 - n)) & 0xFF : (a >> UInt32(n - 9)) & 0xFF
        return UInt32(n << 8) + log2Table[Int(index)]
    }
}

/// The adaptive "three medians" coder of the residuals.
private struct WVEntropy {
    struct Channel {
        var median: [UInt32] = [0, 0, 0]
        var slow: UInt32 = 0, limit: UInt32 = 0, acc: UInt32 = 0
        var delta: Int32 = 0

        func step(_ n: Int) -> UInt32 { (median[n] >> 4) &+ 1 }
        mutating func up(_ n: Int) { let d = UInt32(128 >> n); median[n] &+= ((median[n] &+ d) / d) &* 5 }
        mutating func down(_ n: Int) { let d = UInt32(128 >> n); median[n] &-= ((median[n] &+ (d - 2)) / d) &* 2 }
    }

    var channel = [Channel(), Channel()]
    let hybrid: Bool, bitrate: Bool, balance: Bool, mono: Bool

    init(flags: UInt32, mono: Bool) {
        hybrid = flags & WVFlag.hybrid != 0
        bitrate = flags & WVFlag.hybridBitrate != 0
        balance = flags & WVFlag.hybridBalance != 0
        self.mono = mono
    }

    mutating func readProfile(_ b: [UInt8], _ r: Range<Int>) -> Bool {
        let n = mono ? 1 : 2
        var q = r.lowerBound
        func take() -> Int? {
            guard q + 2 <= r.upperBound else { return nil }
            defer { q += 2 }
            return Int(b[q]) | Int(b[q + 1]) << 8
        }
        if bitrate {
            for c in 0..<n { guard let v = take() else { return false }; channel[c].slow = UInt32(truncatingIfNeeded: WVMath.exp2s(v)) }
        }
        for c in 0..<n { guard let v = take() else { return false }; channel[c].acc = UInt32(v) << 16 }
        if q < r.upperBound {
            for c in 0..<n { guard let v = take() else { return false }; channel[c].delta = WVMath.exp2s(Int(Int16(bitPattern: UInt16(v)))) }
        }
        return true
    }

    private mutating func updateLimits() {
        let n = mono ? 1 : 2
        var rate = [0, 0]
        for c in 0..<n {
            channel[c].acc = channel[c].acc &+ UInt32(bitPattern: channel[c].delta)
            rate[c] = Int(channel[c].acc >> 16)
        }
        if !bitrate {
            for c in 0..<n { channel[c].limit = UInt32(truncatingIfNeeded: WVMath.exp2s(rate[c])) }
            return
        }
        let level = [Int((channel[0].slow &+ 128) >> 8), Int((channel[1].slow &+ 128) >> 8)]
        if !mono && balance {
            let shift = (level[1] - level[0] + rate[1] + 1) >> 1
            if shift > rate[0] { rate = [0, rate[0] * 2] }
            else if -shift > rate[0] { rate = [rate[0] * 2, 0] }
            else { rate = [rate[0] - shift, rate[0] + shift] }
        }
        for c in 0..<n {
            let d = level[c] - rate[c]
            channel[c].limit = d > -0x100 ? UInt32(truncatingIfNeeded: WVMath.exp2s(d + 0x100)) : 0
        }
    }

    private mutating func track(_ c: Int, _ magnitude: UInt32?) {
        guard bitrate else { return }
        channel[c].slow = channel[c].slow &- ((channel[c].slow &+ 128) >> 8)
        if let magnitude { channel[c].slow = channel[c].slow &+ WVMath.log2u(magnitude) }
    }

    mutating func decode(_ bits: inout WVBits, count: Int) -> [Int32]? {
        var out = [Int32](repeating: 0, count: count)
        var holdingOne: UInt32 = 0
        var holdingZero = false
        var zeros: UInt32 = 0
        for i in 0..<count {
            if bits.overrun { return nil }
            let c = mono ? 0 : i & 1
            // when the signal has gone quiet, runs of zeros are written as a length
            if channel[0].median[0] < 2 && !holdingZero && holdingOne == 0 && channel[1].median[0] < 2 {
                if zeros > 0 {
                    zeros -= 1
                    if zeros > 0 { track(c, nil); continue }
                } else {
                    guard let run = bits.elias() else { return nil }
                    zeros = run
                    if zeros > 0 {
                        track(c, nil)
                        channel[0].median = [0, 0, 0]
                        channel[1].median = [0, 0, 0]
                        continue
                    }
                }
            }
            var ones: UInt32 = 0
            if holdingZero {
                holdingZero = false
            } else {
                while ones < 17 && bits.bit() != 0 { ones += 1 }
                if ones == 17 { return nil }
                if ones == 16 {
                    guard let more = bits.elias() else { return nil }
                    ones = more &+ 16
                }
                let carried = holdingOne
                holdingOne = ones & 1
                ones = (ones >> 1) &+ carried
                holdingZero = holdingOne == 0
            }
            if hybrid && (mono || i & 1 == 0) { updateLimits() }

            var low: UInt32 = 0, high: UInt32
            if ones == 0 {
                high = channel[c].step(0) - 1
                channel[c].down(0)
            } else {
                low = channel[c].step(0)
                channel[c].up(0)
                if ones == 1 {
                    high = low &+ channel[c].step(1) &- 1
                    channel[c].down(1)
                } else {
                    low = low &+ channel[c].step(1)
                    channel[c].up(1)
                    if ones == 2 {
                        high = low &+ channel[c].step(2) &- 1
                        channel[c].down(2)
                    } else {
                        low = low &+ (ones &- 2) &* channel[c].step(2)
                        high = low &+ channel[c].step(2) &- 1
                        channel[c].up(2)
                    }
                }
            }
            low &= 0x7FFF_FFFF
            high &= 0x7FFF_FFFF
            if low > high { high = low }

            var mid: UInt32
            let limit = channel[c].limit
            if limit == 0 {
                mid = low &+ bits.code(high - low)
            } else {
                mid = (high &+ low &+ 1) >> 1
                while high - low > limit {
                    if bits.bit() != 0 { low = mid } else { high = mid - 1 }
                    mid = (high &+ low &+ 1) >> 1
                }
            }
            let negative = bits.bit() != 0
            out[i] = Int32(bitPattern: negative ? ~mid : mid)
            track(c, mid)
        }
        return out
    }
}

/// One decorrelation pass: a single-tap adaptive predictor.
private struct WVPass {
    let term: Int
    let delta: Int32
    var weightA: Int32 = 0, weightB: Int32 = 0
    var a = [Int32](repeating: 0, count: 8)
    var b = [Int32](repeating: 0, count: 8)

    init(term: Int, delta: Int32) {
        self.term = term
        self.delta = delta
    }

    private static func apply(_ weight: Int32, _ sample: Int32) -> Int32 {
        Int32(truncatingIfNeeded: (Int64(weight) * Int64(sample) + 512) >> 10)
    }

    mutating func run(_ buf: inout [Int32], channels: Int) {
        if term > 0 {
            Self.forward(&buf, term: term, delta: delta, channels: channels, offset: 0, weight: &weightA, history: &a)
            if channels == 2 { Self.forward(&buf, term: term, delta: delta, channels: channels, offset: 1, weight: &weightB, history: &b) }
        } else {
            cross(&buf)
        }
    }

    /// Terms 1...8 predict from that many samples back; 17 and 18 extrapolate from the last two.
    private static func forward(_ buf: inout [Int32], term: Int, delta: Int32, channels: Int, offset: Int, weight: inout Int32, history: inout [Int32]) {
        var m = 0
        var i = offset
        while i < buf.count {
            let prediction: Int32
            if term == 17 { prediction = (2 &* history[0]) &- history[1] }
            else if term == 18 { prediction = ((3 &* history[0]) &- history[1]) >> 1 }
            else { prediction = history[m] }
            let residual = buf[i]
            let value = apply(weight, prediction) &+ residual
            if prediction != 0 && residual != 0 { weight = weight &+ ((prediction ^ residual) >= 0 ? delta : -delta) }
            if term > 8 {
                history[1] = history[0]
                history[0] = value
            } else {
                history[(m + term) & 7] = value
                m = (m + 1) & 7
            }
            buf[i] = value
            i += channels
        }
    }

    /// Terms -1...-3 predict one channel from the other; their weights are held within ±1024.
    private mutating func cross(_ buf: inout [Int32]) {
        var i = 0
        while i + 1 < buf.count {
            let left = buf[i], right = buf[i + 1]
            if term == -1 {
                let l = left &+ Self.apply(weightA, a[0])
                Self.clip(&weightA, delta, a[0], left)
                let r = right &+ Self.apply(weightB, l)
                Self.clip(&weightB, delta, l, right)
                a[0] = r
                buf[i] = l; buf[i + 1] = r
            } else if term == -2 {
                let r = right &+ Self.apply(weightB, b[0])
                Self.clip(&weightB, delta, b[0], right)
                let l = left &+ Self.apply(weightA, r)
                Self.clip(&weightA, delta, r, left)
                b[0] = l
                buf[i] = l; buf[i + 1] = r
            } else {
                let l = left &+ Self.apply(weightA, a[0])
                Self.clip(&weightA, delta, a[0], left)
                let r = right &+ Self.apply(weightB, b[0])
                Self.clip(&weightB, delta, b[0], right)
                a[0] = r
                b[0] = l
                buf[i] = l; buf[i + 1] = r
            }
            i += 2
        }
    }

    private static func clip(_ weight: inout Int32, _ delta: Int32, _ source: Int32, _ residual: Int32) {
        guard source != 0 && residual != 0 else { return }
        if (source ^ residual) >= 0 { weight = min(1024, weight &+ delta) }
        else { weight = max(-1024, weight &- delta) }
    }
}
