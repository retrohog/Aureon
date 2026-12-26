import Foundation

struct KaraokeTests {
    func pureRules() {
        let line = LyricLine(id: 0, time: 10, text: "ab abcde")
        let w = KaraokeFill.words(line, end: 19, ends: [])
        expect(w.count == 2 && w[0].start == 10 && abs(w[0].end - 13) < 1e-9 && abs(w[1].end - 19) < 1e-9, "the line's time is shared by letters")
        let timed = LyricLine(id: 0, time: 1, text: "a b", words: [LyricWord(start: 1, text: "a "), LyricWord(start: 2, text: "b")])
        expect(KaraokeFill.words(timed, end: 9, ends: [2, 3]).map(\.end) == [2, 3], "word times are kept")
        expect(KaraokeFill.snapped(0.95) == 1 && KaraokeFill.snapped(-1) == 0 && KaraokeFill.snapped(1.97) == 2 && KaraokeFill.snapped(0.5) == 0.5, "the marks catch the plug")
        expect(KaraokeFill.stepped(0.9, by: 0.1) == 1 && KaraokeFill.stepped(2, by: 0.1) == 2, "arrow keys land on the marks")
        expect(KaraokeFill.spoken(1) == "Whole song" && KaraokeFill.spoken(1.5) == "Music at 50 per cent")
        for c in [RGB(1, 1, 1), RGB(1, 0.9, 0.1), RGB(0, 0, 0)] {
            expect(WCAG.contrast(RGB(1, 1, 1), KaraokeFill.dark(c, limit: 0.17)) >= 4.5, "white text reads on any cover")
        }
    }
}
