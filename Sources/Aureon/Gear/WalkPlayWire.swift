import Foundation

extension DACWire {
    static func walkPlay(_ fit: DACEQ.Fit, _ model: DACModel) -> [DACStep] {
        let sent = bands(fit, model).map { f -> (fc: Double, q: Double, gain: Double, type: UInt8) in
            var fc = f.fc, q = slope(f)
            if model.warpedScheme {
                fc = min(max(fc / warpFactor, 20), 20_000)
                q = min(max(q / cos(Double.pi * min(fc / 96_000, 0.5 - 1e-9)), model.q.lowerBound), model.q.upperBound)
            }
            return (fc, q, f.gainDB, f.kind == .lowShelf ? 1 : f.kind == .highShelf ? 3 : 2)
        }
        var steps = sent.enumerated().map { i, b -> DACStep in
            var d: [UInt8] = [0x01, 0x09, 0x18, 0x00, UInt8(i), 0, 0]
            d += biquad(fc: b.fc, gain: b.gain, q: b.q, type: b.type)
            d += le(Int(b.fc), 2) + le(round(b.q * 256), 2) + le(round(b.gain * 256), 2)
            d += [b.type, 0, model.slot, 0]
            return DACStep(data: d, waitMS: 20)
        }
        steps[steps.count - 1].waitMS += 100
        if model.takesPreamp {
            steps.append(DACStep(data: [0x01, 0x03, 0x02, 0x00] + le(round(fit.profile.preampDB), 1), waitMS: 50))
        }
        steps.append(DACStep(data: [0x01, 0x0A, 0x04, 0x00, 0x00, 0xFF, 0xFF, 0x00], waitMS: 50))
        steps.append(DACStep(data: [0x01, 0x01, 0x01, 0x00], waitMS: 100))
        for (i, b) in sent.enumerated() {
            steps.append(DACStep(data: [0x80, 0x09, 0x00, 0x00, UInt8(i), 0x00], reply: [0: 0x80, 1: 0x09, 4: UInt8(i)],
                                 check: matches(fc: Int(b.fc), q: round(b.q * 256), gain: round(b.gain * 256), type: b.type)))
        }
        return steps
    }

    /// The band as WalkPlay and Moondrop report it: frequency, Q, gain and type from offset 27.
    static func matches(fc: Int, q: Int, gain: Int, type: UInt8) -> ([UInt8]) -> Bool {
        { d in
            d.count > 33 && abs(le(d, 27, 2) - fc) <= 1 && abs(le(d, 29, 2) - q) <= 3
                && abs(signed16(le(d, 31, 2)) - gain) <= 26 && d[33] == type
        }
    }

    /// b0 b1 b2 -a1 -a2 at 96 kHz in 2.30 fixed point, little-endian. `q` is the slope for shelves (types 1 and 3).
    static func biquad(fc: Double, gain: Double, q: Double, type: UInt8) -> [UInt8] {
        let a = pow(10, gain / 40), w = 2 * Double.pi * fc / 96_000, sn = sin(w), cs = cos(w)
        let b0, b1, b2, a0, a1, a2: Double
        if type == 2 {
            let alpha = sn / (2 * q)
            (b0, b1, b2) = (1 + alpha * a, -2 * cs, 1 - alpha * a)
            (a0, a1, a2) = (1 + alpha / a, -2 * cs, 1 - alpha / a)
        } else {
            let s = 2 * a.squareRoot() * (sn / 2) * ((a + 1 / a) * (1 / q - 1) + 2).squareRoot()
            // A high shelf is the low shelf with the cosine terms and the odd coefficients negated.
            let m: Double = type == 1 ? 1 : -1
            let c = m * cs
            b0 = a * ((a + 1) - (a - 1) * c + s); b1 = m * 2 * a * ((a - 1) - (a + 1) * c); b2 = a * ((a + 1) - (a - 1) * c - s)
            a0 = (a + 1) + (a - 1) * c + s; a1 = m * -2 * ((a - 1) + (a + 1) * c); a2 = (a + 1) + (a - 1) * c - s
        }
        return [b0 / a0, b1 / a0, b2 / a0, -(a1 / a0), -(a2 / a0)].flatMap { le(round($0 * 1_073_741_824), 4) }
    }
}
