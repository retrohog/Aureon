import Foundation

extension DACWire {
    static func moondrop(_ fit: DACEQ.Fit, _ model: DACModel) -> [DACStep] {
        func report(_ head: [UInt8]) -> [UInt8] { head + [UInt8](repeating: 0, count: 63 - head.count) }
        let sent = bands(fit, model).map { f in (fc: f.fc, q: slope(f), gain: f.gainDB, type: UInt8(f.kind == .lowShelf ? 1 : f.kind == .highShelf ? 3 : 2)) }
        var steps: [DACStep] = []
        for (i, b) in sent.enumerated() {
            var d: [UInt8] = [0x01, 0x09, 0x18, 0x00, UInt8(i), 0, 0]
            d += biquad(fc: b.fc, gain: b.gain, q: b.q, type: b.type)
            d += le(Int(b.fc), 2) + le(round(b.q * 256), 2) + le(round(b.gain * 256), 2)
            d += [b.type, 0, 7]
            steps.append(DACStep(data: report(d)))
            steps.append(DACStep(data: report([0x01, 0x0A, UInt8(i), 0x00, 0xFF, 0xFF, 0xFF])))
        }
        // Sent even when zero, unlike the reference, so an older preamp does not stay.
        if model.takesPreamp {
            steps.append(DACStep(data: [0x01, 0x23, 0x00] + le(round(fit.profile.preampDB * 256), 2)))
        }
        steps.append(DACStep(data: [0x01, 0x01], waitMS: 100))
        for (i, b) in sent.enumerated() {
            steps.append(DACStep(data: [0x80, 0x09, 0x18, 0x00, UInt8(i), 0x00], reply: [0: 0x80, 1: 0x09],
                                 check: matches(fc: Int(b.fc), q: round(b.q * 256), gain: round(b.gain * 256), type: b.type)))
        }
        return steps
    }
}
