import Foundation

// The decoders for WavPack and Ogg Opus and the tag readers beside them. The WavPack streams below are small files built to
// exercise each part of the format; the expected samples are recomputed here from the formulas they were built from.
// The Opus streams carry the three-byte silence packet, so they check paging, trimming and positions rather than sound.

/// The test signal: a fixed pseudo-random sequence within ±amplitude.
private func pattern(_ i: Int, _ c: Int, _ amplitude: Int) -> Int { (i * i * 7 + i * 13 + c * 911) % (2 * amplitude + 1) - amplitude }

private func frames(_ count: Int, _ channels: Int, _ sample: (Int, Int) -> Int32) -> [Int32] {
    var out: [Int32] = []
    for i in 0..<count { for c in 0..<channels { out.append(sample(i, c)) } }
    return out
}

private func vector(_ base64: String) -> Data { Data(base64Encoded: base64) ?? Data() }

private func file(_ name: String, _ data: Data) -> String {
    let url = tempDir("aureon-formats").appendingPathComponent(name)
    do { try data.write(to: url) } catch { expect(false, "cannot write \(name): \(error)") }
    return url.path
}

private func decodes(_ name: String, _ base64: String, channels: Int, bits: Int, expected: [Int32], lossy: Bool = false) {
    do {
        let s = try WavPackSource(path: file(name + ".wv", vector(base64)))
        expect(s.info.channels == channels && s.info.sourceBits == bits && s.info.sampleRate == 44_100, "\(name): \(s.info)")
        expect(s.info.totalFrames == Int64(expected.count / channels), "\(name): \(s.info.totalFrames) frames")
        expect(s.info.transparent == !lossy && s.info.codec.contains("lossy") == lossy, "\(name): \(s.info.codec)")
        let got = readAll(s)
        let differs = zip(got, expected).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? -1
        expect(got == expected, "\(name): \(got.count) samples, first difference at \(differs)")
    } catch { expect(false, "\(name): \(error)") }
}

private func wavPackLosslessModes() {
    decodes("mono16", WavPackVectors.mono16, channels: 1, bits: 16, expected: frames(96, 1) { i, _ in
        if (10..<30).contains(i) { return 0 }
        let v: Int = i == 50 ? 30_000 : pattern(i, 0, 900)
        return Int32(v) << 16
    })
    decodes("joint16", WavPackVectors.joint16, channels: 2, bits: 16, expected: frames(48, 2) { i, c in Int32(i > 7 ? pattern(i, c, 1500) : 0) << 16 })
    decodes("stereo24", WavPackVectors.stereo24, channels: 2, bits: 24, expected: frames(40, 2) { i, c in Int32(pattern(i * 97, c, 8_000_000)) << 8 })
    decodes("false20", WavPackVectors.false20, channels: 2, bits: 20, expected: frames(32, 2) { i, _ in Int32(pattern(i, 0, 400_000)) << 12 })
    decodes("six", WavPackVectors.six, channels: 6, bits: 16, expected: frames(24, 6) { i, c in Int32(pattern(i, c, 700)) << 16 })
}

private func wavPackWideSamples() {
    decodes("int32", WavPackVectors.int32, channels: 2, bits: 32, expected: frames(32, 2) { i, c in
        Int32(truncatingIfNeeded: (pattern(i, c, 30_000) << 16) | ((i * 37 + c * 101) & 0xFFFF))
    })
    decodes("float32", WavPackVectors.float32, channels: 2, bits: 32, expected: frames(32, 2) { i, c in Int32(i % 11 == 0 ? 0 : pattern(i, c, 20_000)) << 16 })
}

private func wavPackHybrid() {
    let raw = [UInt8](vector(WavPackVectors.hybridOut))
    let expected = stride(from: 0, to: raw.count - 1, by: 2).map { Int32(Int16(bitPattern: UInt16(raw[$0]) | UInt16(raw[$0 + 1]) << 8)) << 16 }
    decodes("hybrid", WavPackVectors.hybrid, channels: 2, bits: 16, expected: expected, lossy: true)
}

private func wavPackSeek() {
    do {
        let s = try WavPackSource(path: file("seek.wv", vector(WavPackVectors.mono16)))
        let all = readAll(s)
        var buf = [Int32](repeating: 0, count: 10)
        for target in [70, 3, 60, 95] {                  // both sides of the block boundary at 64
            s.seek(to: Int64(target))
            let n = buf.withUnsafeMutableBufferPointer { p in p.baseAddress.map { s.read(into: $0, frames: 10) } ?? 0 }
            expect(n == min(10, 96 - target) && Array(buf.prefix(n)) == Array(all.dropFirst(target).prefix(n)), "seek to \(target): \(n)")
        }
        s.seek(to: 1000)
        expect(readAll(s).isEmpty, "a seek past the end reads nothing")
    } catch { expect(false, "seek: \(error)") }
}

private func wavPackDamage() {
    let good = vector(WavPackVectors.mono16)
    let firstBlock = 8 + (Int(good[4]) | Int(good[5]) << 8)
    do {
        let cut = try WavPackSource(path: file("cut.wv", good.prefix(good.count - 7)))
        expect(cut.info.totalFrames == 64 && readAll(cut).count == 64, "a cut file plays its whole blocks")
        var bad = good
        bad[firstBlock + 28] ^= 0x55                      // the second block's CRC
        let damaged = try WavPackSource(path: file("crc.wv", bad))
        let out = readAll(damaged)
        expect(out.count == 96 && out.suffix(32).allSatisfy { $0 == 0 } && out.prefix(10).contains { $0 != 0 }, "a block that fails its CRC is silent")
    } catch { expect(false, "damaged files: \(error)") }
    expect((try? WavPackSource(path: file("empty.wv", Data()))) == nil)
    expect((try? WavPackSource(path: file("noise.wv", Data((0..<4000).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ 17) })))) == nil)
    // every single-byte corruption of a small file must end in an error or in audio, never in a crash
    let small = vector(WavPackVectors.joint16)
    var buf = [Int32](repeating: 0, count: 2 * 48)
    for i in 0..<small.count {
        var d = small
        d[i] ^= 0xA5
        let path = file("fuzz.wv", d)
        guard let s = try? WavPackSource(path: path), s.info.channels == 2 else { continue }
        let n = buf.withUnsafeMutableBufferPointer { p in p.baseAddress.map { s.read(into: $0, frames: 48) } ?? 0 }
        expect(n <= 48)
    }
}

// MARK: - Opus

private func oggPage(_ packets: [[UInt8]], type: UInt8, granule: Int64, sequence: UInt32) -> Data {
    var lacing: [UInt8] = [], body: [UInt8] = []
    for p in packets {
        lacing += [UInt8](repeating: 255, count: p.count / 255) + [UInt8(p.count % 255)]
        body += p
    }
    func le(_ v: UInt64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> UInt64(8 * $0)) } }
    var page: [UInt8] = Array("OggS".utf8) + [0, type]
    page += le(UInt64(bitPattern: granule), 8)
    page += le(7, 4)                                     // stream serial number
    page += le(UInt64(sequence), 4)
    page += [0, 0, 0, 0, UInt8(lacing.count)]
    page += lacing
    page += body
    var crc: UInt32 = 0
    for byte in page { crc = (crc << 8) ^ OggPacketReader.crcTable[Int((crc >> 24) ^ UInt32(byte))] }
    page.replaceSubrange(22..<26, with: le(UInt64(crc), 4))
    return Data(page)
}

/// Five 20 ms packets of silence with 312 samples of pre-skip; the last page ends 100 samples early.
private func silentOpus(comments: [String], channels: UInt8 = 1) -> Data {
    let head: [UInt8] = Array("OpusHead".utf8) + [1, channels, 0x38, 0x01, 0x80, 0xBB, 0, 0, 0, 0, 0]
    func le32(_ n: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }
    var tags: [UInt8] = Array("OpusTags".utf8) + le32(4) + Array("test".utf8) + le32(comments.count)
    for c in comments { tags += le32(c.utf8.count) + Array(c.utf8) }
    let silence: [UInt8] = [0xF8, 0xFF, 0xFE]
    var out = oggPage([head], type: 2, granule: 0, sequence: 0)
    out.append(oggPage([tags], type: 0, granule: 0, sequence: 1))
    out.append(oggPage([silence, silence, silence], type: 0, granule: 2880, sequence: 2))
    out.append(oggPage([silence, silence], type: 4, granule: 4700, sequence: 3))
    return out
}

private func opusLengthsAndTrimming() {
    expect(OggOpusSource.duration([0xF8]) == 960 && OggOpusSource.duration([0x00]) == 480 && OggOpusSource.duration([0x1B, 2]) == 5760)
    expect(OggOpusSource.duration([0x61]) == 960 && OggOpusSource.duration([0x83, 3]) == 360)
    expect(OggOpusSource.duration([]) == nil && OggOpusSource.duration([0xFB]) == nil && OggOpusSource.duration([0xFB, 63]) == nil)
    do {
        let s = try OggOpusSource(path: file("silence.opus", silentOpus(comments: [])))
        expect(s.info.sampleRate == 48_000 && s.info.channels == 1 && !s.info.transparent && s.info.codec == "Opus (lossy)", "\(s.info)")
        expect(s.info.totalFrames == 4700 - 312, "pre-skip and the final granule trim the length: \(s.info.totalFrames)")
        let all = readAll(s)
        expect(all.count == 4388 && all.allSatisfy { abs(Int($0)) < 1 << 20 }, "silence decodes to silence: \(all.count)")
        s.seek(to: 4000)
        expect(readAll(s).count == 388, "a seek lands on the exact sample")
        s.seek(to: 0)
        expect(readAll(s).count == 4388, "and back to the start")
    } catch { expect(false, "opus: \(error)") }
}

private func opusDamage() {
    let good = silentOpus(comments: [])
    let cut = try? OggOpusSource(path: file("cut.opus", good.prefix(good.count - 5)))
    expect(cut?.info.totalFrames == 2880 - 312, "the whole pages of a cut file: \(cut?.info.totalFrames ?? -1)")
    expect((try? OggOpusSource(path: file("empty.opus", Data()))) == nil)
    expect((try? OggOpusSource(path: file("surround.opus", silentOpus(comments: [], channels: 6)))) == nil)
    for i in stride(from: 0, to: good.count, by: 3) {
        var d = good
        d[i] ^= 0xFF
        if let s = try? OggOpusSource(path: file("fuzz.opus", d)) { expect(readAll(s).count <= 4700) }
    }
}

// MARK: - Tags

private func opusComments() {
    let tags = OpusTags.parse(silentOpus(comments: ["TITLE=Night", "artist=A", "ARTIST=B"]))?.tags
    expect(tags?.first("TITLE") == "Night" && tags?.all("ARTIST") == ["A", "B"])
}

private func apeTags() {
    func le32(_ n: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }
    func item(_ key: String, _ value: [UInt8], flags: Int = 0) -> [UInt8] { le32(value.count) + le32(flags) + Array(key.utf8) + [0] + value }
    let artists: [UInt8] = Array("A".utf8) + [0] + Array("B".utf8)
    let cover: [UInt8] = Array("f.jpg".utf8) + [0, 0xFF, 0xD8, 0xFF, 0xE0]
    var items: [UInt8] = item("Title", Array("Night".utf8))
    items += item("Artist", artists)
    items += item("Track", Array("3/12".utf8))
    items += item("Cover Art (Front)", cover, flags: 2)
    var footer: [UInt8] = Array("APETAGEX".utf8)
    for v in [2000, items.count + 32, 4, 0] { footer += le32(v) }
    footer += [UInt8](repeating: 0, count: 8)
    let audio = [UInt8](repeating: 1, count: 40)
    for trailer in [[UInt8](), Array("TAG".utf8) + [UInt8](repeating: 0, count: 125)] {
        let t = APETags.parse(Data(audio + items + footer + trailer))
        expect(t?.tags.first("TITLE") == "Night" && t?.tags.all("ARTIST") == ["A", "B"] && t?.tags.first("TRACK") == "3/12", "APEv2 text items")
        expect(t?.bestPicture?.mime == "image/jpeg" && t?.bestPicture?.data.count == 4, "APEv2 cover")
    }
    expect(APETags.parse(Data(audio)) == nil && APETags.parse(Data(footer)) == nil && APETags.parse(Data()) == nil)
}

func formatDecoderTests() -> [(String, TestFn)] {
    [("formats.wavpackLossless", wavPackLosslessModes), ("formats.wavpackWide", wavPackWideSamples), ("formats.wavpackHybrid", wavPackHybrid),
     ("formats.wavpackSeek", wavPackSeek), ("formats.wavpackDamage", wavPackDamage), ("formats.opusTrim", opusLengthsAndTrimming),
     ("formats.opusDamage", opusDamage), ("formats.opusTags", opusComments), ("formats.apeTags", apeTags)]
}

private enum WavPackVectors {
    static let mono16 =
        ["d3Zwaw4BAAAQBAAAYAAAAAAAAABAAAAABRiABBmE0/9CBEomTUhHVlcAQwQAAAAAAAAAAAQXAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAUDAAAAAAAAClT+//3fvf///V+z",
        "///935////1fhf///e+X///+18b/f/9b8P+//yL6/+9fsP///pb+p0ZAAAAAAAD4//c32/+/f/n8//uX4dH/v78M/v/92/H/v9/I/38v6//f37L+//3y/C/9//uF7f/fL6gf9//vC+j/3+v7X/P/7231/7H/T+//",
        "3/9Cyfz/+/b9/987yf+/l8q/fh/eA/df/8/Nn7rD+ZfkND/7/v93dnBrfgAAABAEAAAAAAAAQAAAACAAAAAFGIAE2RrmgUIBVwBDAQAABAIAAAAABQMABwAIAAkKJ///3vT/v982/3/9/79fK5/5/+9XyO/6//dO",
        "/b/f/9/3/1+dL/3/b+++s//I/7M6y//b/drd9//yfpou8x//j8NZ/Mj/Ct2KC/4P4Zb7/w=="].joined()
    static let joint16 =
        ["d3Zwa6YBAAAQBAAAMAAAAAAAAAAwAAAAMRiABLFcZcICA1ZJQkNEVwMGAAADAAAAAQEAAAL+BBYAAAAAAAAAAAABUgMAApYDlgLPAwADAASWAgADAADV+1IDAAClB6UGGPlSBQUGAAAAAAAAAAAAAAAACp1uAQCY",
        "/3//V/D/f/87/v/f/437/9//gv3/93/n/v/33+D/f/8X7v9/v/r/3/+q+v/vr+f/3/+m/v/vv5j+//0v6v///qvv/9//WvT/33/T+f/3vxT///e/Mvn/938n5P/fv4b///2v3/3x/9//Js3/v7/A/v/9V/P///7r",
        "0f9//8L//+9f6v///evp/7/fv////p32D////fX4/+8X3P+/v5T///tbyv+/v6z+//tb3f+/f2Px/y/5/+9fyPz/+6L7//cXuP//fhP+//uF9P/fZf//+6X0L/j/9z39/+91+P/31f7/37e7/39/xez4//++pP//",
        "+/L+/2////81/v+78G/w/+8q/f+X7//ft4L/j/f/36vPn+r/r+//v+b/83qh/9f0P7f/f5eq/7j//1x9PP+Z/e/+F+ws/g=="].joined()
    static let stereo24 =
        ["d3Zwa54CAAAQBAAAKAAAAAAAAAAoAAAAAhiABCc+CDUCAUdXAwIAAAAABAgAAAAAAAAAAAAAAAAAAAAABQYAAAAAAAAAAAAAAACKLAEA/v/9//97H6H///f//++Zg/7/3///v8IL+f9/////ziDk///9///La1z/",
        "//f//6/LcP3/3///v6tG8P9/////igzB///9//+NOqP///v//+tYRv//9///l0T2/f/v///vGOz7/9///19rA+X/v///vxYF6v9///+/55rX/3///7++mdf/f///vyKR8v9///+/+o/S/3///99y1/T/3///F8E1",
        "/f/3/39D+f//v///G79////9/2oy/v/9/7K0/P/7/78z1u3/3///NbYu///+/1/UYe3/3///a0Ks/f/7//8et6D+//3/f1NcQP///v+/Rymi/3///9/PFMn/v///b5VZ8v/f//+XwSz0/9///ysMUv7/+/9/B0Ha",
        "///+/+/BFf//7///RluB///+f51p/v/7/+0k/v/v/39ddcv/v///vdbl/v/9/991g9z/v///63BQ+f/3//+yIcD9//v/fxURaP7//f/f/Eb2/7////vdqP3/9/9f5xb+/+//v7it9f/f/7/s7e//3/+/AO7z/+//",
        "fzmgcP///v+3BWr2/+///5ZRQP7/+/+/VhTq///+/xuC3f//9//fCiz2/9//L6KV///9//ZZ7P+///9CJ/j+//3/VzvR+f/3/7/NAYD/f///Wx2g+P/3/9+HDPr/v///ImTS///9vw3p/P/7fycK+v/3/+/q5/P/",
        "7/9f2E/M/7///9Jdmv7/+//v2yX//7//v43E9P+//7+JxOX/v/+/2KDB/7//v9uAzv+//39TNXb+//3/y6qR9//v/2+ke/n/7/+Po7v9"].joined()
    static let false20 =
        ["d3ZwawwBAAAQBAAAIAAAAAAAAAAgAAAAApiARB+48YdCAVYAQwEAAAQCAAAAAAUDAAAAAAAACm7+//3/v3ca/v/3//+Kafj/3///O3Ph/3///6/9hP///f/fKIT+//v/v6UG/f/3/3/lCfr/7///igjo/7///3sP",
        "4P///v+X+s////7/t0rm///9/1fVr////v/L4Of/v///2mT7/9//fwdR/P/v/79Fl///7/9f3f7+//v/d2+d///+/1Xu7P+//39JJvz/7/9fiIP9//f/13DP/3//f1Um/f/v/y81s////f+NLvr/f/9/W8H5/+//",
        "F4bl///+f7XQ+f/v/9eZrv///n/Xg/7/3//X8db/f/+frFL/"].joined()
    static let int32 =
        ["d3Zwa1YCAAAQBAAAIAAAAAAAAAAgAAAAExmABGB4n1xCAVcAAwEAAAQEAAAAAAAAAAAFBgAAAAAAAAAAAAAAAAkCCAAAAAro/v/9/997x////f//a4c2///3/3/tHf//9///rx3V/P/f//99afz/3///v9H48v9/",
        "///3bPH/f////1Y9yv///f/vMvH///7//xow5P///f8v+rD///7//0YmY////f8vwbD///7//z4B4v///f+vBEv///3//y2sK/7/+/9fvZX///v//zu7U/r/7/+/KGD///v//43w3f7/+/+vvWz///3//4ommP//",
        "/f+3mrL///7/f6Fz5P///f9XkcL/f///vxcUwv9///8+/P3/7///u8v1/f/3/6+n6P///v+/wNbj/3///05i/v/f//8XpVH6/+//39Rk///9/3+ZZ6H///7/Bnz7/+///z0GG////f8luPH/3///mxvm/P/3/7cZ",
        "zv9////vqWb2/9//397E/v/7/38jfHH///3/5Rfq/7///wvj3v3/9/+L4ej/v///y3M1/v/7/x1T/v/f//8NJAf+//v/PTL9/7///3uOBv//9/9LNOf/v///+9+A/v/v/1cUpP///v8X75f//+//K2bj/7///13n",
        "8/7/+/8y0fz/7/9/3YC2///+v5ry/v/7/9/Ch/z/f/9fm3T///3/V/Ws/f/3/6Z//v/v/z86w9YMIl8Eo6oAZSWKSq9v1JT5uR7eQwNoKI1NsnLXl/y8IeFGBmsrkFC1ddqa/78k5EkJbi6TU7h43Z0CwifnTAxx",
        "MZZWu3vg"].joined()
    static let float32 =
        ["d3Zwa54BAAAQBAAAIAAAAAAAAAAgAAAAgxiABLIL4MBCAVYAAwEAAAQEAAAAAAAAAAAFBgAAAAAAAAAAAAAAAAgCAACHAAqv8//v/98B5/+//3/nlP///v8Fb/7/+/83Svn/7//fxOb/v/9/+ZP///7/JWn+//v/",
        "NzP5/+//L5X5/9//30fy/7//vxTm/3//f6HI///+/zoX///9/10g/v/7/+3H/v/7/42+/v/7/y3G/v/7/828///7/yWT///7/yWM/v/7q/P/7+/F/7//Lxv//9//V3r+/+//W7z9//f/lRn///1/M6T///6/men/",
        "f/9v7/7/7//VWv///b/c2v9//++g+//v//3M///7f6uq///+X17q/7//tw/8//f/RqD///3f7P7/3/9dnP///V+t9f/f/813///932f1/9+Xzf+/75b/f/8XRv//7/9CwP///S9u+v/vfz3N/3//W5f+//tfL/v/",
        "3//m9P///a8J+//vfw2+///+aw////2XS/z/99+m+//ff2vl/3//TQH///3Xov7/998F7f+/f/vw/79/Zt8="].joined()
    static let six =
        ["d3Zwa/wAAAAQBAAAGAAAAAAAAAAYAAAAAQiABKos2kRCAVcAAwEAAAQEAAAAAAAAAAAFBgAAAAAAAAAAAAAAAAph/v/931n///1X6f/f//X0/99/vf7//d89///9L4D/f/9Xyf9///vi/9//Bvj/77+x/v/9V/v/",
        "v/9e+f/339b///53gP9//zr+//vvcv///h7///3X+T/+//tX5v+/38j/v7+e///+Hvn/94v9//fvMH/+/+9f6f7/fW3///5a///3+/b/79f0/99feP7/7v+/v6r//7vG/7+v/f+/X2j/J////TL7/3eZ/39fr///",
        "vh7/8f//fuX+/4z/f9f4/+/d0P53dnBrlAAAABAEAAAYAAAAAAAAABgAAAAFAIAEgTblkkIBVwBDAQAABAIAAAAABQMAAAAAAAAKMv7//a/D/3//zf//99/r/3//Nf3/9/f9/++b///9Qv///qr8//s3yv+/f7f9",
        "//uX1P+/f9n+//tX8f9/f0v//3vb/3+9/3+/wv7//b77//fb+f/fF/Dg/7+37//fb2j//z5q//93dnBrlAAAABAEAAAYAAAAAAAAABgAAAAFAIAECglxpUIBVwBDAQAABAIAAAAABQMAAAAAAAAKMv7//V84/v/9",
        "30H+//1fUv7//V9K///978j///7r9//ff6H///u37P+/v97/f1/y/989//9+Of///uL7//dvMv///vb+//fb///fm/0/8v/vy/b/7zfL/7/fsP9//t/3/+9J+f93dnBr/AAAABAEAAAYAAAAAAAAABgAAAABEIAE",
        "yaqup0IBVwADAQAABAQAAAAAAAAAAAUGAAAAAAAAAAAAAAAACmH+//3X4P/f/0r9//ffjP9//+vz/99/d/7//e/G/3//Vfv/99/1/3//ffD/71/J/3//pfX/7y/z/99/w/z/+f/vvzX+//3O/v/9d5v/f391/v/9",
        "V8H/f/8q+f/3b7L///619P/v79D/f/+C9//v9f///bvt/7+X+//3l/3/v1+c/39f+v+/v0o++f/3F+L/vy/N/79fwv9/v+r+/y3///c38P9v/f/7Dv//+y78R////U73/y/m/98r+v/vK3Hw/79P6g=="].joined()
    static let hybrid =
        ["d3Zwa3ABAAAQBAAAQAAAAAAAAABAAAAAGR6ABLWAbtBCAVcAAwEAAAQEAAAAAAAAAAAFBgAKAAoACgAKAAoACgYG0AdsBwADAAMDAAMACpT//35n/v/3LzH+//u+/P/3N9///777/v/7+/b//75h///9Pej/v9f+",
        "/7/ft///e/n///eb1v9/d/T/3++w//+t7f+/r+///zX+/+8r8/8/zv9/74f/X/H/v5fF/zP7/2+z//P//4f0P5//l/VP/n+Z/wx///91/BJ+097Y9zj5r9Hj8K145F33P+tuvX9kzr5/tN1//9L7GvyPhIP+f1/8",
        "/1spWvr/V8+1cPT9k+xt/Dn13HrwPbbP5Hd0/g9kwXfvVXBrX9du7G+X4/117f/fnabw//81q7Eu65f2Mj2ut/X1tL2DtqOzqDMvCl1+kevOr2L//1ZWM97vH3bz847czG3X3FRv0XJq6c2l5Y9//v9JYu939QNj",
        "Gq+I1R8rqz8Bqrv4VPtC9g=="].joined()
    static let hybridOut =
        ["SPTX91z06/d+9A34rvQ9+Oz0e/g49cf4kvUh+fr1iflw9v/59PaD+ob3Ffsm+LX71Phj/JD5H/1a+un9MvvB/hj8p/8M/ZsADv6dAR7/rQI8AMsDaAH3BKICMQbqA3kHQAXPCKQGMwoWCKULlgm09SQLQvdP9d74",
        "+faI+rH4QPx3+gb+S/za/y3+vAEdAKwDGwKqBScEtgdABtAJaQiI9KAKvfZx9QH5xPdT+yT6s/2R/CEADf+dApgBJwUwBL8H1gZlCooJqPXa9Gr4q/c6+4n6GP51/QQBbwD+A3cDBgeNBhwKsQnP9XH1Afmx+EH8",
        "APyP/1z/6wLGAlUGPQbNCQ=="].joined()
}
