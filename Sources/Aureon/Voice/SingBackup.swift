import Foundation

/// How long after the singer stops the artist steps in.
enum SingDelay: String, CaseIterable {
    case atOnce, moment, never
    var seconds: Double? {
        switch self {
        case .atOnce: return 0.25
        case .moment: return 1.0
        case .never: return nil
        }
    }
    var title: String {
        switch self {
        case .atOnce: return "Right away"
        case .moment: return "After a moment"
        case .never: return "Never"
        }
    }
}

/// Who carries the song while somebody sings along, and who sang which word. Plain values, so it can be tested.
struct SingBackup {
    enum Carrier: Equatable { case nobody, you, artist }

    private(set) var carrier = Carrier.nobody
    /// Lyric line, then word, then who carried it.
    private(set) var sung: [Int: [Int: Carrier]] = [:]
    private var last: Double?
    private var lastSang: Double?
    private var dueSince: Double?
    private var singing = false

    /// `now` is song time; `due` says a lyric word is being sung right now; `delay` nil means the artist never steps in.
    mutating func step(now: Double, singing: Bool, due: Bool, delay: Double?) -> Carrier {
        // the carried-forward playhead may step back a few milliseconds when the player reports again: that is not a jump
        if let last, now < last - 0.25 || now - last > 1 { reset() }
        last = now
        self.singing = singing
        if !due { dueSince = nil } else if dueSince == nil { dueSince = now }
        if singing { carrier = .you; lastSang = now }
        else if let since = dueSince {
            if let delay {
                if now - max(since, lastSang ?? since) >= delay - 1e-9 { carrier = .artist }
            } else { carrier = .nobody }
        }
        return carrier
    }

    /// Notes who has the word being sung. A word you sang stays yours. `artist` is false when the artist's voice cannot be taken out.
    mutating func mark(line: Int, word: Int, artist: Bool) {
        if singing { sung[line, default: [:]][word] = .you }
        else if carrier == .artist, artist, sung[line]?[word] == nil { sung[line, default: [:]][word] = .artist }
    }

    func who(line: Int, word: Int) -> Carrier { sung[line]?[word] ?? .nobody }

    mutating func reset() { self = SingBackup() }
}
