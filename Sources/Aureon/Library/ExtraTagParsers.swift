import Foundation

// Tags of the formats decoded in the app: APEv2 (WavPack, Monkey's Audio) and the comment packet of Ogg Opus.
// Both fill the same structures as the parsers in TagParsers.swift.

/// APEv2, found by its footer at the end of the file (before an ID3v1 tag, if there is one).
enum APETags {
    static func read(path: String) -> FileTags? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
        return parse(d)
    }

    static func parse(_ d: Data) -> FileTags? {
        var end = d.count
        if end >= 128, d.subdata(in: (d.startIndex + end - 128)..<(d.startIndex + end - 125)) == Data("TAG".utf8) { end -= 128 }
        guard end >= 32 else { return nil }
        let footer = [UInt8](d.subdata(in: (d.startIndex + end - 32)..<(d.startIndex + end)))
        guard footer.starts(with: Array("APETAGEX".utf8)) else { return nil }
        func u32(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24 }
        let size = u32(footer, 12), count = u32(footer, 16)       // size covers the items and the footer
        guard size >= 32, size <= end, size <= 64 << 20, count <= 4096 else { return nil }
        let items = [UInt8](d.subdata(in: (d.startIndex + end - size)..<(d.startIndex + end - 32)))

        var out = FileTags()
        var p = 0
        for _ in 0..<count {
            guard p + 8 <= items.count else { break }
            let length = u32(items, p), kind = (u32(items, p + 4) >> 1) & 3
            p += 8
            guard let zero = items[p...].firstIndex(of: 0) else { break }
            let key = String(decoding: items[p..<zero], as: UTF8.self)
            p = zero + 1
            guard length >= 0, length <= items.count - p else { break }
            let value = items[p..<(p + length)]
            p += length
            if kind == 0 {                                        // text; several values are separated by NUL
                for part in value.split(separator: 0) { out.tags.add(key, String(decoding: part, as: UTF8.self)) }
            } else if kind == 1, key.lowercased().hasPrefix("cover art"), let z = value.firstIndex(of: 0) {
                let picture = Data(value[(z + 1)...])             // a file name comes first
                if !picture.isEmpty { out.pictures.append(EmbeddedPicture(data: picture, mime: EmbeddedPicture.sniffMime(picture), type: key.lowercased().contains("back") ? 4 : 3)) }
            }
        }
        return out
    }
}

/// The OpusTags packet: Vorbis comments.
enum OpusTags {
    static func read(path: String) -> FileTags? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
        return parse(d)
    }

    static func parse(_ d: Data) -> FileTags? {
        var reader = OggPacketReader(data: d)
        guard reader.next() != nil, let packet = reader.next() else { return nil }
        guard packet.more.reduce(packet.first.count, { $0 + $1.count }) <= 64 << 20 else { return nil }
        let bytes = packet.bytes(in: d)
        guard bytes.count > 8, bytes.prefix(8) == Data("OpusTags".utf8) else { return nil }
        return VorbisTags.parseCommentsWithPictures(Data(bytes.dropFirst(8)))
    }
}
