import Foundation

// M3U / M3U8 playlists. Reading and writing are pure functions; the panels and buttons are in SmartPlaylistViews.swift.

/// Text files written by other programs (playlists, CUE sheets) arrive in more than one encoding.
enum TextFile {
    static let maxBytes = 8 << 20

    /// UTF-8 with or without a byte order mark, UTF-16 when marked, otherwise Latin-1 (which accepts any bytes).
    static func decode(_ data: Data) -> String {
        var text: String?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { text = String(data: data, encoding: .utf16) }
        if text == nil { text = String(data: data, encoding: .utf8) }
        if text == nil { text = String(data: data, encoding: .isoLatin1) }
        var out = text ?? ""
        if out.unicodeScalars.first == "\u{FEFF}" { out.unicodeScalars.removeFirst() }
        return out
    }

    /// The text of a file, refusing anything too large to be a playlist or a CUE sheet.
    static func read(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw AureonError.message("\(url.lastPathComponent) is too large") }
        return decode(data)
    }
}

enum PlaylistFiles {
    static let maxEntries = 20_000

    struct Entry: Equatable {
        /// The line as written: a path or an address.
        var location: String
        var title: String?
        var seconds: Double?
    }

    struct Match: Equatable {
        /// Library paths in playlist order, each once.
        var paths: [String] = []
        var missing = 0
        var repeated = 0
    }

    static func parse(_ text: String) -> [Entry] {
        var out: [Entry] = []
        var title: String?, seconds: Double?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                guard line.uppercased().hasPrefix("#EXTINF:") else { continue }
                let rest = line.dropFirst(8)
                let number = rest.prefix { $0 != "," && $0 != " " }
                seconds = Double(number).flatMap { $0 >= 0 && $0.isFinite ? $0 : nil }
                title = rest.firstIndex(of: ",").map { String(rest[rest.index(after: $0)...]).trimmingCharacters(in: .whitespaces) }
                continue
            }
            out.append(Entry(location: line, title: title, seconds: seconds))
            title = nil; seconds = nil
            if out.count >= maxEntries { break }
        }
        return out
    }

    /// "." and ".." worked out by hand: `standardizingPath` also drops "/private", which the library keeps.
    static func normalise(_ path: String) -> String {
        var parts: [Substring] = []
        for p in path.split(separator: "/") {
            if p == "." { continue }
            if p == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(p)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// The paths a playlist line can mean, most literal first. `folder` is where the playlist file lives.
    static func candidates(_ location: String, folder: String) -> [String] {
        if location.lowercased().hasPrefix("file://") {
            var rest = String(location.dropFirst(7))
            if rest.lowercased().hasPrefix("localhost/") { rest = String(rest.dropFirst(9)) }
            return [normalise(rest.removingPercentEncoding ?? rest)]
        }
        if location.contains("://") { return [location] }                 // cloud and server tracks are stored as written
        var written = [location]
        if location.contains("\\") { written.append(location.replacingOccurrences(of: "\\", with: "/")) }
        return written.map { normalise($0.hasPrefix("/") ? $0 : folder + "/" + $0) }
    }

    /// Finds each line in the library. `lookup` returns the stored paths among those asked for.
    static func match(_ entries: [Entry], folder: String, lookup: ([String]) -> [String]) -> Match {
        let wanted: [[String]] = entries.map { e in
            var list: [String] = []
            for c in candidates(e.location, folder: folder) {
                // the library may hold either Unicode form of an accented name, or the resolved spelling of a linked folder
                list += [c, c.precomposedStringWithCanonicalMapping, c.decomposedStringWithCanonicalMapping]
                if c.hasPrefix("/") { list.append(realPath(URL(fileURLWithPath: c)).path) }
            }
            return list
        }
        let all = wanted.flatMap { $0 }
        var found: [String: String] = [:]                                   // Swift compares these by canonical equivalence
        var i = 0
        while i < all.count {
            let chunk = Array(all[i..<min(i + 400, all.count)]); i += 400
            for p in lookup(chunk) { found[p] = p }
        }
        var out = Match()
        var seen = Set<String>()
        for list in wanted {
            guard let path = list.lazy.compactMap({ found[$0] }).first else { out.missing += 1; continue }
            if seen.insert(path).inserted { out.paths.append(path) } else { out.repeated += 1 }
        }
        return out
    }

    /// What the person is told after an import.
    static func summary(added: Int, missing: Int, repeated: Int) -> String {
        var parts = ["Added \(added) song\(added == 1 ? "" : "s")."]
        if missing > 0 { parts.append("\(missing) \(missing == 1 ? "was" : "were") not found in your library.") }
        if repeated > 0 { parts.append("\(repeated) repeated entr\(repeated == 1 ? "y was" : "ies were") added only once.") }
        return parts.joined(separator: " ")
    }

    /// `path` as seen from `folder`. Addresses (`cloud://…`) stay as they are.
    static func relative(_ path: String, to folder: String) -> String {
        guard path.hasPrefix("/") else { return path }
        let a = path.split(separator: "/"), b = folder.split(separator: "/")
        var same = 0
        while same < b.count, same < a.count - 1, a[same] == b[same] { same += 1 }
        let out = (Array(repeating: "..", count: b.count - same) + a[same...].map(String.init)).joined(separator: "/")
        return out.hasPrefix("#") ? "./" + out : out                          // a leading # would read as a comment
    }

    /// An M3U8 file. `folder` non-nil writes paths relative to it.
    static func write(_ tracks: [TrackDTO], relativeTo folder: String?) -> String {
        var lines = ["#EXTM3U"]
        for t in tracks {
            let artist = t.artistLine
            let label = (artist.isEmpty ? t.title : artist + " - " + t.title).split(whereSeparator: \.isNewline).joined(separator: " ")
            let seconds = t.duration.isFinite && t.duration > 0 ? Int(min(t.duration, 1e9).rounded()) : -1
            lines.append("#EXTINF:\(seconds),\(label)")
            lines.append(folder.map { relative(t.path, to: $0) } ?? t.path)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
