import Foundation

/// The effects a listener can switch on. The raw values are saved, so they must not change.
enum EffectKind: String, Codable, CaseIterable, Identifiable {
    case reverb, bass, tube, tape, vinyl, lofi, radio, echo, chorus, eightD, wide, night, speed
    var id: String { rawValue }

    var title: String {
        switch self {
        case .reverb: "Reverb"
        case .bass: "Bass boost"
        case .tube: "Tube"
        case .tape: "Tape"
        case .vinyl: "Vinyl"
        case .lofi: "Lo-fi"
        case .radio: "Old radio"
        case .echo: "Echo"
        case .chorus: "Chorus"
        case .eightD: "8D"
        case .wide: "Wide stereo"
        case .night: "Night mode"
        case .speed: "Speed and pitch"
        }
    }

    /// The first control is the one shown in the list.
    var controls: [EffectControl] {
        switch self {
        case .reverb: [.percent("amount", "Amount", 28), .init("length", "Length", 0.2...8, 0.1, 2.1, .seconds), .percent("bright", "Brightness", 60),
                       .init("delay", "Delay before", 0...120, 1, 22, .ms), .init("low", "Keep bass dry", 20...400, 5, 150, .hz)]
        case .bass: [.init("gain", "Boost", 0...12, 0.5, 4, .db), .init("low", "Below", 40...200, 5, 90, .hz)]
        case .tube: [.percent("amount", "Drive", 25), .percent("warm", "Warmth", 40)]
        case .tape: [.percent("amount", "Saturation", 30), .percent("wow", "Wow and flutter", 20), .percent("hiss", "Hiss", 0)]
        case .vinyl: [.percent("amount", "Crackle", 30), .percent("wear", "Wear", 25), .percent("wow", "Warp", 15)]
        case .lofi: [.percent("amount", "Amount", 45), .init("bits", "Bits", 4...16, 1, 11, .plain), .init("rate", "Sample rate", 4...44, 1, 16, .khz)]
        case .radio: [.percent("amount", "Amount", 80), .percent("noise", "Static", 15)]
        case .echo: [.percent("amount", "Amount", 30), .init("time", "Time", 60...1200, 5, 375, .ms), .init("repeats", "Repeats", 0...90, 1, 40, .percent)]
        case .chorus: [.percent("amount", "Amount", 40), .init("rate", "Rate", 0.1...4, 0.1, 0.8, .hzFine)]
        case .eightD: [.percent("amount", "Amount", 80), .init("time", "One round", 4...30, 0.5, 10, .seconds)]
        case .wide: [.init("amount", "Width", 0...200, 1, 140, .percent), .init("low", "Keep bass centred", 20...300, 5, 120, .hz)]
        case .night: [.percent("amount", "Amount", 60), .init("lift", "Lift quiet parts", 0...12, 0.5, 6, .db)]
        case .speed: [.init("speed", "Speed", 0.5...1.5, 0.01, 1, .times), .init("pitch", "Pitch", -12...12, 0.5, 0, .semitones), .init("lock", "Keep the pitch", 0...1, 1, 1, .toggle)]
        }
    }

    /// Speed changes how the file is read, so it cannot be moved among the others.
    var ordered: Bool { self != .speed }
}

struct EffectControl: Identifiable {
    enum Unit { case percent, seconds, ms, hz, hzFine, khz, db, plain, times, semitones, toggle }
    let id: String
    let title: String
    let range: ClosedRange<Double>
    let step: Double
    let initial: Double
    let unit: Unit

    init(_ id: String, _ title: String, _ range: ClosedRange<Double>, _ step: Double, _ initial: Double, _ unit: Unit) {
        self.id = id; self.title = title; self.range = range; self.step = step; self.initial = initial; self.unit = unit
    }
    static func percent(_ id: String, _ title: String, _ initial: Double) -> EffectControl { .init(id, title, 0...100, 1, initial, .percent) }

    func text(_ v: Double) -> String {
        switch unit {
        case .percent: "\(Int(v.rounded()))%"
        case .seconds: String(format: "%.1f s", v)
        case .ms: "\(Int(v.rounded())) ms"
        case .hz: "\(Int(v.rounded())) Hz"
        case .hzFine: String(format: "%.1f Hz", v)
        case .khz: "\(Int(v.rounded())) kHz"
        case .db: String(format: "%+.1f dB", v)
        case .plain: "\(Int(v.rounded()))"
        case .times: String(format: "%.2f×", v)
        case .semitones: v == 0 ? "0" : String(format: "%+.1f", v)
        case .toggle: v >= 0.5 ? "On" : "Off"
        }
    }
}

enum ReverbSpace: String, Codable, CaseIterable, Identifiable {
    case room, club, hall, church, stadium, plate, own
    var id: String { rawValue }
    var title: String {
        switch self {
        case .room: "Room"
        case .club: "Club"
        case .hall: "Hall"
        case .church: "Church"
        case .stadium: "Stadium"
        case .plate: "Plate"
        case .own: "Open your own"
        }
    }
    /// What the sliders move to when this space is chosen.
    var values: [String: Double] {
        switch self {
        case .room: ["length": 0.5, "bright": 65, "delay": 4]
        case .club: ["length": 0.9, "bright": 45, "delay": 10]
        case .hall: ["length": 2.1, "bright": 60, "delay": 22]
        case .church: ["length": 4.5, "bright": 45, "delay": 35]
        case .stadium: ["length": 3.2, "bright": 35, "delay": 85]
        case .plate: ["length": 1.6, "bright": 85, "delay": 0]
        case .own: [:]
        }
    }
}

struct EffectState: Codable, Equatable, Identifiable {
    var kind: EffectKind
    var on = false
    var values: [String: Double] = [:]
    var id: EffectKind { kind }

    /// The set value inside its range, else the starting value.
    subscript(_ control: String) -> Double {
        get {
            guard let c = kind.controls.first(where: { $0.id == control }) else { return 0 }
            guard let v = values[control], v.isFinite else { return c.initial }
            return min(max(v, c.range.lowerBound), c.range.upperBound)
        }
        set { values[control] = newValue }
    }
}

struct EffectsSettings: Codable, Equatable {
    /// Every kind once, in the order the sound passes through them.
    private(set) var items = EffectKind.allCases.map { EffectState(kind: $0) }
    var space = ReverbSpace.hall
    /// The impulse response used by `ReverbSpace.own`.
    var irPath: String?

    init() {}

    private enum Keys: String, CodingKey { case items, space, irPath }
    /// A kind this version does not know is dropped, and one the file does not have is added.
    private struct Saved: Decodable {
        var state: EffectState?
        init(from d: Decoder) throws { state = try? EffectState(from: d) }
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        space = (try? c.decodeIfPresent(ReverbSpace.self, forKey: .space)) ?? space
        irPath = try c.decodeIfPresent(String.self, forKey: .irPath)
        var found: [EffectState] = []
        for s in try c.decodeIfPresent([Saved].self, forKey: .items) ?? [] {
            if let s = s.state, !found.contains(where: { $0.kind == s.kind }) { found.append(s) }
        }
        for s in items where !found.contains(where: { $0.kind == s.kind }) { found.append(s) }
        items = found.filter(\.kind.ordered) + found.filter { !$0.kind.ordered }
    }

    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Keys.self)
        try c.encode(items, forKey: .items); try c.encode(space, forKey: .space); try c.encodeIfPresent(irPath, forKey: .irPath)
    }

    subscript(_ kind: EffectKind) -> EffectState {
        get { items.first { $0.kind == kind } ?? EffectState(kind: kind) }
        set { if let i = items.firstIndex(where: { $0.kind == kind }) { items[i] = newValue } }
    }

    /// The effects that run on the live sound, in order.
    var live: [EffectState] { items.filter { $0.on && $0.kind.ordered } }
    var anyLive: Bool { !live.isEmpty }

    mutating func move(_ kind: EffectKind, before other: EffectKind?) {
        guard kind.ordered, kind != other, let i = items.firstIndex(where: { $0.kind == kind }) else { return }
        let s = items.remove(at: i)
        items.insert(s, at: items.firstIndex { $0.kind == (other ?? .speed) } ?? items.count)
    }

    mutating func choose(_ space: ReverbSpace) {
        self.space = space
        self[.reverb].values.merge(space.values) { $1 }
        self[.reverb].on = true
    }

    mutating func allOff() { for i in items.indices { items[i].on = false } }

    /// How the file is read: 1, 0 and true leave it as it is.
    var speed: PlaybackSpeed {
        let s = self[.speed]
        return s.on ? PlaybackSpeed(ratio: s["speed"], semitones: s["pitch"], keepsPitch: s["lock"] >= 0.5) : PlaybackSpeed()
    }
}

struct PlaybackSpeed: Equatable {
    var ratio = 1.0
    var semitones = 0.0
    var keepsPitch = true
    var isNormal: Bool { ratio == 1 && semitones == 0 }
}
