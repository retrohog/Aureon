import Combine
import Foundation

// The sleep timer: pauses after a time, or at the end of the song or album. The samples are never scaled; the optional fade lowers the output device's
// own volume, only ever downwards, gives up as soon as the volume is changed by anyone else, and puts the old level back only once playback has paused.

enum SleepChoice: Hashable {
    case minutes(Int), endOfSong, endOfAlbum
}

/// What the timer is waiting for.
struct SleepPlan: Equatable {
    var choice: SleepChoice
    var deadline: Date?
    var track: UUID?
    var lastRemaining: Double?
    var wasLast = false

    init(choice: SleepChoice, now: Date) {
        self.choice = choice
        if case .minutes(let n) = choice { deadline = now.addingTimeInterval(Double(n) * 60) }
    }
}

/// The player as the timer sees it at one tick.
struct SleepMoment {
    var now: Date
    var playing: Bool
    /// Playback has run out or was stopped.
    var ended: Bool
    var track: UUID?
    var position: Double
    var duration: Double
    /// This song is the last one the choice covers: always for "end of song", the last of its album for "end of album".
    var lastOfRun: Bool
    var fade: Bool
}

enum SleepStep: Equatable {
    case wait
    /// The share of the starting volume to be at, 0 … 1.
    case fade(Double)
    /// Time to pause; `overdue` is how long ago it should have happened (a Mac that was asleep wakes up late).
    case stop(overdue: Double)
}

enum SleepRule {
    static let fadeSeconds = 30.0
    /// A song that changes with less than this left ran out (a crossfade starts the next one early); with more left, someone skipped.
    static let ranOutWindow = 15.0

    static func step(_ plan: inout SleepPlan, _ at: SleepMoment) -> SleepStep {
        if let deadline = plan.deadline {
            let remaining = deadline.timeIntervalSince(at.now)
            if remaining <= 0 { return .stop(overdue: -remaining) }
            if at.fade, at.playing, remaining <= fadeSeconds { return .fade(remaining / fadeSeconds) }
            return .wait
        }
        if at.ended { return .stop(overdue: 0) }
        guard let track = at.track else { return .wait }
        let remaining: Double? = at.duration > 0 ? max(0, at.duration - at.position) : nil
        if let old = plan.track, plan.wasLast, let before = plan.lastRemaining {
            if old != track, before < ranOutWindow { return .stop(overdue: 0) }
            if old == track, let remaining, before < 2, remaining > before + 5 { return .stop(overdue: 0) }      // the song started over
        }
        plan.track = track; plan.wasLast = at.lastOfRun; plan.lastRemaining = remaining
        guard at.playing, at.lastOfRun, let remaining else { return .wait }
        if remaining <= 0.3 { return .stop(overdue: 0) }
        if at.fade, remaining <= fadeSeconds { return .fade(remaining / fadeSeconds) }
        return .wait
    }

    /// Whether the song at `index` is the last of its album in the queue's order.
    static func lastOfAlbum(albums: [String], index: Int) -> Bool {
        guard albums.indices.contains(index), !albums[index].isEmpty, albums.indices.contains(index + 1) else { return true }
        return albums[index] != albums[index + 1]
    }

    /// The level to write while fading: never above where the volume already is.
    static func fadeTarget(original: Float, current: Float, level: Double) -> Float {
        let wanted = original * Float(max(0, min(1, level)))
        return min(current, wanted)
    }

    /// Whether the volume was changed by something other than the timer.
    static func wasTouched(read: Float, lastSet: Float) -> Bool { abs(read - lastSet) > 0.02 }

    /// A Mac that woke long after the time had passed is being used again: it is not put back to sleep.
    static func maySleepMac(overdue: Double) -> Bool { overdue < 120 }
}

@MainActor
final class SleepTimer: ObservableObject {
    static let shared = SleepTimer()

    @Published private(set) var choice: SleepChoice?
    @Published private(set) var deadline: Date?
    @Published var fade: Bool { didSet { save(fade, "aureon.sleep.fade") } }
    @Published var dim: Bool { didSet { save(dim, "aureon.sleep.dim") } }
    @Published var sleepMac: Bool { didSet { save(sleepMac, "aureon.sleep.mac") } }

    /// The volume while the timer is lowering it.
    private struct Fader {
        var original: Float
        var lastSet: Float
        var device: UInt32
        var lastWrite: Date
    }
    /// The time is up: waiting for the pause to happen before anything else is done.
    private struct Finishing {
        var since: Date
        var pausedSince: Date?
        var sleepMac: Bool
    }

    private var plan: SleepPlan?
    private var fader: Fader?
    private var finishing: Finishing?
    /// The volume was touched during this run: the timer leaves it alone from then on.
    private var handsOff = false
    private var idlePausedSince: Date?

    private init() {
        let d = UserDefaults.standard
        fade = d.object(forKey: "aureon.sleep.fade") as? Bool ?? true
        dim = d.object(forKey: "aureon.sleep.dim") as? Bool ?? true
        sleepMac = d.object(forKey: "aureon.sleep.mac") as? Bool ?? false
    }

    private func save(_ v: Bool, _ key: String) {
        let env = ProcessInfo.processInfo.environment
        if env["AUREON_SNAPSHOT"] == nil, env["AUREON_TESTING"] == nil { UserDefaults.standard.set(v, forKey: key) }
    }

    var isOn: Bool { choice != nil }

    /// A fade needs a volume Aureon can set on the output that is making the sound (not a Cast speaker or a room).
    func canFade(_ m: PlayerModel) -> Bool { m.hasVolume && m.zone.sinkFactory == nil && m.cast.sinkFactory == nil }

    func start(_ new: SleepChoice, _ m: PlayerModel) {
        release(m)
        finishing = nil; handsOff = false
        let p = SleepPlan(choice: new, now: Date())
        plan = p; choice = new; deadline = p.deadline
    }

    /// "Add 10 minutes": to a running timer, or a new ten-minute one.
    func addTenMinutes(_ m: PlayerModel) {
        guard var p = plan, let d = p.deadline else {
            if plan == nil { start(.minutes(10), m) }
            return
        }
        release(m)
        handsOff = false
        p.deadline = d.addingTimeInterval(600)
        plan = p; deadline = p.deadline
    }

    func cancel(_ m: PlayerModel) {
        release(m)
        finishing = nil
        plan = nil; choice = nil; deadline = nil
    }

    func setFade(_ on: Bool, _ m: PlayerModel) {
        fade = on
        if !on { release(m) }
    }

    func willQuit(_ m: PlayerModel) {
        guard fader != nil else { return }
        m.player.stop()
        release(m)
    }

    func tick(_ m: PlayerModel) {
        if finishing != nil { finish(m); return }
        guard var p = plan else { return }
        let now = Date()
        let playing = m.isActive && m.status.state == .playing
        let step = SleepRule.step(&p, moment(m, now: now, playing: playing))
        plan = p
        switch step {
        case .wait:
            restoreIfLeftPaused(m, now: now)
        case .fade(let level):
            idlePausedSince = nil
            lower(m, to: level, now: now)
        case .stop(let overdue):
            if m.isActive, m.status.state != .paused { m.player.send(.setPaused(true)) }
            finishing = Finishing(since: now, sleepMac: sleepMac && SleepRule.maySleepMac(overdue: overdue))
            plan = nil; choice = nil; deadline = nil
        }
    }

    private func moment(_ m: PlayerModel, now: Date, playing: Bool) -> SleepMoment {
        let s = m.status
        var last = true
        if plan?.choice == .endOfAlbum, m.repeatMode != .one, let i = m.items.firstIndex(where: { $0.id == s.trackID }) {
            last = SleepRule.lastOfAlbum(albums: m.items.map { $0.album }, index: i)
        }
        return SleepMoment(now: now, playing: playing, ended: s.finished, track: s.trackID, position: s.position, duration: s.duration, lastOfRun: last, fade: fade)
    }

    private func read(_ m: PlayerModel) -> Float? {
        OutputDevice(id: m.deviceID == 0 ? nil : m.deviceID)?.readVolume()
    }

    /// True while the volume is still where the timer left it, on the same output.
    private func untouched(_ f: Fader, _ m: PlayerModel) -> Bool {
        guard f.device == m.deviceID, let v = read(m) else { return false }
        return !SleepRule.wasTouched(read: v, lastSet: f.lastSet)
    }

    private func lower(_ m: PlayerModel, to level: Double, now: Date) {
        guard !handsOff, canFade(m) else { return }
        if let f = fader, now.timeIntervalSince(f.lastWrite) < 0.5 { return }
        if let f = fader, !untouched(f, m) { fader = nil; handsOff = true; return }
        guard let current = read(m) else { return }
        var f = fader ?? Fader(original: current, lastSet: current, device: m.deviceID, lastWrite: now)
        let target = SleepRule.fadeTarget(original: f.original, current: current, level: level)
        if current - target > 0.004 {
            m.setVolume(target)
            f.lastSet = read(m) ?? m.volume
        }
        f.lastWrite = now
        fader = f
    }

    /// Puts the old level back if nobody else has changed the volume since.
    private func release(_ m: PlayerModel) {
        idlePausedSince = nil
        guard let f = fader else { return }
        fader = nil
        if untouched(f, m) { m.setVolume(f.original) } else { handsOff = true }
    }

    /// Paused by hand in the middle of a fade: the level comes back once the pause has held.
    private func restoreIfLeftPaused(_ m: PlayerModel, now: Date) {
        guard fader != nil, !m.isActive || m.status.state == .paused else { idlePausedSince = nil; return }
        guard let since = idlePausedSince else { idlePausedSince = now; return }
        if now.timeIntervalSince(since) >= 1 { release(m) }
    }

    private func finish(_ m: PlayerModel) {
        guard var f = finishing else { return }
        let now = Date()
        if !m.isActive || m.status.state == .paused {
            let since = f.pausedSince ?? now
            f.pausedSince = since; finishing = f
            guard now.timeIntervalSince(since) >= 1 else { return }
            finishing = nil
            release(m)
            if f.sleepMac { Self.sleepTheMac() }
        } else if f.pausedSince != nil {
            finishing = nil                 // playing again already: someone is there
            release(m)
        } else if now.timeIntervalSince(f.since) > 10 {
            finishing = nil; fader = nil    // the pause never came: the volume stays low rather than jumping up over the music
        }
    }

    private static func sleepTheMac() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["sleepnow"]
        try? p.run()
    }
}
