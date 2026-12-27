import AppKit
import MediaPlayer

// The media keys, headphone buttons and the Now Playing panel of macOS, and the one place where the system's requests reach the player.

/// The system features are started once by the window and then follow the player's ten-times-a-second tick. Nothing runs under tests or snapshots.
@MainActor
enum SystemFeatures {
    private(set) static var running = false

    static func start(_ m: PlayerModel) {
        let env = ProcessInfo.processInfo.environment
        guard !running, env["AUREON_SNAPSHOT"] == nil, env["AUREON_TESTING"] == nil else { return }
        running = true
        SystemNowPlaying.shared.attach()
        GlobalHotkeys.shared.start()
        UpdateChecker.shared.checkAtLaunch()
    }

    static func tick(_ m: PlayerModel) {
        guard running else { return }
        SleepTimer.shared.tick(m)
        SystemNowPlaying.shared.sync(m)
        UpdateChecker.shared.checkIfDue()
    }

    static func willQuit(_ m: PlayerModel) {
        guard running else { return }
        SleepTimer.shared.willQuit(m)
    }
}

/// What a media key, a global shortcut or an aureon:// link can ask for. All of it goes through the same calls as the on-screen controls.
@MainActor
enum SystemActions {
    /// The DJ console has the output while it is open, so these leave it alone.
    private static var player: PlayerModel? {
        guard let m = AppDelegate.model, !m.djMode else { return nil }
        return m
    }

    static func play() {
        guard let m = player else { return }
        if !m.isActive { m.togglePlay() } else { m.player.send(.setPaused(false)) }
    }

    static func pause() {
        guard let m = player, m.isActive else { return }
        m.player.send(.setPaused(true))
    }

    static func toggle() { player?.togglePlay() }
    static func next() { player?.player.send(.next) }
    static func previous() { player?.player.send(.previous) }

    static func seek(to seconds: Double) {
        guard let m = player, m.isActive, seconds.isFinite else { return }
        m.player.send(.seekTo(max(0, seconds)))
    }
}

/// What the system panel was last told.
struct NowPlayingSnapshot: Equatable {
    var track: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var paused: Bool
    var advancing: Bool
    var live: Bool
    var artwork: String
    var speed = 1.0
}

struct NowPlayingWrite: Equatable {
    var info: NowPlayingSnapshot
    var position: Double
    var time: Double

    /// The panel counts the seconds itself, so it is written only when something changed or the position is not where it would have counted to.
    static func isNeeded(last: NowPlayingWrite?, next: NowPlayingWrite, tolerance: Double = 2) -> Bool {
        guard let last, last.info == next.info else { return true }
        if next.info.live { return false }
        let expected = last.position + (last.info.advancing ? (next.time - last.time) * last.info.speed : 0)
        return abs(next.position - expected) > tolerance
    }
}

@MainActor
final class SystemNowPlaying {
    static let shared = SystemNowPlaying()
    private var attached = false
    private var last: NowPlayingWrite?

    enum Command { case play, pause, toggle, next, previous }

    func attach() {
        guard !attached else { return }
        attached = true
        let c = MPRemoteCommandCenter.shared()
        let pairs: [(MPRemoteCommand, Command)] = [(c.playCommand, .play), (c.pauseCommand, .pause), (c.togglePlayPauseCommand, .toggle),
                                                   (c.nextTrackCommand, .next), (c.previousTrackCommand, .previous)]
        for (command, action) in pairs {
            command.isEnabled = true
            _ = command.addTarget(handler: Self.handler(action))
        }
        c.changePlaybackPositionCommand.isEnabled = true
        _ = c.changePlaybackPositionCommand.addTarget(handler: Self.positionHandler())
    }

    // The system calls these away from the main thread, so they are made outside the main actor and hop to it.
    private nonisolated static func handler(_ command: Command) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { SystemNowPlaying.perform(command) } }
            return .success
        }
    }

    private nonisolated static func positionHandler() -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = e.positionTime
            DispatchQueue.main.async { MainActor.assumeIsolated { SystemActions.seek(to: seconds) } }
            return .success
        }
    }

    private nonisolated static func artwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private static func perform(_ command: Command) {
        switch command {
        case .play: SystemActions.play()
        case .pause: SystemActions.pause()
        case .toggle: SystemActions.toggle()
        case .next: SystemActions.next()
        case .previous: SystemActions.previous()
        }
    }

    /// Called from the player's tick.
    func sync(_ m: PlayerModel) {
        guard attached else { return }
        let status = m.status
        guard !m.djMode, m.isActive, status.state != .idle, let item = m.current, let display = m.focusDisplay else { clear(); return }
        let heroIsCurrent = m.hero.image != nil && m.hero.token.hasPrefix(item.id.uuidString)
        let image = heroIsCurrent ? m.hero.image : item.thumb
        let art = heroIsCurrent ? m.hero.token : (item.thumb == nil ? "" : "thumb " + item.id.uuidString)
        let info = NowPlayingSnapshot(track: item.id.uuidString, title: display.title, artist: display.artist, album: item.album,
                                      duration: item.isStream ? 0 : status.duration, paused: status.state == .paused,
                                      advancing: status.state == .playing, live: item.isStream, artwork: art, speed: status.speed)
        let next = NowPlayingWrite(info: info, position: status.position, time: ProcessInfo.processInfo.systemUptime)
        guard NowPlayingWrite.isNeeded(last: last, next: next) else { return }
        last = next
        write(next, image: image)
    }

    private func write(_ w: NowPlayingWrite, image: NSImage?) {
        var d: [String: Any] = [MPMediaItemPropertyTitle: w.info.title, MPMediaItemPropertyArtist: w.info.artist, MPMediaItemPropertyAlbumTitle: w.info.album]
        d[MPNowPlayingInfoPropertyPlaybackRate] = w.info.advancing ? w.info.speed : 0.0
        d[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        d[MPNowPlayingInfoPropertyIsLiveStream] = w.info.live
        if !w.info.live {
            d[MPMediaItemPropertyPlaybackDuration] = w.info.duration
            d[MPNowPlayingInfoPropertyElapsedPlaybackTime] = w.position
        }
        if let image, image.size.width > 0, image.size.height > 0 { d[MPMediaItemPropertyArtwork] = Self.artwork(image) }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = d
        center.playbackState = w.info.paused ? .paused : .playing
    }

    private func clear() {
        guard last != nil else { return }
        last = nil
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }
}
