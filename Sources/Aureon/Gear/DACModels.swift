import Foundation

// DACs that keep a parametric EQ of their own. Protocol notes and model data from github.com/jeromeof/devicePEQ (0BSD).
// Models are recognised by their USB product name only.

struct DACModel {
    enum Family { case fiio, walkPlay, moondrop, ktMicro, fosi }
    let name: String
    let family: Family
    var vendors: Set<Int>
    var bands: Int
    var gain: ClosedRange<Double>
    var q: ClosedRange<Double> = 0.1...10
    var shelves = true
    /// false when the DAC sets its own preamp and takes none from the computer.
    var takesPreamp = true
    var slot: UInt8 = 101
    var reportID: UInt8 = 0x4B
    var saveCommand: UInt8 = 0x19
    /// The DAC drops off the bus when it saves, so nothing can be read back.
    var disconnectsOnSave = false
    /// The firmware widens or narrows a peak with its gain, so the Q sent is corrected.
    var correctsPeakQ = false
    /// SchemeNo11 firmware: frequencies land low by this factor and Q shrinks towards Nyquist.
    var warpedScheme = false
    var movesShelfCorners = false
    var tested = false

    /// Differences the reference ties to the product id rather than the name.
    func variant(product: Int) -> DACModel {
        var m = self
        if family == .walkPlay && DACModel.warpedProducts.contains(product) { m.warpedScheme = true }
        if family == .ktMicro && product == 0x0113 { m.disconnectsOnSave = true }
        return m
    }

    static func named(_ product: String, vendor: Int, productID: Int) -> DACModel? {
        guard let m = all.first(where: { $0.name == product && $0.vendors.contains(vendor) }) else { return nil }
        // These KT Micro chips select their slot through another register, which has not been confirmed.
        if m.family == .ktMicro && [0x1132, 0x3006, 0x3016].contains(productID) { return nil }
        return m.variant(product: productID)
    }

    private static let fiioVendors: Set<Int> = [0x2972, 0x0A12]
    private static let walkPlayVendors: Set<Int> = [0x0104, 0x011B, 0x011D, 0x0661, 0x0663, 0x0666, 0x0762, 0x0909, 0x0D8C, 0x2FC6, 0x3302, 0x34BE, 0x35D8, 0x36A7, 0x373B, 0x60C1, 0x60E1, 0xB445, 0xB44D]

    private static func fiio(_ name: String, _ bands: Int, _ low: Double, slot: UInt8 = 160, report: UInt8 = 7, save: UInt8 = 0x19) -> DACModel {
        DACModel(name: name, family: .fiio, vendors: fiioVendors, bands: bands, gain: low...12, slot: slot, reportID: report, saveCommand: save)
    }
    private static func walk(_ name: String, _ bands: Int, shelves: Bool = true) -> DACModel {
        DACModel(name: name, family: .walkPlay, vendors: walkPlayVendors, bands: bands, gain: -10...10, shelves: shelves)
    }
    private static func moon(_ name: String, shelves: Bool = true, preamp: Bool = true, top: Double = 12) -> DACModel {
        DACModel(name: name, family: .moondrop, vendors: walkPlayVendors, bands: 8, gain: -12...top, shelves: shelves, takesPreamp: preamp)
    }
    private static func kt(_ name: String, preamp: Bool = false, disconnects: Bool = false) -> DACModel {
        DACModel(name: name, family: .ktMicro, vendors: [0x31B2], bands: 5, gain: -10...10, q: 0.1...5, takesPreamp: preamp, slot: 3, disconnectsOnSave: disconnects)
    }

    static let all: [DACModel] = {
        var list = [
            fiio("FIIO QX13", 10, -24), fiio("SNOWSKY Melody", 10, -12), fiio("JadeAudio JIEZI", 5, -12, report: 2),
            fiio("JadeAudio JA11", 5, -12, slot: 3, report: 2),
            fiio("FIIO KA17", 10, -12, slot: 4, report: 1), fiio("FIIO KA17 (MQA HID)", 10, -12, slot: 4, report: 1), fiio("FIIO Q7", 10, -24, slot: 4),
            fiio("FIIO BT11", 10, -24, slot: 4), fiio("FIIO BT11 (UAC1.0)", 10, -24, slot: 4), fiio("FIIO Air Link", 10, -24, slot: 4),
            fiio("FIIO BTR13", 10, -12, slot: 7), fiio("FIIO BTR17", 10, -24, save: 0x21), fiio("BTR17", 10, -24, save: 0x21),
            fiio("FIIO K19", 31, -24, slot: 7, save: 0x21), fiio("FIIO K17", 31, -24, slot: 7, save: 0x21),
            fiio("FIIO K15", 10, -24, slot: 7), fiio("FIIO KA15", 10, -12, slot: 7),
            fiio("FIIO K13 R2R", 10, -24), fiio("FIIO BR15 R2R", 10, -24), fiio("FIIO FP3", 10, -24),
            fiio("SNOWSKY TINY A", 5, -12), fiio("SNOWSKY TINY B", 5, -12), fiio("FIIO FG3", 10, -12),
            fiio("FIIO OAK NANO", 10, -24), fiio("Oak Nano", 10, -24), fiio("RETRO NANO", 10, -12), fiio("FIIO QX11", 10, -12),
            fiio("FIIO AIR AMP", 10, -24), fiio("FIIO FX17", 10, -24),

            walk("TANCHJIM-SPACE PRO", 10, shelves: false), walk("TANCHJIM-OLA II DSP", 8, shelves: false),
            walk("Protocol Max", 10), walk("Octave", 10), walk("MD-QT-042", 8), walk("MOONDROP HiFi with PD", 8), walk("DAWN PRO 2", 8),
            walk("TANCHJIM-STARGATE II", 8, shelves: false), walk("didiHiFi DSP Cable - Memory", 8), walk("ddHiFi DSP Cable - Memory", 8), walk("TRUTHEAR KEYX", 8),

            moon("Rays", shelves: false, preamp: false), moon("Marigold", shelves: false, top: 6), moon("MOONDROP Marigold", shelves: false, top: 6),
            moon("FreeDSP Pro", preamp: false), moon("MOONRIVER 3", preamp: false), moon("FreeDSP Mini"), moon("DAWN PRO2"), moon("DHA15"),
            moon("Deco Audio System"), moon("INN Deco75-DH Audio"), moon("Echo A", shelves: false), moon("AG Rays", shelves: false),

            kt("Kiwi Ears-Allegro PRO", disconnects: true), kt("Kiwi Ears Allegro Mini", disconnects: true), kt("Kiwi Ears-Allegro Mini", disconnects: true),
            kt("TANCHJIM-ONE DSP"), kt("TANCHJIM BUNNY DSP", preamp: true), kt("TANCHJIM FISSION", preamp: true),
            kt("TANCHJIM-FISSION  DSP", preamp: true), kt("CDSP"), kt("Chu2 DSP"),

            DACModel(name: "Fosi Audio DS3", family: .fosi, vendors: [0x152A], bands: 8, gain: -12...12, takesPreamp: false, slot: 7, reportID: 1),
        ]
        func change(_ names: [String], _ edit: (inout DACModel) -> Void) {
            for i in list.indices where names.contains(list[i].name) { edit(&list[i]) }
        }
        change(["FIIO QX13", "FIIO KA17", "FIIO KA17 (MQA HID)", "Fosi Audio DS3"]) { $0.correctsPeakQ = true }
        change(["JadeAudio JA11"]) { $0.disconnectsOnSave = true }
        change(["TANCHJIM-OLA II DSP"]) { $0.q = 0.1...5 }
        change(["Fosi Audio DS3"]) { $0.movesShelfCorners = true }
        return list
    }()

    private static let warpedProducts: Set<Int> = [
        0x0004, 0x00C0, 0x0104, 0x0880, 0x1230, 0x1231, 0x1233, 0x1237, 0x123F, 0x1240, 0x1241, 0x1243, 0x1244, 0x1245, 0x1248, 0x1249,
        0x124A, 0x124B, 0x124C, 0x124D, 0x124E, 0x1251, 0x1261, 0x1262, 0x1264, 0x1266, 0x1269, 0x126A, 0x126B, 0x126C, 0x126D, 0x126E,
        0x126F, 0x1272, 0x1278, 0x127A, 0x127D, 0x127E, 0x1281, 0x1282, 0x1283, 0x1284, 0x1285, 0x1286, 0x1287, 0x1288, 0x1289, 0x128A,
        0x128B, 0x128C, 0x128D, 0x128E, 0x128F, 0x1292, 0x1293, 0x1294, 0x1295, 0x1296, 0x1297, 0x1298, 0x1299, 0x129A, 0x129B, 0x129C,
        0x129D, 0x129F, 0x12B3, 0x12C0, 0x12C1, 0x12C3, 0x12C4, 0x12C5, 0x12C6, 0x12C8, 0x12C9, 0x12CA, 0x12CB, 0x12CC, 0x12CD, 0x12CE,
        0x12DB, 0x12E9, 0x132B, 0x13A3, 0x13A4, 0x13A5, 0x13AB, 0x13C0, 0x13C1, 0x13D3, 0x13D4, 0x13D7, 0x13D9, 0x13DC, 0x3302, 0x4302,
        0x43C1, 0x43C3, 0x43D1, 0x43D5, 0x43DC, 0x43E7, 0x51C0, 0x60D2, 0x9121, 0x9123, 0x9124, 0x9125, 0x93C0, 0x93C1, 0x93D1, 0x98C0,
        0x98C1, 0x98C2, 0x98D1, 0x98D2, 0x98D5, 0xA862, 0xC204, 0xC207, 0xC208, 0xC209, 0xC20A, 0xC20C, 0xC20E, 0xC20F, 0xC211, 0xC212,
        0xC213, 0xC214, 0xC215, 0xC217, 0xF806, 0xF807, 0xFF01,
    ]
}
