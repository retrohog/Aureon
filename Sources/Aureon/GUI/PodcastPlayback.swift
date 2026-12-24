import SwiftUI

/// The episode being heard: where it has got to, and a resume still on its way.
struct EpisodeHeard {
    var id: UUID
    var path: String
    var waitFor: Double
    var ticks = 0
    var position = 0.0, duration = 0.0, saved = 0.0
}

extension QueueItem {
    /// Title, show and cover of an episode come from the shelf, never from the file.
    func dressed(_ shelf: PodcastShelf = .shared) -> QueueItem {
        guard PodcastPath.isPodcast(path), let e = shelf.episode(path) else { return self }
        var item = self
        item.title = e.title; item.artist = e.show; item.album = "Podcast"; item.locked = true
        item.artSource = e.artwork.map { .remote($0) } ?? .none
        return item
    }
}

extension PlayerModel {
    func loadEpisodeCover(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }), case .remote(let art) = item.artSource else { return }
        Task {
            guard let img = await RemoteImages.shared.image(art, maxPixel: 128), let i = items.firstIndex(where: { $0.id == id }) else { return }
            items[i].thumb = img
        }
    }

    /// Run on every tick: resumes an episode where it was left, saves its place as it plays, and starts its download.
    func trackEpisode() {
        let item = current
        if let h = episodeHeard, h.id != item?.id { leaveEpisode() }
        guard let item, PodcastPath.isPodcast(item.path) else { return }
        guard var h = episodeHeard else {
            let at = PodcastShelf.shared.resumePoint(item.path)
            episodeHeard = EpisodeHeard(id: item.id, path: item.path, waitFor: at)
            PodcastShelf.shared.touch(item.path)
            PodcastRegistry.shared.keep(item.path)
            if at > 0 && status.position < at - 5 { player.send(.seekTo(at)) }
            return
        }
        guard status.state == .playing || status.state == .paused, status.duration > 0 else { return }
        if h.waitFor > 0 {
            h.ticks += 1
            if status.position < h.waitFor - 5 && h.ticks < 100 { episodeHeard = h; return }
            h.waitFor = 0
        }
        h.position = status.position; h.duration = status.duration
        if abs(h.position - h.saved) >= 5 {
            PodcastShelf.shared.note(h.path, position: h.position, duration: h.duration)
            h.saved = h.position
        }
        episodeHeard = h
    }

    /// Saves the place of the episode that is stopping.
    func leaveEpisode() {
        if let h = episodeHeard, h.duration > 0 { PodcastShelf.shared.note(h.path, position: h.position, duration: h.duration) }
        episodeHeard = nil
    }

    /// Old automatic downloads are deleted; liked, playlisted and queued episodes are left alone.
    func trimEpisodes() {
        guard let store = library.store else { return }
        let queued = Set(items.map(\.path))
        Task.detached(priority: .utility) {
            PodcastRegistry.shared.trim(keeping: queued.union(store.outsidePaths()))
        }
    }

    /// Once at launch: forgets episodes nothing refers to.
    func tidyPodcasts() {
        guard let store = library.store else { return }
        let queued = Set(items.map(\.path))
        Task.detached(priority: .utility) {
            let keep = queued.union(store.outsidePaths())
            let downloaded = PodcastRegistry.shared.downloader.downloadedKeys()
            PodcastShelf.shared.prune(keeping: keep) { downloaded.contains(PodcastDownloader.key($0.audio)) }
            PodcastRegistry.shared.trim(keeping: keep)
        }
    }
}
