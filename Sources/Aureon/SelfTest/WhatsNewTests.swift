import Foundation

/// When the screen after an update is due.
struct WhatsNewTests {
    private func due(_ running: String?, _ seen: String?, updating: Bool = true) -> Bool {
        WhatsNewModel.isDue(running: running, seen: seen, updating: updating, news: ["1.1"])
    }

    func shownOncePerVersionWithNews() {
        expect(due("1.1.0", nil), "from 1.0, which wrote no key")
        expect(due("1.1.1", nil), "from 1.0 straight to a hotfix")
        expect(due("1.1.0", "1.0.0"), "a lower version was seen")
        expect(!due("1.1.0", "1.1.0"), "seen already")
        expect(!due("1.1.1", "1.1.0"), "a hotfix does not repeat it")
        expect(!due("1.1.0", "1.2.0"), "back from a later version")
        expect(!due("1.1.0", nil, updating: false), "a new install sees the setup instead")
        expect(!due("1.0.1", nil), "no news for this version")
        expect(!due(nil, nil), "not a built app")
    }

    func theListIsThere() {
        expect(WhatsNewModel.news.values.allSatisfy { !$0.isEmpty && Set($0.map(\.name)).count == $0.count })
        expect(WhatsNewModel.series("2") == "2.0" && WhatsNewModel.series("1.10.3") == "1.10")
    }
}
