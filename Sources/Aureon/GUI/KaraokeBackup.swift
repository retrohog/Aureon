import SwiftUI
import CoreAudio

/// "Sing with backup": listens to the microphone and gives the song to the artist whenever the singer stops.
@MainActor
final class KaraokeBackup: ObservableObject {
    static let shared = KaraokeBackup()
    nonisolated static let delayKey = "aureon.karaoke.steps"

    @Published private(set) var on = false
    @Published private(set) var carrier = SingBackup.Carrier.nobody
    @Published private(set) var message: String?
    @Published private(set) var inputs: [InputDeviceInfo] = []
    @Published private(set) var device: AudioDeviceID = 0
    /// Not published: these change many times a second and are read where they are drawn.
    private(set) var rules = SingBackup()
    private(set) var you = 0.0, artist = 0.0
    let cursor = LyricsCursor()

    private weak var model: PlayerModel?
    private var mic: KaraokeMic?
    private var timer: Timer?
    private var path: String?
    private var turn = 0

    func start(_ m: PlayerModel) {
        guard !on else { return }
        model = m; message = nil
        turn += 1
        let mine = turn
        Task {
            guard await LabShared.inputAllowed() else { message = LabShared.refused; return }
            // the page may have been left while the system was asking
            guard mine == turn, !on, AddonNav.shared.page == .karaoke else { return }
            inputs = InputDeviceInfo.all()
            guard let input = KaraokeMic.preferred(inputs) else { message = "No microphone found. Connect one, then try again."; return }
            guard open(input) else { return }
            on = true
            path = m.focusItem?.path
            m.player.vocals.stays = true
            KaraokePlugStore.shared.drag(to: 0, m)
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    func stop() {
        turn += 1
        guard on else { return }
        on = false
        timer?.invalidate(); timer = nil
        mic?.stop(); mic = nil
        rules.reset(); carrier = .nobody; you = 0; artist = 0
        if let m = model {
            m.player.vocals.stays = false
            KaraokePlugStore.shared.drag(to: 1, m)          // also forgets a level still waiting for the song to be prepared
        }
    }

    func choose(_ id: AudioDeviceID) {
        guard on, id != device, let input = inputs.first(where: { $0.id == id }) else { return }
        mic?.stop(); mic = nil
        if !open(input) { let why = message; stop(); message = why }
    }

    private func open(_ input: InputDeviceInfo) -> Bool {
        let next = KaraokeMic(device: input)
        do { try next.start() }
        catch { message = "The microphone did not open. Connect another one, then try again."; return false }
        mic = next; device = input.id
        return true
    }

    private func tick() {
        guard on, let m = model, let mic else { return }
        guard let item = m.focusItem else { stop(); return }
        let heard = mic.reading
        if heard.lost {
            stop(); message = "The microphone was disconnected. Press Sing with backup to carry on."
            return
        }
        let store = KaraokePlugStore.shared
        if item.path != path {
            path = item.path
            rules.reset()
            store.drag(to: 0, m)
        }

        let now = cursor.clock.now()
        var due = true                                   // without timed words the artist may step in anywhere
        var at: (line: Int, word: Int)?
        let service = LyricsService.shared
        if service.request?.path == item.path, case .ready = service.phase, let l = service.lyrics, l.synced {
            due = false
            if let i = l.activeIndex(at: now), !l.lines[i].isBreak {
                let words = KaraokeFill.words(l.lines[i], end: l.end(ofLine: i), ends: l.wordEnds(ofLine: i))
                if let w = words.lastIndex(where: { now >= $0.start }), now < words[w].end { due = true; at = (i, w) }
            }
        }

        let delay = SingDelay(rawValue: UserDefaults.standard.string(forKey: Self.delayKey) ?? "") ?? .moment
        let next = rules.step(now: now, singing: heard.singing, due: due, delay: delay.seconds)
        // the artist can only be said to step in when the voice is really being taken out of this song
        let works = m.status.vocalsActive && store.plug.wish == nil
        if let at { rules.mark(line: at.line, word: at.word, artist: works) }
        if store.plug.wish == nil {
            let level: Float = next == .artist ? 1 : 0
            if m.vocalLevel != level { m.vocalLevel = level }
        }
        let shown: SingBackup.Carrier = next == .artist && !works ? .nobody : next
        if shown != carrier { carrier = shown }
        you += ((heard.singing ? max(0.35, Double(heard.level)) : Double(heard.level) * 0.3) - you) * 0.35
        artist += ((shown == .artist ? 1 : 0) - artist) * 0.2
    }
}
