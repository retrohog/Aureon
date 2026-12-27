import Foundation
import Combine

struct EffectsPreset: Codable, Equatable, Identifiable {
    var name: String
    var setup: EffectsSettings
    var id: String { name }

    private init(_ name: String, _ change: (inout EffectsSettings) -> Void) {
        var s = EffectsSettings()
        change(&s)
        self.name = name; setup = s
    }
    init(name: String, setup: EffectsSettings) { self.name = name; self.setup = setup }

    static let builtIn: [EffectsPreset] = [
        EffectsPreset("Slowed + reverb") { s in
            s.adjust(.speed, "speed", 0.85); s.adjust(.speed, "lock", 0)
            s.choose(.hall); s.adjust(.reverb, "amount", 40)
        },
        EffectsPreset("Sped up") { s in s.adjust(.speed, "speed", 1.2); s.adjust(.speed, "lock", 0) },
        EffectsPreset("8D") { s in s[.eightD].on = true },
        EffectsPreset("Concert hall") { s in s.choose(.hall); s.adjust(.reverb, "amount", 35) },
        EffectsPreset("Live in a stadium") { s in s.choose(.stadium); s.adjust(.reverb, "amount", 35); s.adjust(.bass, "gain", 3) },
        EffectsPreset("Late night") { s in s[.night].on = true },
        EffectsPreset("Old record") { s in s[.vinyl].on = true; s[.tape].on = true },
        EffectsPreset("Lo-fi") { s in s[.lofi].on = true; s[.tape].on = true; s.adjust(.vinyl, "amount", 15) },
        EffectsPreset("Warm tubes") { s in s.adjust(.tube, "amount", 30); s.adjust(.tube, "warm", 60) },
        EffectsPreset("Bass boost") { s in s.adjust(.bass, "gain", 6) },
    ]
}

extension EffectsSettings {
    /// Changing a control of an effect that is off switches it on.
    mutating func adjust(_ kind: EffectKind, _ control: String, _ value: Double) {
        self[kind].values[control] = value
        self[kind].on = true
    }

    mutating func reset(_ kind: EffectKind) {
        self[kind].values = [:]
        if kind == .reverb { space = .hall }
    }

    /// One place up (-1) or down (+1) among the effects that can be moved.
    mutating func shift(_ kind: EffectKind, by step: Int) {
        let order = items.map(\.kind).filter(\.ordered)
        guard let i = order.firstIndex(of: kind), order.indices.contains(i + step) else { return }
        drag(kind, over: order[i + step])
    }

    /// A row dragged over another takes its place.
    mutating func drag(_ kind: EffectKind, over other: EffectKind) {
        let order = items.map(\.kind).filter(\.ordered)
        guard kind != other, let i = order.firstIndex(of: kind), let j = order.firstIndex(of: other) else { return }
        if i > j { move(kind, before: other) }
        else { move(kind, before: j + 1 < order.count ? order[j + 1] : nil) }
    }

    /// The short value under a name in the list.
    func summary(_ kind: EffectKind) -> String {
        let state = self[kind], first = kind.controls[0]
        let value = first.text(state[first.id])
        guard kind == .reverb else { return value }
        let file = irPath.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        return (space == .own ? file ?? space.title : space.title) + ", " + value
    }
}

/// The general setup, the albums that have their own, and the saved presets.
struct EffectsBook: Codable, Equatable {
    var general = EffectsSettings()
    var albums: [String: EffectsSettings] = [:]
    var presets: [EffectsPreset] = []

    static func albumKey(releaseID: String?, artist: String, album: String) -> String? {
        if let releaseID { return "id:" + releaseID }
        return album.isEmpty ? nil : "text:" + artist.lowercased() + "\n" + album.lowercased()
    }

    /// The album whose own setup is in use while `album` plays; nil for the general one.
    func slot(for album: String?) -> String? { album.flatMap { albums[$0] == nil ? nil : $0 } }

    func setup(for album: String?) -> EffectsSettings { slot(for: album).flatMap { albums[$0] } ?? general }

    mutating func write(_ s: EffectsSettings, slot: String?) {
        if let slot { albums[slot] = s } else { general = s }
    }

    mutating func record(_ s: EffectsSettings, album: String?) { write(s, slot: slot(for: album)) }

    /// On: the album keeps `current`, and everything else goes back to `before`. Off: the album follows the general setup again.
    mutating func setOnly(_ on: Bool, album: String, current: EffectsSettings, before: EffectsSettings) {
        if on { albums[album] = current; general = before }
        else { albums[album] = nil }
    }

    mutating func save(_ name: String, _ s: EffectsSettings) {
        let p = EffectsPreset(name: name, setup: s)
        if let i = presets.firstIndex(where: { $0.name == name }) { presets[i] = p } else { presets.append(p) }
    }
}

// MARK: model

/// Which effects setup is in use. Kept in the settings, not in the music library.
@MainActor
final class EffectsModel: ObservableObject {
    /// What a notice needs to take a change back.
    struct Undo: Equatable { var setup: EffectsSettings; var slot: String? }
    static let key = "aureon.effects"

    @Published private(set) var book = EffectsBook()
    /// The playing album, if there is one.
    @Published private(set) var album: String?
    @Published var selected = EffectKind.reverb
    /// Speed and pitch as the sliders stand, before they are applied: each change reads the file again.
    @Published private(set) var pending: [String: Double] = [:]
    /// The general setup as it was when this album started.
    private var before = EffectsSettings()
    private var followed = false
    private var wait: DispatchWorkItem?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let d = defaults.data(forKey: Self.key), let b = try? JSONDecoder().decode(EffectsBook.self, from: d) { book = b }
        before = book.general
    }

    private func save() {
        guard ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil else { return }
        defaults.set(try? JSONEncoder().encode(book), forKey: Self.key)
    }

    var slot: String? { book.slot(for: album) }
    var onlyThisAlbum: Bool { slot != nil }

    /// The setup to put in place when the playing album has changed, else nil.
    func follow(_ new: String?) -> EffectsSettings? {
        guard !followed || new != album else { return nil }
        followed = true
        cancelPending()
        album = new; before = book.general
        return book.setup(for: new)
    }

    func record(_ s: EffectsSettings) {
        var b = book
        b.record(s, album: album)
        if b != book { book = b; save() }
    }

    /// Returns the setup now in use.
    func setOnly(_ on: Bool, current: EffectsSettings) -> EffectsSettings {
        guard let album else { return current }
        book.setOnly(on, album: album, current: current, before: before); save()
        return book.setup(for: album)
    }

    /// Returns the setup now in use.
    func restore(_ u: Undo) -> EffectsSettings {
        cancelPending()
        book.write(u.setup, slot: u.slot); save()
        return book.setup(for: album)
    }

    func savePreset(_ name: String, _ s: EffectsSettings) { book.save(name, s); save() }
    func deletePreset(_ name: String) { book.presets.removeAll { $0.name == name }; save() }

    /// Holds a speed or pitch value until the slider has rested.
    func hold(_ control: String, _ value: Double, apply: @escaping ([String: Double]) -> Void) {
        pending[control] = value
        wait?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let values = self.pending
                self.pending = [:]
                apply(values)
            }
        }
        wait = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func cancelPending() {
        wait?.cancel(); wait = nil
        if !pending.isEmpty { pending = [:] }
    }
}
