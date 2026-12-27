import Foundation

extension DACWire {
    static func ktMicro(_ fit: DACEQ.Fit, _ model: DACModel) -> [DACStep] {
        func write(_ register: UInt8, _ body: [UInt8]) -> [UInt8] { [register, 0, 0, 0, 0x57, 0] + body }
        func read(_ register: UInt8) -> [UInt8] { [register, 0, 0, 0, 0x52, 0, 0, 0, 0, 0] }
        let preamp = round(fit.profile.preampDB)
        let sent = bands(fit, model).map { f in
            (gain: round(f.gainDB * 10), fc: round(f.fc), q: round(f.q * 1000),
             type: UInt8(f.kind == .lowShelf ? 3 : f.kind == .highShelf ? 4 : 0))
        }
        // The custom slot is the only one these registers are meant for. Some models never answer a write, so the slot is read back.
        let slot = model.slot
        var steps = [DACStep(data: write(0x24, [slot, 0, 0, 0]), waitMS: 100),
                     DACStep(data: read(0x24), reply: [0: 0x24, 4: 0x52], check: { $0.count > 6 && $0[6] == slot })]
        for (i, b) in sent.enumerated() {
            steps.append(DACStep(data: write(0x26 + 2 * UInt8(i), le(b.gain, 2) + le(b.fc, 2))))
            steps.append(DACStep(data: write(0x27 + 2 * UInt8(i), le(b.q, 2) + [b.type, 0])))
        }
        if model.takesPreamp {
            steps.append(DACStep(data: write(0x66, le(preamp, 1) + [0, 0, 0])))
        }
        steps.append(DACStep(data: [0, 0, 0, 0, 0x53, 0, 0, 0, 0, 0], waitMS: 1000))
        guard !model.disconnectsOnSave else { return steps }
        for (i, b) in sent.enumerated() {
            let low = 0x26 + 2 * UInt8(i), high = low + 1
            steps.append(DACStep(data: read(low), reply: [0: low, 4: 0x52], check: { d in
                d.count > 9 && abs(signed16(le(d, 6, 2)) - b.gain) <= 1 && abs(le(d, 8, 2) - b.fc) <= 1
            }))
            steps.append(DACStep(data: read(high), reply: [0: high, 4: 0x52], check: { d in
                d.count > 8 && abs(le(d, 6, 2) - b.q) <= 10 && d[8] == b.type
            }))
        }
        if model.takesPreamp {
            steps.append(DACStep(data: read(0x66), reply: [0: 0x66, 4: 0x52], check: { $0.count > 6 && $0[6] == UInt8(truncatingIfNeeded: preamp) }))
        }
        return steps
    }
}
