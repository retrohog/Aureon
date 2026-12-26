import Foundation

/// Says whether somebody is singing into the microphone: loud enough above the room, and with a pitch. Plain Foundation, so it can be tested.
struct SingDetector {
    private(set) var singing = false
    /// Loudness, smoothed, 0 to 1.
    private(set) var level: Float = 0

    private let factor: Int
    private let rate: Double
    private let window: Int, hop: Int, minLag: Int, maxLag: Int
    private let pole: Float
    private var sum: Float = 0, summed = 0
    private var lastIn: Float = 0, lastOut: Float = 0
    private var buf: [Float] = []
    private var floorDB: Float = -60
    private var voiced = 0, quiet = 0

    init(rate input: Double) {
        factor = max(1, Int(input / 8000))              // the pitch of a voice needs no more than 8 to 12 kHz, and that is cheap
        rate = input / Double(factor)
        window = Int(rate * 0.04); hop = Int(rate * 0.01)
        minLag = Int(rate / 1000); maxLag = Int(rate / 80)
        pole = Float(exp(-2 * Double.pi * 70 / rate))   // room rumble would pass for a low note
        buf.reserveCapacity(window * 2)
    }

    mutating func feed(_ samples: [Float]) { samples.withUnsafeBufferPointer { feed($0) } }

    mutating func feed(_ samples: UnsafeBufferPointer<Float>) {
        for s in samples {
            sum += s.isFinite ? s : 0; summed += 1
            guard summed == factor else { continue }
            let x = sum / Float(factor)
            sum = 0; summed = 0
            lastOut = x - lastIn + pole * lastOut; lastIn = x
            buf.append(lastOut)
            if buf.count == window { judge(); buf.removeFirst(hop) }
        }
    }

    private mutating func judge() {
        var energy: Float = 0
        for v in buf { energy += v * v }
        let db = 10 * log10(max(energy / Float(window), 1e-12))
        let loud = db > max(-50, floorDB + 6)
        let pitched = db > -60 && periodic(energy)
        // the floor falls with a quieter room at once and rises only on sound without a pitch, so a held note never becomes the floor
        if db < floorDB { floorDB = max(-70, floorDB + 0.3 * (db - floorDB)) }
        else if !pitched && !singing { floorDB = min(db, floorDB + 0.1) }

        if loud && pitched { voiced += 1; quiet = 0 } else { quiet += 1; voiced = 0 }
        if voiced >= 6 { singing = true }
        if quiet >= 20 { singing = false }

        let target = loud ? min(1, max(0, (db + 50) / 35)) : 0
        level += (target - level) * (target > level ? 0.4 : 0.08)
    }

    /// Whether the window repeats itself at some lag between 1/1000 and 1/80 of a second: a peak of the normalised autocorrelation above 0.5.
    private func periodic(_ energy: Float) -> Bool {
        buf.withUnsafeBufferPointer { x in
            var before: Float = 1, here: Float = 1
            var head = energy, tail = energy
            for lag in 1...(maxLag + 1) {
                head -= x[window - lag] * x[window - lag]
                tail -= x[lag - 1] * x[lag - 1]
                var dot: Float = 0
                for i in 0..<(window - lag) { dot += x[i] * x[i + lag] }
                let r = dot / max(1e-12, (max(0, head) * max(0, tail)).squareRoot())
                // only a real peak counts: the slope down from lag 0 is high for any dull sound
                if lag > minLag + 1 && here > 0.5 && here >= before && here >= r { return true }
                before = here; here = r
            }
            return false
        }
    }
}
