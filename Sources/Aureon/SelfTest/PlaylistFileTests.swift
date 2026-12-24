import Foundation

// Playlist files, smart playlist rules and CUE sheets. Everything here is in memory.

private func song(_ path: String, _ title: String, album: String? = nil, number: Int? = nil, year: Int? = nil, plays: Int? = nil, duration: Double = 61) -> TrackDTO {
    TrackDTO(id: path, path: path, title: title, trackNumber: number, duration: duration, codec: "FLAC", sampleRate: 44_100, bitDepth: 16, channels: 2,
             year: year, releaseTitle: album, credits: [], genres: [], playCount: plays)
}

private func playlistTextEncodings() {
    let line = "Café.flac"
    expect(TextFile.decode(Data(line.utf8)) == line, "UTF-8")
    expect(TextFile.decode(Data([0xEF, 0xBB, 0xBF]) + Data(line.utf8)) == line, "byte order mark is dropped")
    expect(TextFile.decode(Data([0x43, 0x61, 0x66, 0xE9, 0x2E, 0x66, 0x6C, 0x61, 0x63])) == line, "Latin-1")
}

private func playlistParsing() {
    let text = "#EXTM3U\r\n# a note\r\n\r\n#EXTINF:215,Artist - One\r\n/Music/One.flac\r\n#EXTINF:-1,Radio\r\nhttp://example.com/a\r\nsub\\Two.flac\r\n"
    let e = PlaylistFiles.parse(text)
    expect(e.count == 3, "three entries: \(e.count)")
    expect(e.first == PlaylistFiles.Entry(location: "/Music/One.flac", title: "Artist - One", seconds: 215), "EXTINF belongs to the next line")
    expect(e.count == 3 && e[1].seconds == nil && e[2].title == nil && e[2].location == "sub\\Two.flac", "details do not carry over")
}

private func playlistPaths() {
    expect(PlaylistFiles.candidates("../a/./b.flac", folder: "/m/lists") == ["/m/a/b.flac"], "relative")
    expect(PlaylistFiles.candidates("file:///m/My%20Song.flac", folder: "/x") == ["/m/My Song.flac"], "file address")
    expect(PlaylistFiles.candidates("file://localhost/m/a.flac", folder: "/x") == ["/m/a.flac"], "file address with a host")
    expect(PlaylistFiles.candidates("sub\\Two.flac", folder: "/m").contains("/m/sub/Two.flac"), "backslashes")
    expect(PlaylistFiles.candidates("cloud://b/a.flac", folder: "/m") == ["cloud://b/a.flac"], "other addresses are untouched")
}

private func playlistMatching() {
    let library: Set<String> = ["/nowhere/m/One.flac", "/nowhere/m/sub/Two.flac"]
    let entries = PlaylistFiles.parse("One.flac\nsub\\Two.flac\nMissing.flac\n/nowhere/m/One.flac\n")
    let m = PlaylistFiles.match(entries, folder: "/nowhere/m") { $0.filter { library.contains($0) } }
    expect(m.paths == ["/nowhere/m/One.flac", "/nowhere/m/sub/Two.flac"], "order kept: \(m.paths)")
    expect(m.missing == 1 && m.repeated == 1, "one missing, one repeated")
    expect(PlaylistFiles.summary(added: 2, missing: 1, repeated: 0) == "Added 2 songs. 1 was not found in your library.")
}

private func playlistWriting() {
    expect(PlaylistFiles.relative("/m/a/b.flac", to: "/m/lists") == "../a/b.flac")
    expect(PlaylistFiles.relative("/m/lists/b.flac", to: "/m/lists") == "b.flac")
    expect(PlaylistFiles.relative("/m/#1.flac", to: "/m") == "./#1.flac")
    expect(PlaylistFiles.relative("cloud://b/a.flac", to: "/m") == "cloud://b/a.flac")
    let tracks = [song("/m/a/b.flac", "Two\nLines")]
    let absolute = PlaylistFiles.write(tracks, relativeTo: nil)
    expect(absolute == "#EXTM3U\n#EXTINF:61,Two Lines\n/m/a/b.flac\n", absolute)
    let back = PlaylistFiles.parse(PlaylistFiles.write(tracks, relativeTo: "/m/lists"))
    expect(back.count == 1 && PlaylistFiles.candidates(back[0].location, folder: "/m/lists") == ["/m/a/b.flac"], "round trip")
}

private func smartRules() {
    expect(SmartPlaylist.check("genre:jazz year:1955..1965").query != nil)
    expect(SmartPlaylist.check("\"open").query == nil && SmartPlaylist.check("\"open").problem?.contains("quote") == true)
    expect(SmartPlaylist.check("  ").query == nil && SmartPlaylist.check("  ").problem != nil)
    let tracks = [song("/1", "b", album: "Z", number: 1, year: 1990, plays: 5), song("/2", "a", album: "A", number: 2, year: 1960), song("/3", "c", album: "A", number: 1, plays: 9)]
    func order(_ s: SmartSort, _ limit: Int = 0) -> [String] { SmartPlaylist.arrange(tracks, sort: s, limit: limit).map(\.path) }
    expect(order(.album) == ["/3", "/2", "/1"], "album order")
    expect(order(.title) == ["/2", "/1", "/3"])
    expect(order(.yearNewest) == ["/1", "/2", "/3"], "no year goes last")
    expect(order(.yearOldest) == ["/2", "/1", "/3"], "no year goes last")
    expect(order(.mostPlayed, 2) == ["/3", "/1"], "limit after ordering")
    expect(order(.random).count == 3)
}

private func smartStorage() {
    let list = [SmartPlaylist(name: "Jazz", query: "genre:jazz", sort: .mostPlayed, limit: 50)]
    expect(SmartPlaylist.decode(SmartPlaylist.encode(list)) == list, "round trip")
    let later = Data("[{\"id\":\"00000000-0000-0000-0000-000000000001\",\"name\":\"n\",\"query\":\"q\",\"sort\":\"newOrder\",\"limit\":-3}]".utf8)
    let read = SmartPlaylist.decode(later)
    expect(read.count == 1 && read[0].sort == .album && read[0].limit == 0, "unknown values fall back")
    expect(SmartPlaylist.decode(Data("junk".utf8)).isEmpty && SmartPlaylist.decode(nil).isEmpty)
}

private func cueParsing() {
    let text = """
    REM GENRE Jazz
    REM DATE 1959
    PERFORMER "The Band"
    TITLE "The Album"
    FILE "The Album.wav" WAVE
      TRACK 01 AUDIO
        TITLE "First"
        INDEX 01 00:00:00
      TRACK 02 AUDIO
        TITLE "Second"
        PERFORMER "Guest"
        INDEX 00 03:58:00
        INDEX 01 04:00:37
      TRACK 03 MODE1/2352
        INDEX 01 09:00:00
    """
    guard let sheet = try? CueSheet.parse(text.replacingOccurrences(of: "\n", with: "\r\n")) else { expect(false, "the sheet parses"); return }
    expect(sheet.title == "The Album" && sheet.performer == "The Band" && sheet.date == "1959" && sheet.genre == "Jazz")
    expect(sheet.tracks.count == 2, "the data track is left out: \(sheet.tracks.count)")
    guard sheet.tracks.count == 2 else { return }
    let second = sheet.tracks[1]
    expect(second.title == "Second" && second.performer == "Guest" && second.file == "The Album.wav")
    expect(second.index00 == (3 * 60 + 58) * 75 && second.index01 == 240 * 75 + 37)
    expect(sheet.end(of: 0) == second.index01 && sheet.end(of: 1) == nil)
    expect(CueSheet.frame(second.index01, rate: 44_100) == Int64(second.index01 * 588), "588 frames a sector")
}

private func cueBadInput() {
    func fails(_ s: String) -> Bool { (try? CueSheet.parse(s)) == nil }
    expect(fails(""), "empty")
    expect(fails("TRACK 01 AUDIO\nINDEX 01 00:00:00"), "no file")
    expect(fails("FILE a.wav WAVE\nTRACK 01 AUDIO\nINDEX 01 00:00:75"), "75 sectors")
    expect(fails("FILE a.wav WAVE\nTRACK 01 AUDIO\nINDEX 01 01:00:00\nTRACK 02 AUDIO\nINDEX 01 00:30:00"), "out of order")
    expect(CueSheet.sector("100:00:00") == 450_000 && CueSheet.sector("1:2") == nil && CueSheet.sector("-1:00:00") == nil)
    // a gap written at the end of the file before the one the track is in
    let split = try? CueSheet.parse("FILE 1.wav WAVE\nTRACK 01 AUDIO\nINDEX 01 00:00:00\nTRACK 02 AUDIO\nINDEX 00 03:00:00\nFILE 2.wav WAVE\nINDEX 01 00:00:00")
    expect(split?.tracks.count == 2 && split?.tracks.last?.file == "2.wav" && split?.tracks.last?.index00 == nil && split?.end(of: 0) == nil)
}

private func cueAudioFile() {
    let cue = URL(fileURLWithPath: "/m/album/disc.cue")
    let found = CueSheet.audioFile(named: "disc.wav", beside: cue) { $0 == "/m/album/disc.flac" }
    expect(found?.path == "/m/album/disc.flac", "a .wav name finds the FLAC")
    expect(CueSheet.audioFile(named: "notes.txt", beside: cue) { $0 == "/m/album/notes.txt" } == nil, "only audio files")
}

private final class Ramp: FrameSource {
    let info = StreamInfo(sampleRate: 44_100, channels: 1, sourceBits: 16, totalFrames: 100, codec: "PCM")
    private var at: Int64 = 0
    func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
        let n = max(0, min(frames, Int(info.totalFrames - at)))
        for i in 0..<n { buf[i] = Int32(at) + Int32(i) }
        at += Int64(n)
        return n
    }
    func seek(to frame: Int64) { at = max(0, min(frame, info.totalFrames)) }
}

private func cueRange() {
    let part = CueRangeSource(Ramp(), start: 10, end: 30)
    var buf = [Int32](repeating: -1, count: 64)
    func pull(_ frames: Int) -> Int { buf.withUnsafeMutableBufferPointer { part.read(into: $0.baseAddress!, frames: frames) } }
    expect(part.info.totalFrames == 20)
    expect(pull(64) == 20 && buf[0] == 10 && buf[19] == 29 && buf[20] == -1, "stops at the end of the range")
    expect(pull(64) == 0)
    part.seek(to: 5)
    expect(pull(2) == 2 && buf[0] == 15, "positions count from the start of the range")
    expect(CueRangeSource(Ramp(), start: 90).info.totalFrames == 10 && CueRangeSource(Ramp(), start: 500).info.totalFrames == 0)
}

func playlistFileTests() -> [(String, TestFn)] {
    [("playlist.encodings", playlistTextEncodings), ("playlist.parse", playlistParsing), ("playlist.paths", playlistPaths), ("playlist.match", playlistMatching),
     ("playlist.write", playlistWriting), ("smart.rules", smartRules), ("smart.storage", smartStorage),
     ("cue.parse", cueParsing), ("cue.badInput", cueBadInput), ("cue.audioFile", cueAudioFile), ("cue.range", cueRange)]
}
