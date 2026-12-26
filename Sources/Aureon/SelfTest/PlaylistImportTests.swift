import Foundation

// Playlists from other services. Every sample is made up and everything stays in memory.

private func read(_ text: String, _ name: String = "file") -> [ImportedPlaylist] { (try? PlaylistImport.read(Data(text.utf8), name: name)) ?? [] }

private func track(_ path: String, _ title: String, _ artist: String, album: String? = nil, seconds: Double = 200, codec: String = "FLAC") -> TrackDTO {
    TrackDTO(id: path, path: path, title: title, duration: seconds, codec: codec, sampleRate: 44_100, bitDepth: 16, channels: 2, releaseTitle: album,
             credits: [CreditDTO(role: CreditRole.artist.rawValue, name: artist, partyID: artist)], genres: [])
}

private func importSpotify() {
    let lists = read(#"{"playlists":[{"name":"Drive","items":[{"track":{"trackName":"One","artistName":"A","albumName":"X","trackUri":"spotify:track:1"}},{"track":null,"localTrack":{"uri":"spotify:local:Some+Band:Home:My+Song:187"}},{"episode":{}}]}]}"#)
    expect(lists.count == 1 && lists[0].name == "Drive" && lists[0].songs.count == 2, "playlists: \(lists)")
    expect(lists.first?.songs.last == ImportedSong(title: "My Song", artist: "Some Band", album: "Home", seconds: 187), "local file")
    let liked = read(#"{"tracks":[{"artist":"A","album":"X","track":"One","uri":"u"}],"albums":[]}"#)
    expect(liked.first?.name == "Liked Songs" && liked.first?.songs == [ImportedSong(title: "One", artist: "A", album: "X")], "library file")
}

private func importTables() {
    let exportify = "\u{FEFF}\"Track URI\",\"Track Name\",\"Album Name\",\"Artist Name(s)\",\"Duration (ms)\"\r\n\"u\",\"Say \"\"Hi\"\", Bye\",\"X\",\"A;B\",\"215000\"\r\n"
    let e = read(exportify, "Mix")
    expect(e.first?.name == "Mix" && e.first?.songs == [ImportedSong(title: "Say \"Hi\", Bye", artist: "A;B", album: "X", seconds: 215)], "Exportify: \(e)")
    let tune = "Track name,Artist name,Album,Playlist name,Type,ISRC\nOne,A,X,First,Playlist,ZZ1234567890\nTwo,B,Y,Second,Playlist,\nThree,C,Z,First,Playlist,"
    let t = read(tune)
    expect(t.map(\.name) == ["First", "Second"] && t.first?.songs.count == 2 && t.first?.songs.first?.isrc == "ZZ1234567890", "several playlists: \(t)")
    let soundiiz = read("title;artist;album;duration\nOne;A;X;3:05")
    expect(soundiiz.first?.songs.first?.seconds == 185, "semicolons")
    let apple = "Name\tArtist\tComposer\tAlbum\tTime\r12\" Mix\tA\t\tX\t185\r"
    var utf16 = Data([0xFF, 0xFE])
    for u in apple.utf16 { utf16.append(UInt8(u & 255)); utf16.append(UInt8(u >> 8)) }
    let a = (try? PlaylistImport.read(utf16, name: "Favourites")) ?? []
    expect(a.first?.songs == [ImportedSong(title: "12\" Mix", artist: "A", album: "X", seconds: 185)], "Apple text export: \(a)")
}

private func importAppleXML() {
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict>
    <key>Tracks</key><dict>
    <key>7</key><dict><key>Track ID</key><integer>7</integer><key>Name</key><string>One &amp; Two</string><key>Artist</key><string>A</string><key>Total Time</key><integer>200000</integer></dict>
    </dict>
    <key>Playlists</key><array>
    <dict><key>Name</key><string>Library</string><key>Master</key><true/><key>Playlist Items</key><array><dict><key>Track ID</key><integer>7</integer></dict></array></dict>
    <dict><key>Name</key><string>Music</string><key>Distinguished Kind</key><integer>4</integer><key>Playlist Items</key><array><dict><key>Track ID</key><integer>7</integer></dict></array></dict>
    <dict><key>Name</key><string>Evening</string><key>Playlist Items</key><array><dict><key>Track ID</key><integer>7</integer></dict></array></dict>
    </array></dict></plist>
    """
    let l = read(xml)
    expect(l == [ImportedPlaylist(name: "Evening", songs: [ImportedSong(title: "One & Two", artist: "A", seconds: 200)])], "XML: \(l)")
}

private func importLines() {
    let m = read("#EXTM3U\n#EXTINF:200,A - One\n/x/1.flac\n/x/02 - B - Two.mp3\n", "m")
    expect(m.first?.songs == [ImportedSong(title: "One", artist: "A", seconds: 200), ImportedSong(title: "Two", artist: "B")], "M3U: \(m)")
    let p = read("1. A - One - Remastered\n\nJust A Title\n", "Pasted")
    expect(p.first?.songs == [ImportedSong(title: "One - Remastered", artist: "A"), ImportedSong(title: "Just A Title")], "pasted: \(p)")
    expect(read(#"[{"msPlayed":1}]"#).isEmpty, "listening history is not a playlist")
    expect((try? PlaylistImport.read(Data([0x50, 0x4B, 0x03, 0x04]), name: "z")) == nil && (try? PlaylistImport.read(Data(), name: "e")) == nil, "zip and empty are refused")
}

private func importMatching() {
    let index = PlaylistImport.Index([
        track("/lossy", "Héllo, World", "The Band", codec: "MP3 (lossy)"), track("/best", "Hello World (Remastered 2011)", "The Band"),
        track("/live", "Other Song (Live)", "The Band"), track("/remix", "Third (Some Remix)", "The Band"), track("/third", "Third", "The Band"),
        track("/long", "Fourth", "The Band", seconds: 300), track("/duet", "Fifth", "Guest"), track("/stage", "Sixth", "The Band", album: "Live at the Hall"),
        track("/short", "Seventh", "The Band", seconds: 180), track("/full", "Seventh", "The Band", seconds: 250),
    ])
    func one(_ title: String, _ artist: String = "Band", seconds: Double? = nil) -> (ImportResult.Status, String?) {
        let l = index.match(ImportedPlaylist(name: "p", songs: [ImportedSong(title: title, artist: artist, seconds: seconds)])).lines[0]
        return (l.status, l.path)
    }
    expect(one("Hello World - Single Version") == (.exact, "/best"), "accents, suffixes, best copy")
    expect(one("Hello World (feat. Someone)") == (.exact, "/best"), "guests")
    expect(one("Other Song") == (.otherVersion, "/live"), "only a live take")
    expect(one("Other Song - Live") == (.exact, "/live"), "live asked for")
    expect(one("Third") == (.exact, "/third"), "studio before remix")
    expect(one("Third - Some Remix") == (.exact, "/remix"), "remix asked for")
    expect(one("Third - Radio Edit") == (.otherVersion, "/third"), "a different edit")
    expect(one("Fourth", seconds: 200) == (.likely, "/long"), "length is off")
    expect(one("Fifth", "Someone, Guest") == (.exact, "/duet"), "either order")
    expect(PlaylistImport.title("(Don't Fear) The Reaper").key == PlaylistImport.title("Don't Fear The Reaper").key, "leading brackets")
    expect(one("Sixth") == (.otherVersion, "/stage"), "live album")
    expect(one("Seventh", seconds: 248) == (.exact, "/full"), "length chooses")
    expect(one("Hello World", "") == (.likely, "/best"), "no artist")
    expect(one("Hello World", "Somebody Else") == (.missing, nil), "wrong artist")

    let r = index.match(ImportedPlaylist(name: "p", songs: [ImportedSong(title: "Third", artist: "Band"), ImportedSong(title: "Gone, \"Now\"", artist: "Q"), ImportedSong(title: "Third", artist: "Band")]))
    expect(r.paths == ["/third"] && r.missing.count == 1, "each file once")
    expect(r.summary == "Found 2 of 3 songs: 2 exact, 0 likely, 0 different versions. 1 is missing.", r.summary)
    expect(r.missingCSV == "Title,Artist,Album,ISRC\n\"Gone, \"\"Now\"\"\",\"Q\",\"\",\"\"\n", r.missingCSV)
    expect(PlaylistImport.searchText(ImportedSong(title: "Don't Go (feat. X) - Remastered 2011", artist: "A, B")) == "A Dont Go", "search text")
}

private func importSpeed() {
    let library = (0..<100_000).map { track("/m/\($0).flac", "Song number \($0) (Remastered)", "Artist \($0 % 900)", album: "Album \($0 % 5000)") }
    let songs = (0..<5_000).map { ImportedSong(title: "Song Number \($0 * 25)", artist: "Artist \($0 * 25 % 900)", seconds: 200) }
    let start = Date()
    let r = PlaylistImport.Index(library).match(ImportedPlaylist(name: "big", songs: songs))
    let took = Date().timeIntervalSince(start)
    expect(r.count(.exact) == 4000 && r.count(.missing) == 1000, "\(r.summary)")
    // generous, because the tests run unoptimised
    expect(took < 20, "5,000 against 100,000 took \(took) s")
}

func playlistImportTests() -> [(String, TestFn)] {
    [("import.spotify", importSpotify), ("import.tables", importTables), ("import.appleXML", importAppleXML), ("import.lines", importLines),
     ("import.match", importMatching), ("import.speed", importSpeed)]
}
