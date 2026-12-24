import SwiftUI

/// Follow and Play latest, on a show's page.
struct ShowActions: View {
    @EnvironmentObject var pod: PodcastModel
    let show: PodcastShow

    var body: some View {
        let following = pod.shelf.isFollowing(show.id)
        HStack(spacing: 8) {
            RuleButton(title: "Play latest", symbol: "play.fill", filled: true) { pod.playLatest() }
                .disabled(pod.feed?.episodes.isEmpty != false)
            RuleButton(title: following ? "Following" : "Follow", symbol: following ? "checkmark" : "plus") { pod.toggleFollow(show) }
        }
    }
}

private struct PodcastEmpty: View {
    let text: String
    var body: some View {
        Text(text).foregroundStyle(Brand.inkSecondary).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 48)
    }
}

struct YourShows: View {
    @EnvironmentObject var pod: PodcastModel

    var body: some View {
        let shows = pod.shelf.followed
        if shows.isEmpty {
            PodcastEmpty(text: "Open a show and press Follow, or right-click it, to keep it here.")
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
                ForEach(shows) { ShowCard(show: $0) }
            }
        }
    }
}

/// Liked, downloaded and half-heard episodes.
struct SavedEpisodes: View {
    @EnvironmentObject var pod: PodcastModel
    @EnvironmentObject var c: CollectionsModel

    private var saved: [ShelfEpisode] {
        pod.shelf.allEpisodes
            .filter { $0.explicit || $0.position > 0 || c.isLiked($0.path) }
            .sorted { $0.touched > $1.touched }
    }

    var body: some View {
        let list = saved
        VStack(alignment: .leading, spacing: 8) {
            if let e = pod.episodeError { Text(e).font(Typo.callout).foregroundStyle(Brand.caution) }
            if list.isEmpty {
                PodcastEmpty(text: "Like or download an episode, or leave one half heard, and it waits here.")
            } else {
                LazyVStack(spacing: 2) {
                    ForEach(list, id: \.key) { e in EpisodeRow(ep: e.episode, show: e.asShow, showName: true) }
                }
            }
        }
    }
}

extension ShelfEpisode {
    var episode: PodcastEpisode { PodcastEpisode(id: guid, title: title, summary: "", date: date, duration: duration, audioURL: audio, bytes: size, image: artwork) }
    var asShow: PodcastShow { PodcastShow(id: showID, name: show, artist: "", artwork: artwork, feedURL: feed, genre: nil) }
}

struct EpisodeRow: View {
    @EnvironmentObject var pod: PodcastModel
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var c: CollectionsModel
    let ep: PodcastEpisode
    let show: PodcastShow
    var showName = false
    @StateObject private var hover = Box(false)

    var body: some View {
        let path = pod.path(for: ep, of: show)
        let playing = m.current?.path == path && m.isActive
        let downloaded = pod.onDisk.contains(PodcastDownloader.key(ep.audioURL))
        HStack(alignment: .top, spacing: 12) {
            EpisodePlayButton(playing: playing, paused: m.status.state != .playing, opening: pod.starting == path,
                              fraction: pod.downloads[path], hovering: hover.v) { tap(playing) }
            EpisodeText(ep: ep, showName: showName ? show.name : nil, played: pod.shelf.episode(path)?.played == true,
                        downloaded: downloaded, progress: playing || pod.starting != path ? pod.downloads[path] : nil)
            Spacer(minLength: 0)
            EpisodeActions(ep: ep, show: show, path: path, downloaded: downloaded, visible: hover.v)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Metrics.radius(10), style: .continuous).fill(Brand.ink.opacity(hover.v ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { tap(playing) }
        .onHover { hover.v = $0 }
        .contextMenu {
            Button("Play") { pod.play(ep, of: show) }
            EpisodeMenu(ep: ep, show: show, path: path, downloaded: downloaded)
        }
    }

    private func tap(_ playing: Bool) {
        if playing { m.togglePlay() } else { pod.play(ep, of: show) }
    }
}

private struct EpisodePlayButton: View {
    let playing: Bool, paused: Bool, opening: Bool
    let fraction: Double?
    let hovering: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(playing ? AnyShapeStyle(Brand.gradient) : AnyShapeStyle(Brand.ink.opacity(hovering ? 0.16 : 0.09))).frame(width: 34, height: 34)
                if opening && !playing { spinner }
                else { Image(systemName: playing && !paused ? "pause.fill" : "play.fill").font(Typo.sans(12, .bold)).foregroundStyle(.white) }
            }
        }
        .buttonStyle(.plain).help(opening ? "Opening…" : playing && !paused ? "Pause" : "Play")
    }

    @ViewBuilder private var spinner: some View {
        if let fraction, fraction > 0 { ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.small) }
        else { ProgressView().controlSize(.small) }
    }
}

private struct EpisodeText: View {
    let ep: PodcastEpisode
    let showName: String?
    let played: Bool
    let downloaded: Bool
    let progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(ep.title).font(Typo.sans(13, .semibold)).foregroundStyle(played ? Brand.inkSecondary : Brand.ink).lineLimit(2)
            if let showName { Text(showName).font(Typo.sans(11.5, .medium)).foregroundStyle(Brand.accent).lineLimit(1) }
            if !ep.summary.isEmpty { Text(ep.summary).font(Typo.sans(11.5)).foregroundStyle(Brand.inkSecondary).lineLimit(2) }
            details
            if let progress { ProgressView(value: min(1, max(0, progress))).progressViewStyle(.linear).controlSize(.mini).frame(maxWidth: 160).opacity(0.6) }
        }
    }

    private var details: some View {
        HStack(spacing: 8) {
            if downloaded { Image(systemName: "arrow.down.circle.fill").font(Typo.sans(10)).help("Downloaded") }
            if let d = ep.date { Text(d.formatted(date: .abbreviated, time: .omitted)).microLabel() }
            if let t = ep.duration { Text(fmtDuration(t)).microLabel() }
            if let b = ep.bytes { Text(formatBytes(b)).microLabel() }
            if played { Text("Played").microLabel() }
        }
        .foregroundStyle(Brand.inkTertiary).padding(.top, 2)
    }
}

/// The buttons that appear on hover; a liked episode keeps its heart.
private struct EpisodeActions: View {
    @EnvironmentObject var pod: PodcastModel
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var c: CollectionsModel
    let ep: PodcastEpisode
    let show: PodcastShow
    let path: String
    let downloaded: Bool
    let visible: Bool

    var body: some View {
        let liked = c.isLiked(path)
        let played = pod.shelf.episode(path)?.played == true
        HStack(spacing: 2) {
            icon(liked ? "heart.fill" : "heart", liked ? "Remove from Liked Songs" : "Like") { c.toggleLike(path: pod.remember(ep, of: show)) }
                .opacity(visible || liked ? 1 : 0)
            Group {
                icon("text.line.first.and.arrowtriangle.forward", "Play next") { if let t = pod.track(ep, of: show) { m.playNext([t]) } }
                icon("text.badge.plus", "Add to queue") { if let t = pod.track(ep, of: show) { m.addTracks([t], play: false) } }
                playlistMenu
                icon(downloaded ? "trash" : "arrow.down.circle", downloaded ? "Remove download" : "Download") {
                    if downloaded { pod.removeDownload(ep, of: show) } else { pod.download(ep, of: show) }
                }
                icon(played ? "circle" : "checkmark.circle", played ? "Mark as unplayed" : "Mark as played") { pod.setPlayed(ep, of: show, !played) }
            }
            .opacity(visible ? 1 : 0)
        }
    }

    private var playlistMenu: some View {
        Menu { PlaylistChoices(ep: ep, show: show) } label: {
            Image(systemName: "music.note.list").font(Typo.sans(12, .medium)).foregroundStyle(Brand.inkSecondary).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Add to playlist…")
    }

    private func icon(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(Typo.sans(12, .medium)).foregroundStyle(Brand.inkSecondary).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }
}

private struct PlaylistChoices: View {
    @EnvironmentObject var pod: PodcastModel
    @EnvironmentObject var c: CollectionsModel
    let ep: PodcastEpisode
    let show: PodcastShow

    var body: some View {
        Button("New Playlist…") {
            if let name = promptForText(title: "New Playlist", message: "“\(ep.title)” will be added to it.", placeholder: "Playlist name", confirm: "Create"),
               let t = pod.track(ep, of: show) { c.create(name: name, with: [t]) }
        }
        if !c.playlists.isEmpty { Divider() }
        ForEach(c.playlists) { p in
            Button(p.name) { if let t = pod.track(ep, of: show) { c.add([t], to: p.id) } }
        }
    }
}

private struct EpisodeMenu: View {
    @EnvironmentObject var pod: PodcastModel
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var c: CollectionsModel
    let ep: PodcastEpisode
    let show: PodcastShow
    let path: String
    let downloaded: Bool

    var body: some View {
        let played = pod.shelf.episode(path)?.played == true
        Button(c.isLiked(path) ? "Remove from Liked Songs" : "Like") { c.toggleLike(path: pod.remember(ep, of: show)) }
        Button("Play Next") { if let t = pod.track(ep, of: show) { m.playNext([t]) } }
        Button("Add to Queue") { if let t = pod.track(ep, of: show) { m.addTracks([t], play: false) } }
        Menu("Add to Playlist") { PlaylistChoices(ep: ep, show: show) }
        Divider()
        if downloaded { Button("Remove Download") { pod.removeDownload(ep, of: show) } }
        else { Button("Download") { pod.download(ep, of: show) } }
        Button(played ? "Mark as Unplayed" : "Mark as Played") { pod.setPlayed(ep, of: show, !played) }
    }
}
