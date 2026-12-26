import Foundation

struct AddonPagesTests {
    func theRecapCardKeepsToItsSeason() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }
        let enough = YearRecap.minimumPlays
        expect(RecapCard.year(on: day(2026, 11, 30), plays: enough, calendar: cal) == nil, "not before December")
        expect(RecapCard.year(on: day(2026, 12, 1), plays: enough, calendar: cal) == 2026)
        expect(RecapCard.year(on: day(2027, 1, 31), plays: enough, calendar: cal) == 2026, "January is about the year just gone")
        expect(RecapCard.year(on: day(2027, 2, 1), plays: enough, calendar: cal) == nil, "not after January")
        expect(RecapCard.year(on: day(2026, 12, 15), plays: enough - 1, calendar: cal) == nil, "too few plays")
    }
}

func addonPagesTests() -> [(String, TestFn)] {
    let t = AddonPagesTests()
    return [("addons.recapCard", t.theRecapCardKeepsToItsSeason)]
}
