import Foundation

/// What the notch player is showing. Times are seconds from any steady clock, so the rules can be tested without waiting.
struct NotchMachine {
    static let hoverDelay = 0.12, leaveDelay = 0.35, announceTime = 3.0, pausedTime = 30.0

    private(set) var state = NotchState.hidden
    private(set) var isOpen = false
    private var song: String?
    private var playing = false
    private var announced: String?
    private var announceUntil: Double?
    private var pausedAt: Double?
    private var enterAt: Double?
    private var leaveAt: Double?

    var isLeaving: Bool { leaveAt != nil }

    mutating func playback(song new: String?, playing now: Bool, at t: Double) {
        guard let new else { self = NotchMachine(); return }
        if now {
            pausedAt = nil
            if new != announced { announced = new; announceUntil = t + Self.announceTime }
        } else {
            if playing { pausedAt = t }
            announceUntil = nil
        }
        song = new; playing = now
        update(at: t)
    }

    mutating func pointer(inside: Bool, at t: Double) {
        if inside {
            leaveAt = nil
            if !isOpen, state != .hidden, enterAt == nil { enterAt = t + Self.hoverDelay }
        } else {
            enterAt = nil
            if isOpen { leaveAt = t + Self.leaveDelay }
        }
    }

    mutating func click(at t: Double) {
        guard state != .hidden else { return }
        isOpen = true; enterAt = nil; leaveAt = nil
        update(at: t)
    }

    mutating func close(at t: Double) {
        isOpen = false; enterAt = nil; leaveAt = nil
        update(at: t)
    }

    mutating func update(at t: Double) {
        if let e = enterAt, t >= e { enterAt = nil; isOpen = true }
        if let l = leaveAt, t >= l { leaveAt = nil; isOpen = false }
        if let a = announceUntil, t >= a { announceUntil = nil }
        let recent = pausedAt.map { t < $0 + Self.pausedTime } ?? false
        if !recent { pausedAt = nil }
        if isOpen { state = .open }
        else if playing || recent { state = announceUntil != nil ? .announcing : .closed }
        else { state = .hidden; enterAt = nil }
    }

    /// When `update` next has something to do; nil means no timer is needed.
    var nextDeadline: Double? {
        [enterAt, leaveAt, announceUntil, pausedAt.map { $0 + Self.pausedTime }].compactMap { $0 }.min()
    }
}
