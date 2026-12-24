import Foundation

// Best version finder: for a song or album owned in more than one copy, compares what can be measured and says which copy looks best.
// The grouping is the duplicate finder's. Nothing here removes or changes a file.

/// What was measured for one copy.
struct VersionFigures: Equatable {
    var label: String               // "FLAC 24/96"
    var lossy: Bool
    var sampleRate: Double
    var bitDepth: Int
    var dr: Double?
    var lufs: Double?
    var truePeakDB: Double?
    var verdict: HiResVerdict?
    var padded = false
    var cutoffHz: Double?

    /// Bit depth and rate the copy seems to really hold.
    var realRate: Double { verdict == .upsampled ? ((cutoffHz ?? 22_050) <= 22_750 ? 44_100 : 48_000) : sampleRate }
    var realBits: Int { padded ? min(bitDepth, 16) : bitDepth }
}

struct VersionCopy: Identifiable {
    var id: String { tracks.first?.path ?? figures.label }
    var item: DuplicateItem
    var tracks: [TrackDTO]
    var figures: VersionFigures
}

enum VersionFinder {
    /// Differences in DR smaller than this are treated as the same.
    static let drStep = 2.0

    /// The copies of a group, one list of tracks each, in the group's order.
    static func copies(of g: DuplicateGroup) -> [[TrackDTO]] {
        g.kind == .album ? g.albumCopies : g.items.map { [$0.track] }
    }

    /// Figures averaged over the songs every copy has, so a bonus track does not skew them.
    static func comparable(_ copies: [[TrackDTO]]) -> [[TrackDTO]] {
        guard copies.count > 1, copies.allSatisfy({ $0.count > 1 }) else { return copies }
        let sets = copies.map { Set($0.map { DuplicateFinder.normalizedTitle($0.title) }) }
        let common = sets.dropFirst().reduce(sets[0]) { $0.intersection($1) }
        return copies.map { list in
            let shared = list.filter { common.contains(DuplicateFinder.normalizedTitle($0.title)) }
            return shared.isEmpty ? list : shared
        }
    }

    static func figures(tracks: [TrackDTO], report: HiResReport?) -> VersionFigures {
        let best = tracks.max { DuplicateFinder.quality($0) < DuplicateFinder.quality($1) }
        func average(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        let label = best.map { DuplicateFinder.describe($0).components(separatedBy: " · ")[0] } ?? ""
        return VersionFigures(label: label, lossy: best.map(DuplicateFinder.isLossy) ?? false, sampleRate: best?.sampleRate ?? 0, bitDepth: best?.bitDepth ?? 0,
                              dr: average(tracks.compactMap(\.dr)), lufs: average(tracks.compactMap(\.lufs)), truePeakDB: tracks.compactMap(\.truePeakDB).max(),
                              verdict: report?.verdict, padded: report?.paddedBits ?? false, cutoffHz: report?.cutoffHz)
    }

    /// Whether `a` looks better than `b`, and the reason in words.
    static func better(_ a: VersionFigures, than b: VersionFigures) -> String? {
        let aFake = a.lossy || a.verdict == .lossy, bFake = b.lossy || b.verdict == .lossy
        if aFake != bFake { return aFake ? nil : (b.lossy ? "it is lossless and the other is not" : "the other was likely made from a lossy file") }
        if let x = a.dr, let y = b.dr, abs(x - y) >= drStep {
            return x > y ? "it has more dynamic range (DR \(Int(x.rounded())) against DR \(Int(y.rounded())))" : nil
        }
        if let x = a.truePeakDB, let y = b.truePeakDB, (x > 0) != (y > 0) { return x > 0 ? nil : "its peaks stay below full scale" }
        let ra = a.realRate * Double(a.realBits), rb = b.realRate * Double(b.realBits)
        if ra != rb && a.bitDepth != 1 && b.bitDepth != 1 { return ra > rb ? "it holds more real resolution" : nil }
        return nil
    }

    /// The copy that looks best and one sentence saying why. Without a clear difference the first copy is named, and the sentence says so.
    static func best(_ all: [VersionFigures]) -> (index: Int, why: String) {
        guard all.count > 1 else { return (0, "There is only one copy.") }
        var winner = 0
        for i in 1..<all.count where better(all[i], than: all[winner]) != nil { winner = i }
        let reasons = all.indices.filter { $0 != winner }.compactMap { better(all[winner], than: all[$0]) }
        guard let reason = reasons.first else { return (winner, "The copies measure about the same, so none stands out.") }
        return (winner, "The \(all[winner].label) copy looks best: \(reason).")
    }
}
