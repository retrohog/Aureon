import Foundation

// CUE sheets: one album file described as separate tracks. Times are counted in sectors of 1/75 s, as the sheet writes them.

struct CueTrack: Equatable, Identifiable, Sendable {
    var number: Int
    var title: String?
    var performer: String?
    /// The audio file holding INDEX 01, as the sheet names it.
    var file: String
    /// Start of the gap before the track, when it is in the same file.
    var index00: Int?
    var index01: Int
    var id: Int { number }
}

struct CueSheet: Equatable, Sendable {
    var title: String?
    var performer: String?
    var date: String?
    var genre: String?
    var tracks: [CueTrack] = []

    static let sectorsPerSecond = 75

    static func seconds(_ sector: Int) -> Double { Double(sector) / Double(sectorsPerSecond) }

    /// The sample frame at which a sector starts (588 frames per sector at 44.1 kHz).
    static func frame(_ sector: Int, rate: Double) -> Int64 { Int64((Double(sector) * rate / Double(sectorsPerSecond)).rounded()) }

    /// "mm:ss:ff" in sectors. Minutes may run past 99 for long albums.
    static func sector(_ s: Substring) -> Int? {
        let p = s.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard p.count == 3, let m = p[0], let sec = p[1], let f = p[2], (0..<10_000).contains(m), (0..<60).contains(sec), (0..<75).contains(f) else { return nil }
        return (m * 60 + sec) * sectorsPerSecond + f
    }

    /// Where the track stops: the next track's INDEX 01 in the same file (the gap plays at the end of this one), nil for "to the end of the file".
    func end(of index: Int) -> Int? {
        guard tracks.indices.contains(index), tracks.indices.contains(index + 1), tracks[index + 1].file == tracks[index].file else { return nil }
        return tracks[index + 1].index01
    }

    private static func unquoted(_ s: String) -> String {
        guard s.hasPrefix("\""), let last = s.lastIndex(of: "\""), last > s.startIndex else { return s.replacingOccurrences(of: "\"", with: "") }
        return String(s[s.index(after: s.startIndex)..<last])
    }

    /// The name in `FILE "name" WAVE`.
    private static func fileName(_ s: String) -> String {
        if s.hasPrefix("\"") { return unquoted(s) }
        guard let space = s.lastIndex(of: " ") else { return s }
        return String(s[..<space]).trimmingCharacters(in: .whitespaces)
    }

    static func parse(_ text: String) throws -> CueSheet {
        var sheet = CueSheet()
        var file: String?
        var open: (number: Int, title: String?, performer: String?, index00: (file: String, sector: Int)?)?
        var sawTrack = false

        func split(_ s: String) -> (String, String) {
            guard let space = s.firstIndex(where: { $0.isWhitespace }) else { return (s.uppercased(), "") }
            return (s[..<space].uppercased(), s[space...].trimmingCharacters(in: .whitespaces))
        }

        for raw in text.split(whereSeparator: \.isNewline) {
            let (key, rest) = split(raw.trimmingCharacters(in: .whitespaces))
            switch key {
            case "FILE":
                let name = fileName(rest)
                guard !name.isEmpty else { throw AureonError.message("The CUE sheet has a FILE line with no name") }
                file = name
            case "TRACK":
                sawTrack = true
                let words = rest.split(whereSeparator: { $0.isWhitespace })
                if words.count >= 2, words[1].uppercased() == "AUDIO", let n = Int(words[0]), (1...999).contains(n) { open = (n, nil, nil, nil) }
                else { open = nil }                                           // data tracks are left out
            case "TITLE":
                if open != nil { open?.title = unquoted(rest) } else if !sawTrack { sheet.title = unquoted(rest) }
            case "PERFORMER":
                if open != nil { open?.performer = unquoted(rest) } else if !sawTrack { sheet.performer = unquoted(rest) }
            case "REM":
                let (field, value) = split(rest)
                if !sawTrack, field == "DATE" { sheet.date = unquoted(value) }
                if !sawTrack, field == "GENRE" { sheet.genre = unquoted(value) }
            case "INDEX":
                guard let t = open else { continue }
                let words = rest.split(whereSeparator: { $0.isWhitespace })
                guard words.count >= 2, let n = Int(words[0]) else { continue }
                guard n == 0 || n == 1 else { continue }
                guard let at = sector(words[1]) else { throw AureonError.message("Track \(t.number) has a time that cannot be read: \(words[1])") }
                guard let file else { throw AureonError.message("The CUE sheet lists a track before naming its audio file") }
                if n == 0 { open?.index00 = (file, at); continue }
                if let last = sheet.tracks.last, last.file == file, at <= last.index01 { throw AureonError.message("Track \(t.number) starts before the one ahead of it") }
                if sheet.tracks.contains(where: { $0.number == t.number }) { throw AureonError.message("Track \(t.number) is listed twice") }
                let gap = t.index00.flatMap { $0.file == file && $0.sector <= at ? $0.sector : nil }
                sheet.tracks.append(CueTrack(number: t.number, title: t.title, performer: t.performer, file: file, index00: gap, index01: at))
                open = (t.number, t.title, t.performer, nil)               // TITLE and PERFORMER may also follow INDEX 01
            default: break
            }
            if key == "TITLE" || key == "PERFORMER", let t = open, let i = sheet.tracks.firstIndex(where: { $0.number == t.number }) {
                sheet.tracks[i].title = t.title; sheet.tracks[i].performer = t.performer
            }
        }
        guard !sheet.tracks.isEmpty else { throw AureonError.message("No audio tracks were found in this CUE sheet") }
        return sheet
    }

    /// The audio file a sheet names, looked for beside the sheet. A sheet often says .wav for a file since packed as FLAC.
    static func audioFile(named name: String, beside cue: URL, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL? {
        let folder = cue.deletingLastPathComponent()
        let plain = name.replacingOccurrences(of: "\\", with: "/")
        let leaf = (plain as NSString).lastPathComponent
        let stem = (leaf as NSString).deletingPathExtension
        var tries = [plain.hasPrefix("/") ? URL(fileURLWithPath: plain) : folder.appendingPathComponent(plain), folder.appendingPathComponent(leaf)]
        for ext in ["flac", "wav", "m4a", "mp3", "aac", "aif", "aiff", "caf", "alac", "dsf", "dff"] { tries.append(folder.appendingPathComponent(stem + "." + ext)) }
        let playable: Set<String> = ["flac", "wav", "m4a", "mp3", "aac", "aif", "aiff", "caf", "alac", "dsf", "dff"]
        return tries.first { playable.contains($0.pathExtension.lowercased()) && exists($0.path) }
    }
}

/// A stretch of another source, presented as a whole track: frame 0 is `start`, and it ends at `end` (or with the file).
final class CueRangeSource: FrameSource {
    private let base: FrameSource
    private let start: Int64
    private var position: Int64 = 0
    let info: StreamInfo

    init(_ base: FrameSource, start: Int64, end: Int64? = nil) {
        self.base = base
        let total = max(0, base.info.totalFrames)
        let from = max(0, min(start, total))
        let to = max(from, min(end ?? total, total))
        self.start = from
        var i = base.info; i.totalFrames = to - from
        info = i
        base.seek(to: from)
    }

    func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
        let left = Int(max(0, info.totalFrames - position))
        let want = max(0, min(frames, left))
        guard want > 0 else { return 0 }
        let n = base.read(into: buf, frames: want)
        position += Int64(n)
        return n
    }

    func seek(to frame: Int64) {
        position = max(0, min(frame, info.totalFrames))
        base.seek(to: start + position)
    }
}
