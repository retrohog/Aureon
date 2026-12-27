import Foundation

// Saving an EQ into a DAC: exact report bytes per family, the rules of fitting, and what happens when the device misbehaves. No hardware is needed.
// The expected bytes were derived from the reference's formulas separately from the code under test.

private final class FakeLink: DACTransport {
    var sent: [[UInt8]] = []
    var failAt = -1
    var onSend: (([UInt8]) -> Void)?
    var answer: (_ request: [UInt8]) -> [UInt8]? = { _ in nil }
    func send(_ data: [UInt8], reportID: UInt8, feature: Bool) throws {
        if sent.count == failAt { throw DACError.noAnswer("fake") }
        sent.append(data)
        onSend?(data)
    }
    func receive(reportID: UInt8, feature: Bool, matching: [Int: UInt8]) throws -> [UInt8]? { answer(sent.last!) }
    func wait(ms: Int) {}
}

struct GearDACTests {
    private func model(_ name: String, vendor: Int, product: Int = 0) -> DACModel { DACModel.named(name, vendor: vendor, productID: product)! }
    private func fit(_ filters: [EQFilter], preamp: Double = -6) -> DACEQ.Fit {
        DACEQ.Fit(profile: HeadphoneProfile(name: "t", preampDB: preamp, filters: filters), changes: [])
    }
    private let peak = EQFilter(kind: .peak, fc: 1000, gainDB: -3.5, q: 1.41)

    func fiioBytes() {
        let steps = DACWire.fiio(fit([peak]), model("FIIO KA17", vendor: 0x2972)).map(\.data)
        expect(steps[0] == [0xAA, 0x0A, 0, 0, 0x16, 1, 4, 0, 0xEE], "user slot first")
        expect(steps[1] == [0xAA, 0x0A, 0, 0, 0x17, 2, 0xFF, 0xC4, 0, 0xEE], "preamp")
        expect(steps[2] == [0xAA, 0x0A, 0, 0, 0x18, 1, 10, 0, 0xEE], "count")
        expect(steps[3] == [0xAA, 0x0A, 0, 0, 0x15, 8, 0, 0xFF, 0xDD, 0x03, 0xE8, 0x00, 0xAC, 0, 0, 0xEE], "band: \(steps[3])")
        expect(steps[4] == [0xAA, 0x0A, 0, 0, 0x15, 8, 1, 0, 0, 0, 0x64, 0, 0x64, 0, 0, 0xEE], "unused band is flat")
        expect(steps[13] == [0xAA, 0x0A, 0, 0, 0x19, 1, 4, 0, 0xEE], "save")
        let btr = DACWire.fiio(fit([peak]), model("FIIO BTR17", vendor: 0x2972)).map(\.data)
        expect(btr[13] == [0xAA, 0x0A, 0, 0, 0x21, 1, 160, 0, 0xEE], "newer save command")
        expect(DACWire.fiio(fit([peak]), model("JadeAudio JA11", vendor: 0x2972)).allSatisfy { $0.reply == nil }, "no read back from a DAC that drops off")
    }

    func walkPlayBytes() {
        let steps = DACWire.walkPlay(fit([peak]), model("Protocol Max", vendor: 0x3302)).map(\.data)
        expect(steps[0] == [0x01, 0x09, 0x18, 0x00, 0x00, 0x00, 0x00, 0x05, 0x19, 0x6A, 0x3F, 0x7B, 0x2F, 0xCC, 0x83, 0xAE, 0xF0, 0x0D, 0x3D, 0x85, 0xD0, 0x33, 0x7C, 0x4D, 0xF6, 0x87, 0xC3,
                            0xE8, 0x03, 0x69, 0x01, 0x80, 0xFC, 0x02, 0x00, 0x65, 0x00], "band: \(steps[0])")
        expect(steps[10] == [0x01, 0x03, 0x02, 0x00, 0xFA], "preamp: \(steps[10])")
        expect(steps[11] == [0x01, 0x0A, 0x04, 0x00, 0x00, 0xFF, 0xFF, 0x00], "apply")
        expect(steps[12] == [0x01, 0x01, 0x01, 0x00], "save")
        let warped = DACWire.walkPlay(fit([EQFilter(kind: .peak, fc: 8000, gainDB: -3, q: 2)]), model("Protocol Max", vendor: 0x3302, product: 0x43C1)).map(\.data)
        expect(warped[0] == [0x01, 0x09, 0x18, 0x00, 0x00, 0x00, 0x00, 0x1E, 0x7E, 0x9D, 0x3D, 0xFD, 0xCD, 0xF8, 0x9F, 0xF3, 0xB9, 0x0D, 0x32, 0x03, 0x32, 0x07, 0x60, 0xEF, 0xC7, 0x54, 0xD0,
                             0xF8, 0x1F, 0x13, 0x02, 0x00, 0xFD, 0x02, 0x00, 0x65, 0x00], "corrected frequency and Q: \(warped[0])")
    }

    func moondropBytes() {
        let shelves = [EQFilter(kind: .lowShelf, fc: 105, gainDB: 6, q: 0.7), EQFilter(kind: .highShelf, fc: 8000, gainDB: -4, q: 0.7)]
        let steps = DACWire.moondrop(fit(shelves), model("FreeDSP Mini", vendor: 0x3302)).map(\.data)
        let low: [UInt8] = [0x01, 0x09, 0x18, 0x00, 0x00, 0x00, 0x00, 0xD2, 0xEF, 0x1B, 0x40, 0x08, 0x99, 0x87, 0x80, 0xCE, 0x8D, 0x5D, 0x3F, 0x78, 0xAC, 0x78, 0x7F, 0xE0, 0xC7, 0x86, 0xC0,
                            0x69, 0x00, 0xFB, 0x00, 0x00, 0x06, 0x01, 0x00, 0x07]
        let high: [UInt8] = [0x01, 0x09, 0x18, 0x00, 0x01, 0x00, 0x00, 0xE6, 0x55, 0xE5, 0x2B, 0xDE, 0x68, 0x75, 0xCB, 0x93, 0x61, 0x16, 0x13, 0xED, 0x7E, 0x53, 0x56, 0xBD, 0x60, 0x3B, 0xDF,
                             0x40, 0x1F, 0xFB, 0x00, 0x00, 0xFC, 0x03, 0x00, 0x07]
        expect(steps[0].count == 63 && Array(steps[0].prefix(36)) == low, "low shelf: \(steps[0])")
        expect(Array(steps[2].prefix(36)) == high, "high shelf: \(steps[2])")
        expect(Array(steps[1].prefix(8)) == [0x01, 0x0A, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0x00], "enable band")
        expect(steps[16] == [0x01, 0x23, 0x00, 0x00, 0xFA], "preamp: \(steps[16])")
        expect(steps[17] == [0x01, 0x01], "save")
        expect(!DACWire.moondrop(fit(shelves), model("FreeDSP Pro", vendor: 0x3302)).contains { $0.data.prefix(2) == [0x01, 0x23] }, "a DAC with its own preamp gets none")
    }

    func ktMicroBytes() {
        let steps = DACWire.ktMicro(fit([peak]), model("TANCHJIM FISSION", vendor: 0x31B2)).map(\.data)
        expect(steps[0] == [0x24, 0, 0, 0, 0x57, 0, 3, 0, 0, 0], "custom slot")
        expect(steps[1] == [0x24, 0, 0, 0, 0x52, 0, 0, 0, 0, 0], "slot read back")
        expect(steps[2] == [0x26, 0, 0, 0, 0x57, 0, 0xDD, 0xFF, 0xE8, 0x03], "gain and frequency")
        expect(steps[3] == [0x27, 0, 0, 0, 0x57, 0, 0x82, 0x05, 0, 0], "Q and type")
        expect(steps[12] == [0x66, 0, 0, 0, 0x57, 0, 0xFA, 0, 0, 0], "preamp")
        expect(steps[13] == [0, 0, 0, 0, 0x53, 0, 0, 0, 0, 0], "commit")
        expect(DACModel.named("Kiwi Ears-Allegro PRO", vendor: 0x31B2, productID: 0x3016) == nil, "other register layouts are left alone")
        expect(DACWire.ktMicro(fit([peak]), model("Kiwi Ears-Allegro PRO", vendor: 0x31B2)).count == 13, "nothing is read from a DAC that drops off")
    }

    func fosiBytes() {
        let ds3 = model("Fosi Audio DS3", vendor: 0x152A)
        let steps = DACWire.fosi(fit([EQFilter(kind: .lowShelf, fc: 105, gainDB: 6, q: 0.7), peak]), ds3, rate: 48_000)
        let shelf: [UInt8] = [0x77, 0x8D, 0x07, 0x00, 0x09, 0x9C, 0xB1, 0xB0, 0x42, 0x33, 0x33, 0x33, 0x3F, 0, 0, 0, 0, 0, 0, 0xC0, 0x40]
        let bell: [UInt8] = [0x77, 0x8D, 0x07, 0x01, 0x02, 0, 0, 0x7A, 0x44, 0xB1, 0xC3, 0xDC, 0x3F, 0, 0, 0, 0, 0, 0, 0x60, 0xC0]
        expect(steps[2].feature && steps[2].data.count == 63 && Array(steps[2].data.prefix(21)) == shelf, "shelf: \(steps[2].data)")
        expect(Array(steps[4].data.prefix(21)) == bell, "peak: \(steps[4].data)")
        expect(Array(steps[3].data.prefix(4)) == [0x77, 0x8E, 7, 0] && !steps[3].feature, "band commit")
        expect(Array(steps[18].data.prefix(3)) == [0x77, 0x92, 7] && Array(steps[19].data.prefix(3)) == [0x77, 0x9D, 1], "save and enable")
    }

    func fitRules() {
        let ka17 = model("FIIO KA17", vendor: 0x2972)
        var filters = (0..<13).map { EQFilter(kind: .peak, fc: 60 * pow(1.55, Double($0)), gainDB: [1, 6, 11].contains($0) ? 0.1 : 4, q: 2) }
        var out = DACEQ.fit(HeadphoneProfile(name: "p", preampDB: 0, filters: filters), to: ka17)
        expect(out.changes.contains("3 of 13 filters were left out: this DAC holds 10."), "\(out.changes)")
        expect(out.profile.filters.count == 10 && out.profile.filters.allSatisfy { $0.gainDB == 4 }, "the weakest go")
        expect(out.profile.preampDB < 0 && out.profile.peakGainDB(sampleRate: 48_000) + out.profile.preampDB <= 0, "never above 0 dB")

        filters = [EQFilter(kind: .lowPass, fc: 8000), EQFilter(kind: .peak, fc: 30_000, gainDB: 20, q: 40), EQFilter(kind: .peak, fc: 500, gainDB: 3, enabled: false)]
        out = DACEQ.fit(HeadphoneProfile(name: "p", preampDB: -30, filters: filters), to: ka17)
        let f = out.profile.filters[0]
        expect(out.profile.filters.count == 1 && f.gainDB == 12 && f.fc == 20_000 && f.q <= 10 / pow(10, 0.3) && out.profile.preampDB == -12, "\(out)")
        expect(out.changes.count == 5, "type, gain, Q, frequency, preamp: \(out.changes)")

        let shelf = HeadphoneProfile(name: "p", preampDB: -4, filters: [EQFilter(kind: .lowShelf, fc: 105, gainDB: 4, q: 0.7)])
        out = DACEQ.fit(shelf, to: model("Echo A", vendor: 0x3302))
        expect(out.profile.filters.isEmpty && out.changes.first == "1 of 1 filters were left out: this DAC can't store that filter type.", "\(out.changes)")
        out = DACEQ.fit(shelf, to: model("Rays", vendor: 0x3302))
        expect(out.profile.preampDB == 0 && out.changes.contains("No preamp was stored: this DAC sets its own."), "\(out.changes)")
        out = DACEQ.fit(HeadphoneProfile(name: "p", preampDB: -6.4, filters: [peak]), to: model("Protocol Max", vendor: 0x3302))
        expect(out.profile.preampDB == -7, "whole decibels, rounded down: \(out.profile.preampDB)")
        out = DACEQ.fit(HeadphoneProfile(name: "p", filters: [EQFilter(kind: .peak, fc: 20_000, gainDB: -2, q: 1)]), to: model("Protocol Max", vendor: 0x3302, product: 0x43C1))
        expect(out.profile.filters[0].fc == 19_550, "room left for the frequency correction")
    }

    func unknownAndDuplicate() {
        expect(DACEQ.pick(["Protocol Max"], vendor: 0x3302, product: 1, id: "a")?.model.name == "Protocol Max", "known")
        expect(DACEQ.pick(["Protocol Max"], vendor: 0x1234, product: 1, id: "a") == nil, "wrong vendor")
        expect(DACEQ.pick(["Mystery DAC"], vendor: 0x3302, product: 1, id: "a") == nil, "unknown name")
        expect(DACEQ.pick(["Protocol Max", "Protocol Max"], vendor: 0x3302, product: 1, id: "a") == nil, "two of them")
        expect(DACEQ.pick([], vendor: 0x3302, product: 1, id: "a") == nil, "none")
        let ids = DACEQ.usbIDs(modelUID: "USB Audio:3302:43C1")
        expect(ids?.vendor == 0x3302 && ids?.product == 0x43C1 && DACEQ.usbIDs(modelUID: "Speaker") == nil, "model UID")
        expect(Set(DACModel.all.map(\.name)).count == DACModel.all.count && DACModel.all.allSatisfy { !$0.tested }, "one entry per name, none tested")
    }

    /// A KT Micro device that stores what it is told and answers reads from it.
    private func echo(spoil: Int = 0) -> FakeLink {
        let link = FakeLink()
        var store: [UInt8: [UInt8]] = [:]
        link.onSend = { if $0[4] == 0x57 { store[$0[0]] = $0 } }
        link.answer = { request in
            var reply = store[request[0]]!
            if request[4] == 0x52 { reply[4] = 0x52 }
            if request[4] == 0x52 && request[0] == 0x26 { reply[6] = UInt8(truncatingIfNeeded: Int(reply[6]) + spoil) }
            return reply
        }
        return link
    }

    func failures() {
        let kt = model("TANCHJIM FISSION", vendor: 0x31B2), commit: [UInt8] = [0, 0, 0, 0, 0x53, 0, 0, 0, 0, 0]
        func outcome(_ link: FakeLink) -> DACError? {
            do { try DACWire.save(fit([peak]), model: kt, on: link); return nil } catch { return error as? DACError }
        }
        let good = echo()
        expect(outcome(good) == nil && good.sent.contains(commit), "a device that keeps what it is sent")
        expect(outcome(echo(spoil: 9)) == .differs, "read back is compared")
        let silent = FakeLink()
        expect(outcome(silent) == .noAnswer(kt.name) && silent.sent.count == 2, "no answer stops before any band is written")
        for n in 0..<14 {
            let link = echo()
            link.failAt = n
            expect(outcome(link) != nil && !link.sent.contains(commit), "no commit after a failed step \(n)")
        }
        expect(DACError.differs.errorDescription == "The DAC kept a different EQ than the one sent.", "message")
    }
}

func gearDACTests() -> [(String, TestFn)] {
    let g = GearDACTests()
    return [("gear.fiio", g.fiioBytes), ("gear.walkPlay", g.walkPlayBytes), ("gear.moondrop", g.moondropBytes), ("gear.ktMicro", g.ktMicroBytes),
            ("gear.fosi", g.fosiBytes), ("gear.fit", g.fitRules), ("gear.match", g.unknownAndDuplicate), ("gear.failures", g.failures)]
}
