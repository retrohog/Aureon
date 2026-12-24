import Foundation
import AudioToolbox

// Opus in an Ogg container (.opus). Pages and packets are read here; each packet is decoded by the system's Opus decoder.
// Positions are in 48 kHz samples. The header's pre-skip and output gain and the last page's granule position are honoured.
// Mono and stereo only. For a chain of several streams, only the first is played.

/// One logical packet: where its bytes lie, and the page's granule position if it was the last one finished on that page.
struct OggPacket {
    var first: Range<Int>
    var more: [Range<Int>] = []          // pieces on later pages
    var granule: Int64?
    var endOfStream = false

    func bytes(in data: Data) -> Data {
        var out = data.subdata(in: first)
        for r in more { out.append(data.subdata(in: r)) }
        return out
    }
}

/// Walks the pages of the first Opus stream in a file. Damaged pages are skipped, with the packet they interrupt.
struct OggPacketReader {
    private let data: Data
    private var offset = 0
    private var serial: UInt32?
    private var sequence: UInt32?
    private var partial: [Range<Int>] = []
    private var ready: [OggPacket] = []
    private var readyAt = 0

    init(data: Data) { self.data = data }

    mutating func next() -> OggPacket? {
        while readyAt >= ready.count {
            ready.removeAll(keepingCapacity: true)
            readyAt = 0
            if !readPage() { return nil }
        }
        readyAt += 1
        return ready[readyAt - 1]
    }

    static let crcTable: [UInt32] = (0..<256).map { (i: Int) -> UInt32 in
        var r = UInt32(i) << 24
        for _ in 0..<8 { r = r & 0x8000_0000 != 0 ? (r << 1) ^ 0x04C1_1DB7 : r << 1 }
        return r
    }

    private mutating func resync() -> Bool {
        partial.removeAll()
        let from = offset + 1
        guard from < data.count, let found = data.range(of: Data("OggS".utf8), in: from..<data.count) else { return false }
        offset = found.lowerBound
        return true
    }

    /// Reads one page into `ready`. False at the end of the data.
    private mutating func readPage() -> Bool {
        guard offset + 27 <= data.count else { return false }
        let head = [UInt8](data.subdata(in: offset..<(offset + 27)))
        guard head[0] == 0x4F, head[1] == 0x67, head[2] == 0x67, head[3] == 0x53, head[4] == 0 else { return resync() }
        let segments = Int(head[26])
        guard offset + 27 + segments <= data.count else { return false }
        let lacing = [UInt8](data.subdata(in: (offset + 27)..<(offset + 27 + segments)))
        let bodyStart = offset + 27 + segments
        let end = bodyStart + lacing.reduce(0) { $0 + Int($1) }
        guard end <= data.count else { return resync() }

        var page = [UInt8](data.subdata(in: offset..<end))
        let stored = UInt32(page[22]) | UInt32(page[23]) << 8 | UInt32(page[24]) << 16 | UInt32(page[25]) << 24
        for i in 22..<26 { page[i] = 0 }
        var crc: UInt32 = 0
        let table = Self.crcTable
        for byte in page { crc = (crc << 8) ^ table[Int((crc >> 24) ^ UInt32(byte))] }
        guard crc == stored else { return resync() }

        let type = head[5]
        var granule: UInt64 = 0
        for i in 0..<8 { granule |= UInt64(head[6 + i]) << UInt64(8 * i) }
        let pageSerial = UInt32(head[14]) | UInt32(head[15]) << 8 | UInt32(head[16]) << 16 | UInt32(head[17]) << 24
        let pageSequence = UInt32(head[18]) | UInt32(head[19]) << 8 | UInt32(head[20]) << 16 | UInt32(head[21]) << 24
        offset = end

        if serial == nil {
            guard type & 0x02 != 0, end - bodyStart >= 8, data.subdata(in: bodyStart..<(bodyStart + 8)) == Data("OpusHead".utf8) else { return true }
            serial = pageSerial
        }
        guard pageSerial == serial else { return true }
        if let last = sequence, pageSequence != last &+ 1 { partial.removeAll() }
        sequence = pageSequence

        let continued = type & 0x01 != 0
        var skipping = continued && partial.isEmpty
        if !continued { partial.removeAll() }
        var start = bodyStart, p = bodyStart
        for value in lacing {
            p += Int(value)
            if value < 255 {
                if !skipping {
                    if p > start || partial.isEmpty { partial.append(start..<p) }
                    var packet = OggPacket(first: partial[0])
                    packet.more = Array(partial.dropFirst())
                    ready.append(packet)
                }
                skipping = false
                partial.removeAll()
                start = p
            }
        }
        if p > start && !skipping {
            partial.append(start..<p)
            if partial.count > 4096 { partial.removeAll() }      // no real packet is that long
        }
        if !ready.isEmpty {
            let i = ready.count - 1
            let signed = Int64(bitPattern: granule)
            if signed >= 0 { ready[i].granule = signed }
            ready[i].endOfStream = type & 0x04 != 0
        }
        return true
    }
}

final class OggOpusSource: FrameSource {
    private struct Packet { var start: Int64; var frames: Int; var bytes: OggPacket }

    /// What the converter's input callback hands over: one packet.
    private final class Feed {
        static let capacity = 1 << 17
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: Feed.capacity)
        let desc = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
        var size: UInt32 = 0
        var channels: UInt32 = 2
        var used = true
        deinit { bytes.deallocate(); desc.deallocate() }
    }

    private static let noMoreData: OSStatus = 0x6E6D_6F72
    private static let preRoll: Int64 = 3840             // 80 ms decoded and discarded after a seek

    let info: StreamInfo
    private let data: Data
    private let path: String
    private let packets: [Packet]
    private let preSkip: Int64
    private let gain: Double
    private let feed = Feed()
    private var converter: AudioConverterRef?
    private var position: Int64 = 0
    private var nextPacket = 0
    private var fresh = true
    private var buffer: [Int32] = []
    private var bufferStart: Int64 = 0                    // in samples of the stream, pre-skip included
    private var bufferFrames = 0

    init(path: String) throws {
        let name = (path as NSString).lastPathComponent
        let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        var reader = OggPacketReader(data: data)
        guard let headPacket = reader.next() else { throw AureonError.message("\(name) is not an Opus file") }
        let head = [UInt8](headPacket.bytes(in: data).prefix(19))
        guard head.count == 19, head.starts(with: Array("OpusHead".utf8)), head[8] & 0xF0 == 0 else { throw AureonError.message("\(name) is not an Opus file") }
        let channels = Int(head[9])
        guard head[18] == 0, channels == 1 || channels == 2 else { throw AureonError.message("\(name): only mono and stereo Opus can be played") }
        let preSkip = Int64(head[10]) | Int64(head[11]) << 8
        let gainQ8 = Int16(bitPattern: UInt16(head[16]) | UInt16(head[17]) << 8)
        _ = reader.next()                                 // OpusTags

        var found: [Packet] = []
        var samples: Int64 = 0
        var origin: Int64? = nil                          // granule position of the first decoded sample
        var lastGranule: Int64? = nil
        while let p = reader.next() {
            var lead = [UInt8](data.subdata(in: p.first.lowerBound..<min(p.first.upperBound, p.first.lowerBound + 2)))
            if lead.count < 2, let r = p.more.first { lead += data.subdata(in: r.lowerBound..<min(r.upperBound, r.lowerBound + 2 - lead.count)) }
            let size = p.more.reduce(p.first.count) { $0 + $1.count }
            if let frames = Self.duration(lead), size <= Feed.capacity {
                found.append(Packet(start: samples, frames: frames, bytes: p))
                samples += Int64(frames)
            }
            if let g = p.granule {
                if origin == nil { origin = p.endOfStream ? 0 : max(0, g - samples) }
                lastGranule = g
            }
            if p.endOfStream { break }
        }
        var end = samples
        if let g = lastGranule { end = max(0, min(samples, g - (origin ?? 0))) }
        let total = end - preSkip
        guard total > 0, let firstPacket = found.first else { throw AureonError.message("\(name) has no audio") }

        var input = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
                                                mFramesPerPacket: UInt32(firstPacket.frames), mBytesPerFrame: 0,
                                                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        var output = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                                 mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                 mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
                                                 mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var made: AudioConverterRef?
        try check(AudioConverterNew(&input, &output, &made), "Opus decoder")
        guard let made else { throw AureonError.message("this system has no Opus decoder") }

        converter = made
        self.data = data
        self.path = path
        packets = found
        self.preSkip = preSkip
        gain = pow(10.0, Double(gainQ8) / 5120.0)         // dB in 1/256 steps
        info = StreamInfo(sampleRate: 48_000, channels: channels, sourceBits: 0, totalFrames: total, codec: "Opus (lossy)", transparent: false)
        feed.channels = UInt32(channels)
        FileUse.shared.opened(path)
    }

    deinit {
        if let converter { AudioConverterDispose(converter) }
        FileUse.shared.closed(path)
    }

    /// Length of a packet in 48 kHz samples, from its first one or two bytes (RFC 6716, section 3.1).
    static func duration(_ packet: [UInt8]) -> Int? {
        guard let toc = packet.first else { return nil }
        let config = Int(toc >> 3)
        let frame: Int
        if config < 12 { frame = [480, 960, 1920, 2880][config & 3] }
        else if config < 16 { frame = [480, 960][config & 1] }
        else { frame = [120, 240, 480, 960][config & 3] }
        let count: Int
        switch toc & 3 {
        case 0: count = 1
        case 1, 2: count = 2
        default:
            guard packet.count > 1 else { return nil }
            count = Int(packet[1] & 0x3F)
        }
        let total = frame * count
        return total > 0 && total <= 5760 ? total : nil
    }

    func seek(to frame: Int64) {
        position = max(0, min(frame, info.totalFrames))
        let from = max(0, position + preSkip - Self.preRoll)
        var lo = 0, hi = packets.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if packets[mid].start <= from { lo = mid } else { hi = mid - 1 }
        }
        nextPacket = lo
        bufferFrames = 0
        bufferStart = 0
        fresh = true
        if let converter { AudioConverterReset(converter) }
    }

    func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
        let ch = info.channels
        var done = 0
        while done < frames && position < info.totalFrames {
            let sample = position + preSkip
            if sample >= bufferStart && sample < bufferStart + Int64(bufferFrames) {
                let inside = Int(sample - bufferStart)
                let n = Int(min(Int64(min(frames - done, bufferFrames - inside)), info.totalFrames - position))
                buffer.withUnsafeBufferPointer { p in
                    if let base = p.baseAddress { (buf + done * ch).update(from: base + inside * ch, count: n * ch) }
                }
                done += n
                position += Int64(n)
            } else {
                guard nextPacket < packets.count else { break }
                decode(packets[nextPacket])
                nextPacket += 1
            }
        }
        return done
    }

    /// Decodes one packet into `buffer`. A packet the decoder refuses becomes silence, so positions stay right.
    private func decode(_ packet: Packet) {
        let ch = info.channels
        let bytes = packet.bytes.bytes(in: data)
        _ = DiskStats.reads.n.add(1, ordering: .relaxed)
        bytes.copyBytes(to: feed.bytes, count: min(bytes.count, Feed.capacity))
        feed.size = UInt32(min(bytes.count, Feed.capacity))
        feed.desc.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: UInt32(packet.frames), mDataByteSize: feed.size)
        feed.used = false

        var pcm = [Float](repeating: 0, count: packet.frames * ch)
        var produced = UInt32(packet.frames)
        if let converter {
            let status: OSStatus = pcm.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: UInt32(ch), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                return AudioConverterFillComplexBuffer(converter, { _, ioN, ioData, outDescs, user in
                    guard let user else { ioN.pointee = 0; return OggOpusSource.noMoreData }
                    let feed = Unmanaged<Feed>.fromOpaque(user).takeUnretainedValue()
                    if feed.used { ioN.pointee = 0; return OggOpusSource.noMoreData }
                    feed.used = true
                    ioData.pointee.mNumberBuffers = 1
                    ioData.pointee.mBuffers.mNumberChannels = feed.channels
                    ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(feed.bytes)
                    ioData.pointee.mBuffers.mDataByteSize = feed.size
                    ioN.pointee = 1
                    if let outDescs { outDescs.pointee = feed.desc }
                    return noErr
                }, Unmanaged.passUnretained(feed).toOpaque(), &produced, &list, nil)
            }
            if status != noErr && status != Self.noMoreData { produced = 0 }
        } else {
            produced = 0
        }

        // A decoder that trims its own start returns less the first time: that belongs at the front.
        let got = min(Int(produced), packet.frames)
        let lead = fresh ? packet.frames - got : 0
        fresh = false
        buffer = [Int32](repeating: 0, count: packet.frames * ch)
        for i in 0..<(got * ch) {
            let v = max(-2_147_483_648.0, min(2_147_483_647.0, Double(pcm[i]) * gain * 2_147_483_648.0))
            buffer[lead * ch + i] = v.isFinite ? Int32(v) : 0
        }
        bufferStart = packet.start
        bufferFrames = packet.frames
    }
}
