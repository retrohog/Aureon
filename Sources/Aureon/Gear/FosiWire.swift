import Foundation

extension DACWire {
    private static func fosiReport(_ head: [UInt8]) -> [UInt8] { [0x77] + head + [UInt8](repeating: 0, count: 62 - head.count) }

    static let fosiRateQuery = DACStep(data: fosiReport([0x9F, 0]), reply: [0: 0x77, 1: 0x9F], replyIsFeature: true)

    /// Where a shelf written at `stored` is heard, and the reverse; the DS3 moves shelf corners with their gain.
    static func shelfCorner(stored: Double, _ f: EQFilter, rate: Double = 48_000) -> Double { warped(stored, shelfDirection(f), rate) }
    private static func shelfDirection(_ f: EQFilter) -> Double {
        let m = pow(10, abs(f.gainDB) / 40).squareRoot()
        return f.kind == .lowShelf ? m : 1 / m
    }
    private static func warped(_ fc: Double, _ factor: Double, _ rate: Double) -> Double {
        fc >= rate / 2 ? fc * factor : rate / Double.pi * atan(tan(Double.pi * fc / rate) * factor)
    }

    static func fosi(_ fit: DACEQ.Fit, _ model: DACModel, rate: Double) -> [DACStep] {
        let sent = bands(fit, model).map { f -> (type: UInt8, fc: Float, q: Float, gain: Float) in
            var fc = f.fc, q = f.q
            if f.kind == .peak { q = min(max(q * pow(10, abs(f.gainDB) / 40), model.q.lowerBound), model.q.upperBound) }
            else { fc = min(max(warped(fc, 1 / shelfDirection(f), rate), 20), 20_000) }
            return (f.kind == .lowShelf ? 9 : f.kind == .highShelf ? 10 : 2, Float(fc), Float(q), Float(f.gainDB))
        }
        func float(_ v: Float) -> [UInt8] { le(Int(v.bitPattern), 4) }
        var steps = [DACStep(data: fosiReport([0x91, 0]), feature: true, waitMS: 50),
                     DACStep(data: fosiReport([0x8A, model.slot]), feature: true, waitMS: 30)]
        for (i, b) in sent.enumerated() {
            var head: [UInt8] = [0x8D, model.slot, UInt8(i), b.type]
            head += float(b.fc) + float(b.q) + float(0) + float(b.gain)
            steps.append(DACStep(data: fosiReport(head), feature: true, waitMS: 20))
            steps.append(DACStep(data: fosiReport([0x8E, model.slot, UInt8(i)]), waitMS: 20))
        }
        steps.append(DACStep(data: fosiReport([0x92, model.slot]), feature: true, waitMS: 50))
        steps.append(DACStep(data: fosiReport([0x9D, 1]), waitMS: 30))
        steps.append(DACStep(data: fosiReport([0x8A, model.slot]), feature: true, waitMS: 30))
        for (i, b) in sent.enumerated() {
            steps.append(DACStep(data: fosiReport([0x8E, model.slot, UInt8(i)]), feature: true,
                                 reply: [0: 0x77, 1: 0x8E, 3: UInt8(i)], replyIsFeature: true, check: { d in
                func value(_ at: Int) -> Float { Float(bitPattern: UInt32(le(d, at, 4))) }
                return d.count >= 21 && d[4] == b.type && abs(value(5) - b.fc) <= 1 && abs(value(9) - b.q) <= 0.02 && abs(value(17) - b.gain) <= 0.1
            }))
        }
        return steps
    }
}
