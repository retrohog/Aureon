import Foundation

// Each output remembers how it is used: exclusive access, following the track's rate, DSD, upsampling, headphone correction and the volume limit. The profile
// loads when the output is chosen or plugged in, and every change made while it is in use is kept in it.

struct DACProfile: Codable, Equatable {
    var exclusive = false
    var followRate = true
    var dsd = DSDSettings()
    var dsdOutput = DSDOutputSettings()
    var upsampling = UpsamplingSettings()
    var headphoneEQ = HeadphoneEQSettings()
    var volumeLimit: Float = 1
    /// Move the music here when this output is plugged in.
    var takesOver = false

    /// The profile of an output that has none yet: as things are now, but without DoP. An output that does not understand it plays it as loud noise, so it is
    /// switched on by hand for each one.
    func fresh(external: Bool) -> DACProfile {
        var p = self
        p.dsd.mode = .pcm; p.dsdOutput.enabled = false; p.takesOver = external
        return p
    }
}

enum DACProfiles {
    static let key = "aureon.dacProfiles"

    static func load(_ d: UserDefaults = .standard) -> [String: DACProfile] {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode([String: DACProfile].self, from: $0) } ?? [:]
    }
    static func save(_ profiles: [String: DACProfile], _ d: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(profiles) { d.set(data, forKey: key) }
    }

    /// The output that has just been plugged in and should take the music, if there is one.
    static func returning(before: [String], found: [String], inUse: String, profiles: [String: DACProfile]) -> String? {
        guard !before.isEmpty else { return nil }
        return found.first { !$0.isEmpty && $0 != inUse && !before.contains($0) && profiles[$0]?.takesOver == true }
    }
}
