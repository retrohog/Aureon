import Foundation

// Playlists brought over from other services: read what they let people export, then find each song in the library.

struct ImportedSong: Equatable {
    var title: String
    var artist = ""
    var album = ""
    var seconds: Double? = nil
    var isrc: String? = nil
}

struct ImportedPlaylist: Equatable {
    var name: String
    var songs: [ImportedSong]
}

struct ImportResult {
    enum Status { case exact, likely, otherVersion, missing }
    struct Line { var song: ImportedSong; var status: Status; var path: String? }

    var name: String
    /// One per imported song, in the playlist's order.
    var lines: [Line]

    /// What goes into the new playlist: in order, each file once.
    var paths: [String] { var seen = Set<String>(); return lines.compactMap(\.path).filter { seen.insert($0).inserted } }
    var missing: [ImportedSong] { lines.filter { $0.status == .missing }.map(\.song) }
    func count(_ s: Status) -> Int { lines.reduce(0) { $0 + ($1.status == s ? 1 : 0) } }

    var summary: String {
        let gone = count(.missing), other = count(.otherVersion)
        var out = "Found \(lines.count - gone) of \(lines.count) song\(lines.count == 1 ? "" : "s"): \(count(.exact)) exact, \(count(.likely)) likely, \(other) different version\(other == 1 ? "" : "s")."
        if gone > 0 { out += " \(gone) \(gone == 1 ? "is" : "are") missing." }
        return out
    }

    var missingCSV: String {
        func cell(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return (["Title,Artist,Album,ISRC"] + missing.map { [$0.title, $0.artist, $0.album, $0.isrc ?? ""].map(cell).joined(separator: ",") }).joined(separator: "\n") + "\n"
    }
}

enum PlaylistImport {
    /// A whole iTunes library file is far larger than any single playlist.
    static let maxBytes = 256 << 20

    static func read(_ url: URL) throws -> [ImportedPlaylist] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw AureonError.message("\(url.lastPathComponent) is too large") }
        return try read(data, name: url.deletingPathExtension().lastPathComponent)
    }

    /// The format is told by the content. `name` is used when the file does not name its playlist. Pasted text comes in the same way.
    static func read(_ data: Data, name: String) throws -> [ImportedPlaylist] {
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) { throw AureonError.message("This is a zip file. Unzip it and choose the files inside.") }
        if data.starts(with: Array("bplist".utf8)) { return library(data, name: name) }
        let text = TextFile.decode(data)
        let start = text.drop { $0.isWhitespace }
        var out: [ImportedPlaylist]
        if start.hasPrefix("<") { out = library(data, name: name) }
        else if let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) { out = spotify(json as? [String: Any] ?? [:]) }     // other JSON holds no playlists
        else if start.hasPrefix("#EXTM3U") || isPathList(text) { out = [ImportedPlaylist(name: name, songs: m3u(text))] }
        else if let t = table(text, name: name) { out = t }
        else { out = [ImportedPlaylist(name: name, songs: plain(text))] }
        out.removeAll { $0.songs.isEmpty }
        if out.isEmpty { throw AureonError.message("No songs were found in this file") }
        return out
    }

    // MARK: Spotify's "Download your data"

    private static func spotify(_ json: [String: Any]) -> [ImportedPlaylist] {
        func text(_ d: [String: Any]?, _ k: String) -> String { d?[k] as? String ?? "" }
        var out: [ImportedPlaylist] = []
        for p in json["playlists"] as? [[String: Any]] ?? [] {
            let songs = (p["items"] as? [[String: Any]] ?? []).compactMap { item -> ImportedSong? in
                if let t = item["track"] as? [String: Any] { return ImportedSong(title: text(t, "trackName"), artist: text(t, "artistName"), album: text(t, "albumName")) }
                // files the person added themselves: spotify:local:artist:album:title:seconds
                let parts = text(item["localTrack"] as? [String: Any], "uri").split(separator: ":", omittingEmptySubsequences: false).map { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String($0) }
                return parts.count == 6 ? ImportedSong(title: parts[4], artist: parts[2], album: parts[3], seconds: Double(parts[5])) : nil
            }
            out.append(ImportedPlaylist(name: text(p, "name").isEmpty ? "Playlist" : text(p, "name"), songs: songs.filter { !$0.title.isEmpty }))
        }
        let liked = (json["tracks"] as? [[String: Any]] ?? []).map { ImportedSong(title: text($0, "track"), artist: text($0, "artist"), album: text($0, "album")) }.filter { !$0.title.isEmpty }
        if !liked.isEmpty { out.append(ImportedPlaylist(name: "Liked Songs", songs: liked)) }
        return out
    }

    // MARK: Apple Music and iTunes XML

    private static func library(_ data: Data, name: String) -> [ImportedPlaylist] {
        guard let root = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let tracks = root["Tracks"] as? [String: Any] else { return [] }
        func song(_ id: String) -> ImportedSong? {
            guard let t = tracks[id] as? [String: Any], let title = t["Name"] as? String else { return nil }
            return ImportedSong(title: title, artist: t["Artist"] as? String ?? t["Album Artist"] as? String ?? "", album: t["Album"] as? String ?? "",
                                seconds: (t["Total Time"] as? NSNumber).map { $0.doubleValue / 1000 })
        }
        guard let lists = root["Playlists"] as? [[String: Any]] else {
            return [ImportedPlaylist(name: name, songs: tracks.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }.compactMap(song))]
        }
        // "Library", "Music", "Downloaded" and folders are the program's own lists, not ones the person made
        return lists.filter { p in ["Master", "Distinguished Kind", "Folder"].allSatisfy { p[$0] == nil } }.map { p in
            let ids = (p["Playlist Items"] as? [[String: Any]] ?? []).compactMap { ($0["Track ID"] as? NSNumber).map { String($0.intValue) } }
            return ImportedPlaylist(name: p["Name"] as? String ?? name, songs: ids.compactMap(song))
        }
    }

    // MARK: CSV, semicolon and tab separated tables

    private static func rows(_ text: String, separator: Unicode.Scalar) -> [[String]] {
        var out: [[String]] = [], row: [String] = [], cell = String.UnicodeScalarView(), quoted = false
        let s = text.unicodeScalars
        var i = s.startIndex
        func endCell() { row.append(String(cell).trimmingCharacters(in: .whitespaces)); cell = .init() }
        func endRow() { endCell(); if row.contains(where: { !$0.isEmpty }) { out.append(row) }; row = [] }
        while i < s.endIndex {
            let c = s[i]; i = s.index(after: i)
            if quoted {
                if c != "\"" { cell.append(c) }
                else if i < s.endIndex, s[i] == "\"" { cell.append(c); i = s.index(after: i) }
                else { quoted = false }
            } else if c == "\"", cell.isEmpty { quoted = true }           // a quote inside a bare cell is part of the title
            else if c == separator { endCell() }
            else if c == "\n" || c == "\r" { endRow() }
            else { cell.append(c) }
        }
        endRow()
        return out
    }

    /// nil when the first line is not a header naming a title and an artist column.
    private static func table(_ text: String, name: String) -> [ImportedPlaylist]? {
        var body = Substring(text)
        if body.lowercased().hasPrefix("sep=") { body = body.drop { !$0.isNewline }.dropFirst() }
        let head = String(body.prefix { !$0.isNewline })
        for sep in ["\t", ",", ";"] as [Unicode.Scalar] {
            guard let header = rows(head, separator: sep).first, header.count > 1 else { continue }
            let names = header.map { String($0.lowercased().filter { $0.isLetter || $0.isNumber }) }
            func column(_ wanted: [String]) -> Int? { wanted.lazy.compactMap { names.firstIndex(of: $0) }.first }
            guard let title = column(["trackname", "title", "tracktitle", "songname", "song", "name"]),
                  let artist = column(["artistnames", "artistname", "artist", "artists"]) else { continue }
            let album = column(["albumname", "album"]), list = column(["playlistname", "playlist"]), isrc = column(["isrc"])
            let millis = column(["durationms", "trackdurationms"]), length = column(["duration", "time", "length"])
            var order: [String] = [], songs: [String: [ImportedSong]] = [:]
            for r in rows(String(body), separator: sep).dropFirst() {
                func at(_ i: Int?) -> String { i.map { $0 < r.count ? r[$0] : "" } ?? "" }
                guard !at(title).isEmpty else { continue }
                var seconds = Double(at(millis)).map { $0 / 1000 }
                if seconds == nil {
                    let parts = at(length).split(separator: ":").map { Double($0) }
                    if !parts.isEmpty, !parts.contains(nil) { seconds = parts.reduce(0) { $0 * 60 + $1! } }
                    if let s = seconds, s > 36_000 { seconds = s / 1000 }
                }
                let key = at(list).isEmpty ? name : at(list)
                if songs[key] == nil { order.append(key) }
                songs[key, default: []].append(ImportedSong(title: at(title), artist: at(artist), album: at(album), seconds: seconds, isrc: at(isrc).isEmpty ? nil : at(isrc)))
            }
            return order.map { ImportedPlaylist(name: $0, songs: songs[$0]!) }
        }
        return nil
    }

    // MARK: M3U and pasted text

    private static let audio: Set<String> = ["mp3", "flac", "m4a", "aac", "wav", "aiff", "aif", "ogg", "opus", "wma", "dsf", "dff", "ape", "wv"]

    private static func isPathList(_ text: String) -> Bool {
        let first = text.prefix(4000).split(whereSeparator: \.isNewline).prefix(5).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.hasPrefix("#") }
        return !first.isEmpty && first.allSatisfy { audio.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    private static func m3u(_ text: String) -> [ImportedSong] {
        PlaylistFiles.parse(text).compactMap { e in
            var label = e.title ?? ""
            if label.isEmpty {
                var file = e.location.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
                if e.location.contains("://") { file = file.removingPercentEncoding ?? file }
                label = (file as NSString).deletingPathExtension
                label = String(label.drop { $0.isNumber }).trimmingCharacters(in: CharacterSet(charactersIn: " .-_")).isEmpty ? label
                    : label.replacingOccurrences(of: #"^\d{1,3}(\s*[.\-_]\s*|\s+(?=\D))"#, with: "", options: .regularExpression)
            }
            var song = split(label)
            song?.seconds = e.seconds.flatMap { $0 > 0 ? $0 : nil }
            return song
        }
    }

    private static func split(_ line: String) -> ImportedSong? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        guard let dash = t.range(of: #"\s[-–—]\s"#, options: .regularExpression) else { return ImportedSong(title: t) }
        return ImportedSong(title: String(t[dash.upperBound...]).trimmingCharacters(in: .whitespaces), artist: String(t[..<dash.lowerBound]))
    }

    private static func plain(_ text: String) -> [ImportedSong] {
        text.split(whereSeparator: \.isNewline).prefix(PlaylistFiles.maxEntries).compactMap {
            split(String($0).replacingOccurrences(of: #"^\s*\d{1,4}[.)]\s+"#, with: "", options: .regularExpression))
        }
    }

    // MARK: Comparing names

    private static func fold(_ s: String) -> String {
        // most names are plain ASCII, and lowercasing those is many times quicker than a full fold
        s.utf8.allSatisfy { $0 < 128 } ? s.lowercased() : s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
    }

    private static func words(_ s: String) -> [String] {
        var out: [String] = [], w = String.UnicodeScalarView()
        for c in fold(s).unicodeScalars {
            if c.isASCII ? (c >= "a" && c <= "z") || (c >= "0" && c <= "9") : CharacterSet.alphanumerics.contains(c) { w.append(c) }
            else if c == "'" || c == "\u{2019}" || c == "." { continue }          // don't = dont, R.E.M. = REM
            else {
                if !w.isEmpty { out.append(String(w)); w = .init() }
                if c == "&" { out.append("and") }
            }
        }
        if !w.isEmpty { out.append(String(w)) }
        return out
    }

    struct Title {
        var key: String                 // what the title is looked up by
        var core: String                // the same without any bracketed part
        var version: Set<String>        // what makes it a different recording; empty for the studio song
    }

    /// What a bracketed part or a " - " suffix says: a different recording, nothing that matters, or part of the name (nil).
    private static func versions(_ w: [String]) -> [String]? {
        guard let first = w.first else { return [] }
        if ["feat", "ft", "featuring", "with"].contains(first) { return [] }
        var out: [String] = []
        let all = Set(w)
        for v in ["live", "acoustic", "instrumental", "karaoke", "demo", "acapella", "cappella", "extended", "reprise", "orchestral", "cover", "edit", "sped", "slowed", "nightcore"] where all.contains(v) { out.append(v) }
        if all.contains("unplugged"), !out.contains("live") { out.append("live") }
        if all.contains("rerecorded") || all.contains("taylors") || (all.contains("re") && all.contains("recorded")) { out.append("rerecorded") }
        let noise = w.contains { $0.hasPrefix("remaster") } || !all.isDisjoint(with: ["deluxe", "expanded", "anniversary", "edition", "bonus", "mono", "stereo", "explicit", "soundtrack", "ost"])
            || first == "from" || ["single version", "album version", "original version", "original mix", "album mix", "single mix", "clean", "clean version"].contains(w.joined(separator: " "))
            || (w.count == 1 && first.count == 4 && Int(first) != nil)
        if !all.isDisjoint(with: ["remix", "rmx"]) || (all.contains("mix") && !noise) {
            out.append("remix " + w.filter { !$0.hasPrefix("remaster") && Int($0) == nil }.joined(separator: " "))
        }
        if !out.isEmpty || noise { return out }
        return all.contains("version") ? [w.joined(separator: " ")] : nil
    }

    static func title(_ s: String) -> Title {
        var main = "", parts: [String] = [], depth = 0, part = "", leading = 0
        for c in s {
            if c == "(" || c == "[" { if depth == 0 { part = ""; if main.allSatisfy(\.isWhitespace) { leading += 1 } }; depth += 1 }
            else if (c == ")" || c == "]"), depth > 0 { depth -= 1; if depth == 0 { parts.append(part) } }
            else if depth > 0 { part.append(c) }
            else { main.append(c) }
        }
        if depth > 0 { parts.append(part) }
        var version = Set<String>(), kept: [String] = []
        func take(_ text: String) {
            let w = words(text)
            if let v = versions(w) { version.formUnion(v) } else { kept += w }
        }
        var head = Substring(main), tails: [Substring] = []
        while let r = [" - ", " – ", " — "].compactMap({ head.range(of: $0, options: .backwards) }).max(by: { $0.lowerBound < $1.lowerBound }) {
            tails.append(head[r.upperBound...]); head = head[..<r.lowerBound]
        }
        var core = words(String(head))
        if let i = core.indices.dropFirst().first(where: { ["feat", "ft", "featuring"].contains(core[$0]) }) { core.removeSubrange(i...) }
        for t in tails.reversed() {
            let before = kept.count
            take(String(t))
            core += kept[before...]
        }
        for p in parts.prefix(leading) { take(p) }
        let before = kept                       // "(Don't Fear) The Reaper" is also written without the brackets
        kept = []
        for p in parts.dropFirst(leading) { take(p) }
        let key = (before + core + kept).joined()
        if key.isEmpty { let raw = fold(s).filter { !$0.isWhitespace }; return Title(key: raw, core: raw, version: []) }
        return Title(key: key, core: core.isEmpty ? key : core.joined(), version: version)
    }

    /// Every name in a credit, each reduced to letters and digits, so "A & B", "B, A" and "A feat. B" share names.
    static func artists(_ s: String) -> [String] {
        var out: [String] = [], name: [String] = []
        func end() {
            if name.first == "the", name.count > 1 { name.removeFirst() }
            if !name.isEmpty, name != ["various", "artists"] { out.append(name.joined()) }
            name = []
        }
        for piece in s.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "+" }) {
            for w in words(String(piece)) {
                if ["and", "feat", "ft", "featuring", "with", "x", "vs"].contains(w) { end() } else { name.append(w) }
            }
            end()
        }
        return out
    }

    /// A live album often leaves "live" out of its song titles.
    private static func liveAlbum(_ album: String) -> Bool {
        let w = " " + words(album).joined(separator: " ") + " "
        return [" live at ", " live in ", " live from ", " live on ", " unplugged "].contains { w.contains($0) } || album.lowercased().contains("(live") || album.lowercased().contains("[live")
    }

    static func searchText(_ song: ImportedSong) -> String {
        var t = song.title
        // a remaster tag or a guest list only narrows what the network answers with
        for p in [#"\s*[\(\[][^\)\]]*(?:remaster|feat\.|ft\.|featuring|deluxe|version|with )[^\)\]]*[\)\]]"#, #"\s[-–—]\s[^-–—]*(?:remaster|version)[^-–—]*$"#, #"\s+(?:feat\.|ft\.|featuring)\s.*$"#] {
            t = t.replacingOccurrences(of: p, with: "", options: [.regularExpression, .caseInsensitive])
        }
        let artist = song.artist.split(whereSeparator: { $0 == "," || $0 == ";" }).first.map(String.init) ?? ""
        let joined = (artist + " " + t).replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
        return joined.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    // MARK: Matching

    /// The library, indexed by title once and then asked about any number of playlists.
    struct Index {
        private let tracks: [TrackDTO]
        private var byKey: [String: [(Int, Set<String>)]] = [:]
        private var byCore: [String: [(Int, Set<String>)]] = [:]

        init(_ tracks: [TrackDTO]) {
            self.tracks = tracks
            for (i, t) in tracks.enumerated() {
                let name = PlaylistImport.title(t.title)
                byKey[name.key, default: []].append((i, name.version))
                byCore[name.core, default: []].append((i, name.version))
            }
        }

        func match(_ playlist: ImportedPlaylist) -> ImportResult {
            ImportResult(name: playlist.name, lines: playlist.songs.map(find))
        }

        private func find(_ song: ImportedSong) -> ImportResult.Line {
            let name = PlaylistImport.title(song.title)
            let wanted = Set(PlaylistImport.artists(song.artist))
            var version = name.version
            if PlaylistImport.liveAlbum(song.album) { version.insert("live") }
            let album = PlaylistImport.title(song.album).core

            func byArtist(_ list: [(Int, Set<String>)]?) -> [(Int, Set<String>)] {
                (list ?? []).filter { c in
                    if wanted.isEmpty { return true }
                    let t = tracks[c.0]
                    return (t.names(.artist) + t.names(.featured) + t.names(.albumArtist)).contains { !wanted.isDisjoint(with: PlaylistImport.artists($0)) }
                }
            }
            var found = byArtist(byKey[name.key]), loose = false
            if found.isEmpty { found = byArtist(byCore[name.core]); loose = true }

            // same recording first, then length, then album, then the better copy
            let ranked = found.map { i, v -> (rank: (Int, Int, Int, Double), path: String) in
                let t = tracks[i]
                var own = v
                if PlaylistImport.liveAlbum(t.releaseTitle ?? "") { own.insert("live") }
                let close = song.seconds.map { t.duration > 0 && abs(t.duration - $0) <= 4 } ?? true
                let sameAlbum = !album.isEmpty && PlaylistImport.title(t.releaseTitle ?? "").core == album
                return ((own == version ? 2 : own.isEmpty ? 1 : 0, close ? 1 : 0, sameAlbum ? 1 : 0, DuplicateFinder.quality(t)), t.path)
            }
            guard let best = ranked.max(by: { $0.rank == $1.rank ? $0.path > $1.path : $0.rank < $1.rank }) else { return .init(song: song, status: .missing, path: nil) }
            let status: ImportResult.Status = best.rank.0 < 2 ? .otherVersion : (loose || wanted.isEmpty || best.rank.1 == 0 ? .likely : .exact)
            return .init(song: song, status: status, path: best.path)
        }
    }
}
