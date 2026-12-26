import Foundation

private func importPageSource() {
    func source(_ text: String) -> String? { PlaylistImportPage.source(Data(text.utf8)) }
    expect(source("{\"playlists\":[]}") == "Spotify" && source("Track URI,Track Name\nspotify:track:1,One") == "Spotify", "Spotify files")
    expect(source("<?xml version=\"1.0\"?><plist/>") == "Apple Music" && source("bplist00") == "Apple Music", "library files")
    expect(source("#EXTM3U\na.flac") == nil && source("A - One") == nil && source("title,artist\nOne,A") == nil, "no service named")
}

private func importPageVersions() {
    expect(PlaylistImportPage.versionNote(title: "So What", album: "Kind of Blue") == "Studio version found", "studio")
    expect(PlaylistImportPage.versionNote(title: "So What (Live)", album: "") == "Another version found", "live title")
    expect(PlaylistImportPage.versionNote(title: "So What", album: "Live at the Club") == "Another version found", "live album")
}

func playlistImportPageTests() -> [(String, TestFn)] {
    [("import.page.source", importPageSource), ("import.page.version", importPageVersions)]
}
