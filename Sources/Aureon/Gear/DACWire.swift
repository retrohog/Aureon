import Foundation

// The pure half of saving: a fit becomes an ordered list of reports, and a small loop runs them.

struct DACStep {
    /// Payload without the report id.
    var data: [UInt8]
    var feature = false
    var waitMS = 0
    /// Bytes (offset: value) that identify the answer to this report; nil when none is expected.
    var reply: [Int: UInt8]? = nil
    var replyIsFeature = false
    /// false means the DAC holds something else than was sent.
    var check: (([UInt8]) -> Bool)? = nil
}

protocol DACTransport {
    func send(_ data: [UInt8], reportID: UInt8, feature: Bool) throws
    func receive(reportID: UInt8, feature: Bool, matching: [Int: UInt8]) throws -> [UInt8]?
    func wait(ms: Int)
}

enum DACError: LocalizedError, Equatable {
    case cannotOpen(String), notAllowed(String), noAnswer(String), differs
    var errorDescription: String? {
        switch self {
        case .cannotOpen(let n): return "Could not open \(n). Close other apps that control it, then try again."
        case .notAllowed(let n): return "macOS does not let Aureon use \(n). Allow Aureon in System Settings, Privacy & Security, Input Monitoring, then try again."
        case .noAnswer(let n): return "\(n) did not answer. Unplug it, plug it back in, and try again."
        case .differs: return "The DAC kept a different EQ than the one sent."
        }
    }
}

enum DACWire {
    static let warpFactor = 0.9775

    /// One band as sent. Unused bands are a flat peak, so nothing of an older EQ stays.
    static func bands(_ fit: DACEQ.Fit, _ model: DACModel) -> [EQFilter] {
        let used = Array(fit.profile.filters.prefix(model.bands))
        return used + Array(repeating: EQFilter(kind: .peak, fc: 100, gainDB: 0, q: 1), count: model.bands - used.count)
    }

    /// Writes everything, in order. Any failure throws before the steps after it, the commit among them, are sent.
    @discardableResult
    static func run(_ steps: [DACStep], model: DACModel, on transport: DACTransport) throws -> [UInt8]? {
        var last: [UInt8]?
        for step in steps {
            try transport.send(step.data, reportID: model.reportID, feature: step.feature)
            if let match = step.reply {
                guard let answer = try transport.receive(reportID: model.reportID, feature: step.replyIsFeature, matching: match) else {
                    throw DACError.noAnswer(model.name)
                }
                if let check = step.check, !check(answer) { throw DACError.differs }
                last = answer
            }
            if step.waitMS > 0 { transport.wait(ms: step.waitMS) }
        }
        return last
    }

    static func save(_ fit: DACEQ.Fit, model: DACModel, on transport: DACTransport) throws {
        switch model.family {
        case .fiio: try run(fiio(fit, model), model: model, on: transport)
        case .walkPlay: try run(walkPlay(fit, model), model: model, on: transport)
        case .moondrop: try run(moondrop(fit, model), model: model, on: transport)
        case .ktMicro: try run(ktMicro(fit, model), model: model, on: transport)
        case .fosi:
            let answer = try run([fosiRateQuery], model: model, on: transport) ?? []
            let rate = answer.count >= 6 ? Double(le(answer, 2, 4)) : 0
            try run(fosi(fit, model, rate: (8000...768_000).contains(rate) ? rate : 48_000), model: model, on: transport)
        }
    }

    // MARK: bytes

    /// JavaScript's Math.round.
    static func round(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }
    static func le(_ v: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
    static func le(_ data: [UInt8], _ at: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 | Int(data[at + $1]) << (8 * $1) } }
    static func signed16(_ v: Int) -> Int { Int(Int16(truncatingIfNeeded: v)) }

    /// The shelf slope that gives the same curve as shelf Q `q`; WalkPlay and Moondrop take slopes.
    static func slope(_ f: EQFilter) -> Double {
        guard f.kind != .peak else { return f.q }
        let a = pow(10, f.gainDB / 40)
        return 1 / (1 + (1 / (f.q * f.q) - 2) / (a + 1 / a))
    }
}
