import Foundation

// MP3 in the library, folders added while a scan runs, search by several words, and songs renamed or moved on disk.

func libraryFixTests() -> [(String, TestFn)] {
    let t = LibraryFixTests()
    return [("library.mp3", t.mp3EntersTheLibrary), ("library.id3v1", t.oldTagsAreReadWithoutNewOnes), ("library.scanQueue", t.foldersAddedDuringAScanAreRead),
            ("library.searchWords", t.searchMatchesEveryWord), ("library.goToArtist", t.goToArtistPicksTheTrackArtist),
            ("library.move", t.renamesKeepWhatIsKnown), ("library.moveDoubt", t.doubtfulMovesAreLeftAlone)]
}

struct LibraryFixTests {
    private func fresh(_ name: String) -> URL {
        let d = realPath(tempDir("libfix")).appendingPathComponent("\(name)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func wave(_ url: URL, seconds: Double) { _ = sineWAV(url, rate: 44_100, freq: 440, amp: 0.3, seconds: seconds) }

    func mp3EntersTheLibrary() {
        let d = fresh("mp3")
        let body = ID3TagEditor.textFrame("TIT2", ["Glow"]) + ID3TagEditor.textFrame("TPE1", ["Aurora Lane"]) + ID3TagEditor.textFrame("TALB", ["Night"])
            + ID3TagEditor.textFrame("TPE2", ["Aurora Lane"]) + ID3TagEditor.textFrame("TRCK", ["3/9"]) + ID3TagEditor.textFrame("TPOS", ["2"])
            + ID3TagEditor.textFrame("TDRC", ["2019"]) + ID3TagEditor.textFrame("TCON", ["Ambient"]) + ID3TagEditor.txxx("REPLAYGAIN_TRACK_GAIN", "-3.00 dB")
        // silent MPEG-1 layer III frames: 128 kbit/s, 44.1 kHz, stereo
        let frame = Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 413)
        let audio = (0..<40).reduce(into: Data()) { data, _ in data += frame }
        let p = d.appendingPathComponent("t.mp3").path
        FileManager.default.createFile(atPath: p, contents: Data("ID3".utf8) + Data([4, 0, 0]) + ID3TagEditor.syncsafe(body.count) + body + audio)
        expect(TagReader.read(path: p).first("REPLAYGAIN_TRACK_GAIN") == "-3.00 dB")

        let lib = try! LibraryStore()
        let r = lib.importFolder(d)
        expect(r.added == 1 && r.failed == 0, "\(r)")
        let t = lib.track(path: p)
        expect(t?.title == "Glow" && t?.artistLine == "Aurora Lane" && t?.releaseTitle == "Night" && t?.trackNumber == 3 && t?.discNumber == 2 && t?.year == 2019 && t?.genres == ["Ambient"], "\(String(describing: t))")
        expect(t?.codec == "MP3 (lossy)" && t.map(DuplicateFinder.isLossy) == true, t?.codec ?? "none")
    }

    func oldTagsAreReadWithoutNewOnes() {
        func field(_ s: String, _ n: Int) -> Data { Data(s.utf8) + Data(count: n - s.utf8.count) }
        let v1 = Data("TAG".utf8) + field("Old Song", 30) + field("Old Band", 30) + field("Old Album", 30) + field("1998", 4) + field("", 28) + Data([0, 7, 17])
        let tags = ID3v2.parseV1(Data(count: 200) + v1)?.tags
        expect(tags?.first("TITLE") == "Old Song" && tags?.first("ARTIST") == "Old Band" && tags?.first("ALBUM") == "Old Album", "\(String(describing: tags))")
        expect(tags?.first("DATE") == "1998" && tags?.first("TRACKNUMBER") == "7" && tags?.first("GENRE") == "Rock", "\(String(describing: tags))")
        expect(ID3v2.parseV1(Data(count: 200)) == nil)
    }

    func foldersAddedDuringAScanAreRead() {
        MainActor.assumeIsolated {
            let a = fresh("scanA"), b = fresh("scanB")
            wave(a.appendingPathComponent("a.wav"), seconds: 0.2); wave(b.appendingPathComponent("b.wav"), seconds: 0.3)
            setenv("AUREON_SNAPSHOT", "1", 1)          // an in-memory library
            defer { unsetenv("AUREON_SNAPSHOT") }
            let model = LibraryModel()
            model.importOnce(a); model.importOnce(b)
            let end = Date().addingTimeInterval(10)
            while (model.importing || model.store?.stats().tracks != 2) && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
            expect(model.store?.stats().tracks == 2, "both folders: \(String(describing: model.store?.stats()))")
        }
    }

    func searchMatchesEveryWord() {
        let lib = try! LibraryStore()
        let l = LibraryTests()
        lib.upsert([l.pop("Halo", artists: ["Beyoncé"], album: "Sasha", path: "/w/1.flac"), l.pop("Halo", artists: ["Other"], album: "Else", path: "/w/2.flac")])
        let r = lib.search("beyonce halo")
        expect(r.tracks.map(\.path) == ["/w/1.flac"], "artist and title: \(r.tracks.map(\.path))")
        expect(lib.search("halo sasha").tracks.count == 1 && lib.search("halo nothing").tracks.isEmpty)
        let al = lib.search("beyonce sasha")
        expect(al.releases.map(\.title) == ["Sasha"] && al.parties.map(\.name) == ["Beyoncé"], "\(al.releases.map(\.title)) \(al.parties.map(\.name))")
        expect(lib.search("sasha").parties.isEmpty, "an album title alone does not list its artist")
        expect(lib.releaseCount(AlbumQuery(search: "sasha beyonce")) == 1)
    }

    func goToArtistPicksTheTrackArtist() {
        let lib = try! LibraryStore()
        lib.upsert([LibraryTests().pop("Duet", artists: ["First", "Second"], album: "X", path: "/g/1.flac")])
        guard let t = lib.track(path: "/g/1.flac"), let id = MainActor.assumeIsolated({ TrackMenu.artistID(of: t) }) else { expect(false, "no artist"); return }
        expect(lib.tracks(partyID: id, role: .artist).count == 1 && t.credits.first { $0.partyID == id }?.name == "First")
    }

    func renamesKeepWhatIsKnown() {
        let root = fresh("move"), fm = FileManager.default
        let old = root.appendingPathComponent("Album")
        try! fm.createDirectory(at: old, withIntermediateDirectories: true)
        let a = old.appendingPathComponent("a.wav"), b = old.appendingPathComponent("b.wav")
        wave(a, seconds: 0.2); wave(b, seconds: 0.3)
        let lib = try! LibraryStore()
        _ = lib.importFolder(root)
        lib.setLiked(paths: [a.path], liked: true); lib.recordPlay(path: a.path)
        let list = lib.createPlaylist(name: "Mix", paths: [a.path, b.path])!
        let uid = lib.track(path: a.path)!.id

        // a file renamed while the watcher runs
        let c = old.appendingPathComponent("c.wav")
        try! fm.moveItem(at: a, to: c)
        var batch = LibraryChangeBatch(root: root.path); batch.paths = [a.path, c.path]
        let r = LibraryDelta.apply(batch, to: lib)
        var t = lib.track(path: c.path)
        expect(t?.id == uid && t?.liked == true && t?.playCount == 1 && t?.title == "c", "\(r) \(String(describing: t))")
        expect(r.added == 0 && r.removed == 0, "\(r)")

        // a whole folder renamed
        let new = root.appendingPathComponent("Renamed")
        try! fm.moveItem(at: old, to: new)
        batch = LibraryChangeBatch(root: root.path); batch.paths = [old.path, new.path]
        _ = LibraryDelta.apply(batch, to: lib)
        t = lib.track(path: new.appendingPathComponent("c.wav").path)
        expect(t?.id == uid && t?.liked == true && lib.stats().tracks == 2, "\(String(describing: t))")
        expect(lib.playlistTracks(id: list.id).map(\.path) == ["c.wav", "b.wav"].map { new.appendingPathComponent($0).path }, "the playlist keeps its songs")

        // renamed while the app was closed: found by a scan of the folder
        let d = root.appendingPathComponent("d.wav")
        try! fm.moveItem(at: new.appendingPathComponent("c.wav"), to: d)
        let scan = lib.importFolder(root)
        expect(lib.track(path: d.path)?.id == uid && scan.added == 0 && scan.removed == 0, "\(scan)")

        let log = PlayLog(file: root.appendingPathComponent("log.jsonl"))
        let now = Date()
        log.feed(id: UUID(), path: "/old.wav", title: "T", artist: "A", album: "B", duration: 100, playing: true, now: now)
        for s in 1...3 { log.feed(id: nil, path: "", title: "", artist: "", album: "", duration: 0, playing: false, now: now.addingTimeInterval(Double(s))) }
        log.moved(["/old.wav": "/new.wav"])
        expect(!log.entries().contains { $0.path == "/old.wav" })
    }

    func doubtfulMovesAreLeftAlone() {
        let root = fresh("doubt"), fm = FileManager.default
        let a = root.appendingPathComponent("a.wav"), b = root.appendingPathComponent("b.wav")
        wave(a, seconds: 0.2); wave(b, seconds: 0.2)
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        for f in [a, b] { try! fm.setAttributes([.modificationDate: date], ofItemAtPath: f.path) }
        let lib = try! LibraryStore()
        _ = lib.importFolder(root)
        lib.setLiked(paths: [a.path], liked: true)
        // two songs that look alike both move: which is which is not certain
        let c = root.appendingPathComponent("c.wav"), d = root.appendingPathComponent("d.wav")
        try! fm.moveItem(at: a, to: c); try! fm.moveItem(at: b, to: d)
        let r = lib.importFolder(root)
        expect(r.added == 2 && r.removed == 2 && lib.likedPaths().isEmpty, "\(r)")
        // a copy is not a move
        lib.setLiked(paths: [c.path], liked: true)
        try! fm.copyItem(at: c, to: a)
        let again = lib.importFolder(root)
        expect(again.added == 1 && lib.likedPaths() == [c.path], "\(again)")
    }
}
