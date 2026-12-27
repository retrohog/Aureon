import Foundation

struct GearHeadphone: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var profile: HeadphoneProfile?
}

enum GearPick: Hashable { case dac(String), headphone(UUID), speakers }

/// The person's own equipment. Kept in the settings, not in the music library.
@MainActor
final class GearStore: ObservableObject {
    private struct Stored: Codable { var headphones: [GearHeadphone]; var savedEQ: [String: String] }
    static let key = "aureon.gear"

    @Published private(set) var headphones: [GearHeadphone] = []
    /// The name of the EQ last saved into a DAC, by the DAC's device uid.
    @Published private(set) var savedEQ: [String: String] = [:]
    @Published private(set) var pick: GearPick?
    @Published var dacs: [String: ConnectedDAC] = [:]
    @Published var note: String?
    @Published var failure: String?
    @Published var saving = false
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let d = defaults.data(forKey: Self.key), let s = try? JSONDecoder().decode(Stored.self, from: d) { headphones = s.headphones; savedEQ = s.savedEQ }
    }

    private func save() {
        guard ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] == nil else { return }
        defaults.set(try? JSONEncoder().encode(Stored(headphones: headphones, savedEQ: savedEQ)), forKey: Self.key)
    }

    /// First use: the headphone EQ already in use becomes the first headphone. Never again after that, so a removed one stays removed.
    func seed(current: HeadphoneProfile?) {
        guard defaults.data(forKey: Self.key) == nil, headphones.isEmpty, let p = current else { return }
        add(name: p.name, profile: p)
    }

    @discardableResult
    func add(name: String, profile: HeadphoneProfile?) -> UUID {
        let h = GearHeadphone(name: name, profile: profile)
        headphones.append(h); save()
        return h.id
    }

    func setProfile(_ p: HeadphoneProfile, for id: UUID) {
        guard let i = headphones.firstIndex(where: { $0.id == id }) else { return }
        headphones[i].profile = p; save()
    }

    func remove(_ id: UUID) { headphones.removeAll { $0.id == id }; save() }

    func setSaved(_ name: String, output uid: String) { savedEQ[uid] = name; save() }

    func select(_ p: GearPick?) { pick = p; note = nil; failure = nil }

    nonisolated static func isOn(_ h: GearHeadphone, _ eq: HeadphoneEQSettings) -> Bool {
        eq.enabled && h.profile != nil && eq.profile == h.profile
    }
}
