import Foundation

// Playlist links. The pages are small made-up ones in the shape of the real ones, and nothing goes to the network.

private let id = "0123456789abcdefABCDEF"

private func links(_ text: String) -> [PlaylistLink]? { PlaylistLinks.links(in: text) }

private func spotifyPage(_ entity: String) -> Data {
    Data(#"<html><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"data":{"entity":\#(entity)}}}}}</script></html>"#.utf8)
}
private func spotifyList(_ type: String, _ tracks: [String]) -> Data {
    spotifyPage(#"{"type":"\#(type)","name":"Test Mix","trackList":[\#(tracks.joined(separator: ","))]}"#)
}
private func row(_ title: String, _ artists: String, _ type: String = "track") -> String {
    #"{"title":"\#(title)","subtitle":"\#(artists)","duration":201500,"entityType":"\#(type)"}"#
}
private func songPage(_ name: String) -> Data { spotifyPage(#"{"type":"track","name":"\#(name)","artists":[{"name":"Paper Boats"},{"name":"Lumen"}],"duration":180000}"#) }
private let gone = Data(#"<script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"status":404}}}</script>"#.utf8)

private func applePage(count: Int) -> Data {
    Data(#"<script type="application/json" id="serialized-server-data">{"data":[{"data":{"sections":[{"itemKind":"containerDetailHeaderLockup","items":[{"title":"Quiet Hours","trackCount":\#(count)}]},{"itemKind":"trackLockup","items":[{"title":"Low Tide","artistName":"Ada & Finch","duration":95000,"tertiaryLinks":[{"title":"Shoreline"}]}]}]}}]}</script>"#.utf8)
}

/// Answers by the end of the address and notes what was asked for.
private final class LinkStub: @unchecked Sendable {
    private let lock = NSLock()
    private var pages: [String: [LinkAnswer]] = [:]
    private var urls: [URL] = []
    var asked: [URL] { lock.lock(); defer { lock.unlock() }; return urls }

    func on(_ path: String, _ data: Data, status: Int = 200, ends: String = "https://open.spotify.com/") {
        pages[path, default: []].append(LinkAnswer(data: data, status: status, url: URL(string: ends)!, retryAfter: 0))
    }
    private func answer(_ url: URL) throws -> LinkAnswer {
        lock.lock(); defer { lock.unlock() }
        urls.append(url)
        let key = url.lastPathComponent
        guard var list = pages[key], let first = list.first else { throw URLError(.notConnectedToInternet) }
        if list.count > 1 { list.removeFirst(); pages[key] = list }
        return first
    }
    func read(_ text: String) -> LinkImport {
        let wanted = links(text) ?? []
        let result = runAsync { await PlaylistLinks.read(wanted, fetch: { try self.answer($0) }) }
        return (try? result.get()) ?? LinkImport()
    }
}

private func importLinkForms() {
    let playlist = PlaylistLink.spotify(kind: "playlist", id: id)
    expect(links("https://open.spotify.com/playlist/\(id)") == [playlist], "playlist")
    expect(links("  https://open.spotify.com/intl-de/playlist/\(id)?si=abc123\n") == [playlist], "locale and query")
    expect(links("spotify:playlist:\(id)") == [playlist], "URI")
    expect(links("spotify:track:\(id) spotify:album:\(id)\r\n\r\nhttps://open.spotify.com/track/\(id)") ==
           [.spotify(kind: "track", id: id), .spotify(kind: "album", id: id), .spotify(kind: "track", id: id)], "several")
    expect(links("https://spotify.link/AbC123 https://spotify.app.link/x_Y-9?_p=1") == [.short(host: "spotify.link", code: "AbC123"), .short(host: "spotify.app.link", code: "x_Y-9")], "short")
    expect(links("https://music.apple.com/gb/playlist/my-mix/pl.u-AbC123xyz") == [.apple(country: "gb", kind: "playlist", id: "pl.u-AbC123xyz")], "personal playlist")
    expect(links("https://music.apple.com/us/album/a-record/1234567890") == [.apple(country: "us", kind: "album", id: "1234567890")], "album")
    expect(links("https://music.apple.com/us/album/a-record/1234567890?l=en&i=5") == [.apple(country: "us", kind: "song", id: "5")], "one song of an album")
    expect(links("https://music.apple.com/GB/song/a-tune/77") == [.apple(country: "gb", kind: "song", id: "77")], "song")
    expect(links("https://music.apple.com/us/song/77") == [.apple(country: "us", kind: "song", id: "77")], "song without a name")
    expect(PlaylistLink.apple(country: "us", kind: "song", id: "77").url.absoluteString == "https://music.apple.com/us/song/x/77", "rebuilt")
    expect(PlaylistLink.apple(country: "us", kind: "album", id: "12").url.absoluteString == "https://music.apple.com/us/album/x/12", "rebuilt")
    expect(playlist.url.absoluteString == "https://open.spotify.com/embed/playlist/\(id)", "rebuilt")

    for bad in ["https://open.spotify.com.evil.com/playlist/\(id)", "https://evil.com/open.spotify.com/playlist/\(id)", "https://open.spotify.com@evil.com/playlist/\(id)",
                "https://evil@open.spotify.com/playlist/\(id)", "https://open.spotify.com:8080/playlist/\(id)", "https://open.spotify.com/playlist/short",
                "https://open.spotify.com/playlist/\(id)x", "https://open.spotify.com/artist/\(id)", "spotify:playlist:0123456789abcdefABCD..",
                "https://music.apple.com/us/album/a/abc", "https://music.apple.com/us/playlist/a/123",
                "https://music.apple.com/us/song/a/abc", "https://music.apple.com/us/album/a/12?i=x", "https://music.apple.com/us/album/a/12?i=", "https://example.com/playlist"] {
        expect(links(bad) == nil, bad)
    }
    expect(links("Paper Boats - Low Tide\nhttps://open.spotify.com/track/\(id)") == nil, "mixed text stays a list")
    expect(links("") == nil && links("\n \n") == nil, "nothing")
}

private func importLinkPages() {
    let tracks = [row("Low Tide", "Paper Boats,\u{00A0}Lumen"), row("An Episode", "A Show", "episode"), row("Yellow Door", "Finch, The Maker")]
    let list = try? PlaylistLinks.spotify(spotifyList("playlist", tracks))
    expect(list?.playlist == ImportedPlaylist(name: "Test Mix", songs: [ImportedSong(title: "Low Tide", artist: "Paper Boats, Lumen", seconds: 201.5),
                                                                        ImportedSong(title: "Yellow Door", artist: "Finch, The Maker", seconds: 201.5)]) && list?.cut == false, "playlist: \(String(describing: list))")
    expect((try? PlaylistLinks.spotify(spotifyList("album", tracks)))?.playlist.songs.first?.album == "Test Mix", "album name")
    expect((try? PlaylistLinks.spotify(songPage("Lamp")))?.playlist.songs == [ImportedSong(title: "Lamp", artist: "Paper Boats, Lumen", seconds: 180)], "one song")
    let hundred = (0..<100).map { row("Song \($0)", "Lumen") }
    expect((try? PlaylistLinks.spotify(spotifyList("playlist", hundred)))?.cut == true, "exactly 100")
    expect((try? PlaylistLinks.spotify(spotifyList("playlist", Array(hundred.dropLast()))))?.cut == false, "99")
    expect((try? PlaylistLinks.spotify(spotifyList("album", hundred)))?.cut == false, "an album of 100")

    let apple = try? PlaylistLinks.apple(applePage(count: 1), album: false)
    expect(apple?.playlist == ImportedPlaylist(name: "Quiet Hours", songs: [ImportedSong(title: "Low Tide", artist: "Ada & Finch", album: "Shoreline", seconds: 95)]) && apple?.total == 1, "Apple: \(String(describing: apple))")

    func problem(_ data: Data) -> String { do { _ = try PlaylistLinks.spotify(data); return "" } catch { return error.localizedDescription } }
    expect(problem(gone).hasPrefix("This playlist could not be found."), "missing")
    for changed in [Data(), Data("<html></html>".utf8), spotifyPage("{}"), spotifyPage(#"{"type":"playlist","name":"x"}"#),
                    Data(#"<script id="__NEXT_DATA__">[1]</script>"#.utf8), Data(#"<script id="__NEXT_DATA__">{"#.utf8)] {
        expect(problem(changed).hasPrefix("The page could not be read."), "changed: \(String(decoding: changed, as: UTF8.self))")
    }
    expect((try? PlaylistLinks.apple(Data(#"<script id="serialized-server-data">{"data":[]}</script>"#.utf8), album: false)) == nil, "changed Apple page")
}

private func importLinkReading() {
    let ids = (1...6).map { String(repeating: "\($0)", count: 22) }
    let stub = LinkStub()
    for (i, one) in ids.enumerated() where i != 2 { stub.on(one, songPage("Song \(i + 1)")) }
    stub.on(ids[2], gone)
    let songs = stub.read(ids.map { "https://open.spotify.com/track/\($0)" }.joined(separator: "\n"))
    expect(songs.lists.count == 1 && songs.lists.first?.playlist.name == "Pasted songs" && songs.lists.first?.from == "Spotify link", "one list")
    expect(songs.lists.first?.playlist.songs.map(\.title) == ["Song 1", "Song 2", "Song 4", "Song 5", "Song 6"], "pasted order")
    expect(songs.messages == ["1 song link could not be read and was left out."], "\(songs.messages)")

    let busy = LinkStub()
    busy.on(id, Data(), status: 429)
    busy.on(id, spotifyList("playlist", (0..<100).map { row("Song \($0)", "Lumen") }))
    let full = busy.read("spotify:playlist:\(id)")
    expect(full.lists.first?.playlist.songs.count == 100 && busy.asked.count == 2 && full.messages.first?.hasPrefix("Spotify shares only the first 100") == true, "\(full.messages)")

    let offline = LinkStub().read("spotify:playlist:\(id)")
    expect(offline.lists.isEmpty && offline.messages.first?.hasPrefix("There is no connection") == true, "\(offline.messages)")

    let apple = LinkStub()
    apple.on("12", applePage(count: 400))
    apple.on("13", Data(), status: 404)
    let both = apple.read("https://music.apple.com/us/album/a/12 https://music.apple.com/us/album/b/13")
    expect(both.lists.map(\.from) == ["Apple Music link"] && both.messages.contains("Apple Music listed only 1 of 400 songs.") && both.messages.contains { $0.hasPrefix("This playlist could not be found.") }, "\(both.messages)")
}

private func importLinkAppleSong() {
    let page = Data(#"<script type="application/json" id="serialized-server-data">{"data":[{"data":{"sections":[{"itemKind":"songDetailHeader","items":[{"title":"Low Tide","artists":"Ada & Finch","album":"Shoreline"}]},{"itemKind":"squareLockup","items":[{"title":"Another"}]}]}}]}</script>"#.utf8)
    let stub = LinkStub()
    stub.on("5", page)
    let read = stub.read("https://music.apple.com/us/album/a-record/12?i=5")
    expect(read.lists.count == 1 && read.lists.first?.from == "Apple Music link" && read.messages.isEmpty, "\(read.messages)")
    expect(read.lists.first?.playlist.songs == [ImportedSong(title: "Low Tide", artist: "Ada & Finch", album: "Shoreline")], "only that song")
    expect((try? PlaylistLinks.appleSong(applePage(count: 1))) == nil, "a changed page")
}

private func importLinkHosts() {
    let short = LinkStub()
    short.on("AbC", Data(#"<a href="https://evil.example/x">x</a><a href="https://open.spotify.com/track/\#(id)?si=1">open</a>"#.utf8), ends: "https://spotify.link/AbC")
    short.on(id, songPage("Lamp"))
    let named = short.read("https://spotify.link/AbC")
    expect(named.lists.first?.playlist.songs.first?.title == "Lamp", "address named in the page")

    let away = LinkStub()
    away.on("AbC", Data("https://evil.example/playlist".utf8), ends: "https://spotify.link/AbC")
    expect(away.read("https://spotify.link/AbC").lists.isEmpty, "nowhere to go")
    expect((short.asked + away.asked).allSatisfy(PlaylistLinks.mayFetch), "only the listed hosts")
    for url in ["http://open.spotify.com/x", "https://evil.example/x", "https://open.spotify.com.evil.com/x", "https://user@open.spotify.com/x"] {
        expect(!PlaylistLinks.mayFetch(URL(string: url)!), url)
    }
}

func playlistLinkTests() -> [(String, TestFn)] {
    [("import.link.forms", importLinkForms), ("import.link.pages", importLinkPages), ("import.link.reading", importLinkReading), ("import.link.appleSong", importLinkAppleSong), ("import.link.hosts", importLinkHosts)]
}
