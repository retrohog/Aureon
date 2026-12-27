import Foundation

extension DACWire {
    static func fiio(_ fit: DACEQ.Fit, _ model: DACModel) -> [DACStep] {
        func set(_ command: UInt8, _ body: [UInt8]) -> [UInt8] { [0xAA, 0x0A, 0, 0, command] + body + [0, 0xEE] }
        func be(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
        func type(_ k: EQFilter.Kind) -> UInt8 { k == .lowShelf ? 1 : k == .highShelf ? 2 : 0 }
        let bands = bands(fit, model)
        let preamp = round(fit.profile.preampDB * 10)
        let sent = bands.map { f -> (gain: Int, fc: Int, q: Int, type: UInt8) in
            var q = f.q
            if model.correctsPeakQ && f.kind == .peak { q = min(max(q * pow(10, abs(f.gainDB) / 40), model.q.lowerBound), model.q.upperBound) }
            return (Int(f.gainDB * 10), Int(f.fc), round(q * 100), type(f.kind))
        }

        // Selecting the user slot first keeps the edits away from a factory preset.
        var steps = [DACStep(data: set(0x16, [1, model.slot]), waitMS: 100),
                     DACStep(data: set(0x17, [2] + be(preamp))),
                     DACStep(data: set(0x18, [1, UInt8(bands.count)]), waitMS: 100)]
        for (i, b) in sent.enumerated() {
            steps.append(DACStep(data: [0xAA, 0x0A, 0, 0, 0x15, 8, UInt8(i)] + be(b.gain) + be(b.fc) + be(b.q) + [b.type, 0, 0xEE]))
        }
        steps[steps.count - 1].waitMS = 100
        steps.append(DACStep(data: set(model.saveCommand, [1, model.slot]), waitMS: 100))
        guard !model.disconnectsOnSave else { return steps }

        func get(_ command: UInt8, _ body: [UInt8]) -> [UInt8] { [0xBB, 0x0B, 0, 0, command] + body + [0, 0xEE] }
        func word(_ d: [UInt8], _ at: Int) -> Int { Int(d[at]) << 8 | Int(d[at + 1]) }
        steps.append(DACStep(data: get(0x17, [0]), reply: [0: 0xBB, 1: 0x0B, 4: 0x17],
                             check: { $0.count > 7 && abs(signed16(word($0, 6)) - preamp) <= 1 }))
        for (i, b) in sent.enumerated() {
            steps.append(DACStep(data: get(0x15, [1, UInt8(i)]), reply: [0: 0xBB, 1: 0x0B, 4: 0x15, 6: UInt8(i)], check: { d in
                d.count > 13 && abs(signed16(word(d, 7)) - b.gain) <= 1 && abs(word(d, 9) - b.fc) <= 1
                    && abs(word(d, 11) - b.q) <= 2 && d[13] == b.type
            }))
        }
        return steps
    }
}
