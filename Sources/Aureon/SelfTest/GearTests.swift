import Foundation

struct GearTests {
    private func read(_ s: String) -> Result<HeadphoneProfile, Error> { Result { try EQFile.read(data: Data(s.utf8), name: "file") } }
    private func message(_ s: String) -> String { if case .failure(let e) = read(s) { e.localizedDescription } else { "" } }

    func eqFiles() {
        let apo = try? read("\u{FEFF}Preamp: -6.2 dB\r\nFilter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70\r\nFilter 2: ON PK Fc 1300 Hz Gain -1.6 dB Q 1.9\r\n").get()
        expect(apo?.filters.count == 2 && apo?.preampDB == -6.2 && apo?.name == "file", "Equalizer APO text")
        let rew = try? read("Filter Settings file\n\nFilter  1: ON  PK       Fc   63,0 Hz  Gain  -3.0 dB  Q  4.00\nFilter  2: ON  None\n").get()
        expect(rew?.filters == [EQFilter(kind: .peak, fc: 63, gainDB: -3, q: 4)], "REW text")

        let preset = """
        {"name":"HD 650","preamp":-5,"parametric":true,"bands":[
        {"type":0,"channels":0,"frequency":90,"q":0.8,"gain":0},
        {"type":4,"channels":0,"frequency":105,"q":0.7,"gain":5.5},
        {"type":3,"channels":0,"frequency":1300,"q":1.9,"gain":-1.6},
        {"type":5,"channels":0,"frequency":10000,"q":0.7,"gain":2}]}
        """
        let one = try? read(preset).get(), many = try? read("[\(preset)]").get()
        expect(one?.name == "HD 650" && one?.preampDB == -5 && one?.filters.map(\.kind) == [.lowShelf, .peak, .highShelf], "Poweramp preset")
        expect(one == many, "a list of presets reads the first")

        expect(message("GraphicEQ: 20 -1.0; 30 -2.0").hasPrefix("This file is a graphic EQ"))
        expect(message(preset.replacingOccurrences(of: "\"parametric\":true", with: "\"parametric\":false")).hasPrefix("This file is a graphic EQ"))
        expect(message(preset.replacingOccurrences(of: "\"type\":3", with: "\"type\":1")).contains("filter type"), "an unconfirmed type is refused, not guessed")
        for junk in ["", "hello", "{}", "[1,2]", "{\"bands\":[]}", "Preamp: -3 dB"] { expect(!message(junk).isEmpty, "junk was read: \(junk)") }
        expect(message("Filter 1: ON PK Fc nan Hz Gain 1 dB Q 1\nFilter 2: ON PK Fc 100 Hz Gain 1 dB Q 1").contains("not a number"))
        expect(message("Preamp: inf dB\nFilter 1: ON PK Fc 100 Hz Gain 1 dB Q 1").contains("not a number"))
        expect(message(String(repeating: " ", count: EQFile.maxBytes + 1)).contains("1 MB"))
    }

    func store() {
        MainActor.assumeIsolated {
            let suite = "aureon.test.gear"
            guard let d = UserDefaults(suiteName: suite) else { expect(false, "no test defaults"); return }
            d.removePersistentDomain(forName: suite)
            defer { d.removePersistentDomain(forName: suite) }
            let p = HeadphoneProfile(name: "HD 650", source: "oratory1990", filters: [EQFilter(kind: .peak, fc: 1000, gainDB: 2)])

            let a = GearStore(defaults: d)
            a.seed(current: p)
            expect(a.headphones.map(\.name) == ["HD 650"], "the EQ in use becomes the first headphone")
            let aria = a.add(name: "Aria", profile: nil)
            a.setSaved("HD 650", output: "uid")
            let b = GearStore(defaults: d)
            expect(b.headphones == a.headphones && b.savedEQ == ["uid": "HD 650"], "round trip")

            for h in b.headphones { b.remove(h.id) }
            let c = GearStore(defaults: d)
            c.seed(current: p)
            expect(c.headphones.isEmpty, "a removed headphone stays removed")

            let h = a.headphones[0], none = a.headphones.first { $0.id == aria }!
            expect(GearStore.isOn(h, HeadphoneEQSettings(enabled: true, profile: p)))
            expect(!GearStore.isOn(h, HeadphoneEQSettings(enabled: false, profile: p)))
            expect(!GearStore.isOn(h, HeadphoneEQSettings(enabled: true, profile: HeadphoneProfile(name: "other"))))
            expect(!GearStore.isOn(none, HeadphoneEQSettings(enabled: true)), "no EQ is never on")
        }
    }
}

func gearTests() -> [(String, TestFn)] {
    let t = GearTests()
    return [("gear.eqFiles", t.eqFiles), ("gear.store", t.store)]
}
