import Foundation

struct ConnectedDAC: Identifiable {
    let id: String
    let model: DACModel
    let vendor: Int
    let product: Int
}

enum DACEQ {
    struct Fit { var profile: HeadphoneProfile; var changes: [String] }

    private static let rate = 48_000.0

    /// Makes a profile storable in `model`, saying in plain words what had to give.
    static func fit(_ p: HeadphoneProfile, to model: DACModel) -> Fit {
        var changes: [String] = []
        let enabled = p.filters.filter(\.enabled)
        var filters = enabled.filter { $0.kind == .peak || (model.shelves && ($0.kind == .lowShelf || $0.kind == .highShelf)) }
        let unsupported = enabled.count - filters.count
        if unsupported > 0 {
            changes.append("\(unsupported) of \(enabled.count) filters were left out: this DAC can't store that filter type.")
        }
        if filters.count > model.bands {
            changes.append("\(filters.count - model.bands) of \(filters.count) filters were left out: this DAC holds \(model.bands).")
            filters = strongest(filters, model.bands)
        }

        var gains = 0, qs = 0, frequencies = 0
        filters = filters.map { original in
            var f = original
            f.gainDB = min(max(f.gainDB, model.gain.lowerBound), model.gain.upperBound)
            if f.gainDB != original.gainDB { gains += 1 }
            let fRange = frequencyRange(f, model)
            f.fc = min(max(f.fc, fRange.lowerBound), fRange.upperBound)
            if f.fc != original.fc { frequencies += 1 }
            let wanted = f.q
            f.q = min(max(f.q, model.q.lowerBound), max(model.q.lowerBound, highestQ(f, model)))
            if f.q != wanted { qs += 1 }
            // Storage precision of the wire formats.
            f.fc = f.fc.rounded(); f.gainDB = (f.gainDB * 10).rounded() / 10; f.q = (f.q * 100).rounded() / 100
            return f
        }
        func count(_ n: Int) -> String { n == 1 ? "1 filter" : "\(n) filters" }
        if gains > 0 { changes.append("The gain of \(count(gains)) was limited to what this DAC allows.") }
        if qs > 0 { changes.append("The Q of \(count(qs)) was limited to what this DAC allows.") }
        if frequencies > 0 { changes.append("The frequency of \(count(frequencies)) was limited to what this DAC allows.") }

        var result = HeadphoneProfile(name: p.name, source: p.source, preampDB: p.preampDB, filters: filters)
        if model.takesPreamp {
            let step = model.family == .walkPlay || model.family == .ktMicro ? 1.0 : 10.0
            let needed = (result.effectivePreampDB(sampleRate: rate) * step + 1e-9).rounded(.down) / step
            result.preampDB = min(max(needed, model.gain.lowerBound), model.gain.upperBound)
            if needed < model.gain.lowerBound {
                changes.append(String(format: "The preamp was held at %.1f dB, the DAC's limit, so loud passages may clip.", result.preampDB))
            } else if abs(result.preampDB - p.preampDB) > 0.001 {
                changes.append(String(format: "The preamp was changed from %.1f dB to %.1f dB.", p.preampDB, result.preampDB))
            }
        } else {
            result.preampDB = 0
            if p.preampDB != 0 || result.peakGainDB(sampleRate: rate) > 0.001 {
                changes.append("No preamp was stored: this DAC sets its own.")
            }
        }
        return Fit(profile: result, changes: changes)
    }

    /// Drops, one at a time, the filter whose absence moves the combined curve least.
    private static func strongest(_ all: [EQFilter], _ n: Int) -> [EQFilter] {
        let grid = (0..<96).map { 20 * pow(1000, Double($0) / 95) }
        let curves = all.map { f in grid.map { BiquadSection.coefficients(f, sampleRate: rate)?.responseDB(atHz: $0, sampleRate: rate) ?? 0 } }
        var kept = Array(all.indices)
        var error = [Double](repeating: 0, count: grid.count)
        while kept.count > n {
            func cost(_ i: Int) -> Double { grid.indices.reduce(0) { $0 + pow(error[$1] + curves[i][$1], 2) } }
            let drop = kept.min { cost($0) < cost($1) }!
            for k in grid.indices { error[k] += curves[drop][k] }
            kept.removeAll { $0 == drop }
        }
        return kept.map { all[$0] }
    }

    private static func frequencyRange(_ f: EQFilter, _ m: DACModel) -> ClosedRange<Double> {
        if m.warpedScheme { return 20...(20_000 * DACWire.warpFactor) }
        if m.movesShelfCorners && f.kind != .peak {
            let low = DACWire.shelfCorner(stored: 20, f), high = DACWire.shelfCorner(stored: 20_000, f)
            return max(20, low.rounded(.up))...min(20_000, high.rounded(.down))
        }
        return 20...20_000
    }

    /// The largest Q that still fits the model's range once the wire correction has been applied.
    private static func highestQ(_ f: EQFilter, _ m: DACModel) -> Double {
        var top = m.q.upperBound
        if m.correctsPeakQ && f.kind == .peak { top /= pow(10, abs(f.gainDB) / 40) }
        if m.warpedScheme { top *= cos(Double.pi * f.fc / DACWire.warpFactor / 96_000) }
        if f.kind != .peak && (m.family == .walkPlay || m.family == .moondrop) {
            // These take a shelf slope, which must itself stay inside the range.
            let a = pow(10, f.gainDB / 40), r = 2 + (1 / m.q.upperBound - 1) * (a + 1 / a)
            if r > 0 { top = min(top, 1 / r.squareRoot()) }
        }
        return (top * 100).rounded(.down) / 100
    }
}

extension DACEQ {
    /// The USB vendor and product ids at the end of a Core Audio model UID, "...:VVVV:PPPP".
    static func usbIDs(modelUID: String) -> (vendor: Int, product: Int)? {
        let parts = modelUID.split(separator: ":")
        guard parts.count >= 3, let v = Int(parts[parts.count - 2], radix: 16), let p = Int(parts[parts.count - 1], radix: 16) else { return nil }
        return (v, p)
    }

    /// `names` are the product names of the attached HID interfaces with these ids. Two of them means no way to tell which is playing.
    static func pick(_ names: [String?], vendor: Int, product: Int, id: String) -> ConnectedDAC? {
        guard names.count == 1, let name = names[0], let model = DACModel.named(name, vendor: vendor, productID: product) else { return nil }
        return ConnectedDAC(id: id, model: model, vendor: vendor, product: product)
    }
}
