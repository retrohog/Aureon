import Foundation

// The hi-res check on made-up signals, the choice between copies, the play log and the listening report. No files of the user's, no audio device.

struct InsightTests {
    let dir = tempDir("insight")

    /// One period of tones on every FFT bin from 100 Hz to `top`, repeated: a flat spectrum that stops exactly at `top`.
    private func tones(upTo top: Double, rate: Double, level: Double = 0.1) -> [Float] {
        let n = SpectrumAccumulator.size, binHz = rate / Double(n)
        let first = max(1, Int(100 / binHz)), last = min(n / 2 - 1, Int(top / binHz))
        var one = [Double](repeating: 0, count: n)
        var seed: UInt64 = 7
        let amplitude = level / (Double(last - first + 1) / 2).squareRoot()
        for k in first...last {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let phase = Double(seed >> 40) / Double(1 << 24) * 2 * Double.pi
            let w = 2 * Double.pi * Double(k) / Double(n)
            for i in 0..<n { one[i] += amplitude * sin(w * Double(i) + phase) }
        }
        let period = one.map { Float($0) }
        return period + period + period
    }

    private func check(_ top: Double, _ rate: Double, level: Double = 0.1) -> HiResReport {
        HiResAnalyzer.analyze(samples: tones(upTo: top, rate: rate, level: level), sampleRate: rate)
    }

    func genuine() {
        let r = check(44_000, 96_000)
        expect(r.verdict == .genuine, "content up to 44 kHz: \(r.verdict) \(r.reason) \(r.cutoffHz ?? 0)")
        expect(r.bands.count == 192)
    }

    func upsampled() {
        for top in [22_000.0, 24_000.0] {
            let r = check(top, 96_000)
            expect(r.verdict == .upsampled, "stops at \(top): \(r.verdict) \(r.reason) \(r.cutoffHz ?? 0)")
            expect(abs((r.cutoffHz ?? 0) - top) <= 500, "cut-off: \(r.cutoffHz ?? 0)")
        }
    }

    func lossy() {
        for rate in [44_100.0, 96_000.0] {
            let r = check(16_000, rate)
            expect(r.verdict == .lossy, "16 kHz shelf at \(rate): \(r.verdict) \(r.reason) \(r.cutoffHz ?? 0)")
        }
        let cd = check(21_500, 44_100)
        expect(cd.verdict != .lossy && cd.verdict != .upsampled, "a full CD is not suspicious: \(cd.verdict)")
    }

    func cannotTell() {
        let dull = check(6_000, 96_000)
        expect(dull.verdict == .unclear && dull.reason == .dull, "dull: \(dull.verdict) \(dull.reason)")
        let quiet = check(22_000, 96_000, level: 0.00001)
        expect(quiet.verdict == .unclear && quiet.reason == .quiet, "quiet: \(quiet.verdict) \(quiet.reason)")
        let short = HiResAnalyzer.analyze(samples: [0, 0, 0], sampleRate: 96_000)
        expect(short.verdict == .unclear && short.reason == .tooShort)
    }

    func paddedBits() {
        let padded: [Int32] = (0..<4_000).map { Int32(($0 % 200) - 100) &* 65_536 }
        let full: [Int32] = (0..<4_000).map { Int32(($0 % 200) - 100) &* 256 }
        for (x, isPadded) in [(padded, true), (full, false), ([Int32](repeating: 0, count: 4_000), false)] {
            var nonZero = 0, low = 0
            x.withUnsafeBufferPointer { p in if let b = p.baseAddress { HiResAnalyzer.countLowByte(b, count: p.count, nonZero: &nonZero, usingLowByte: &low) } }
            expect(HiResAnalyzer.paddedBits(nonZero: nonZero, usingLowByte: low) == isPadded, "padded \(isPadded): \(nonZero) \(low)")
        }
    }

    func cacheRoundTrip() {
        let file = dir.appendingPathComponent("a.bin")
        try? Data([1, 2, 3]).write(to: file)
        let cache = HiResCache(directory: dir.appendingPathComponent("cache", isDirectory: true))
        let r = HiResReport(verdict: .upsampled, cutoffHz: 22_250, sampleRate: 96_000, sourceBits: 24, codec: "FLAC", bands: [-30, -40])
        cache.store(r, path: file.path)
        expect(HiResCache(directory: dir.appendingPathComponent("cache", isDirectory: true)).cached(path: file.path) == r, "read back from disk")
        try? Data([1, 2, 3, 4]).write(to: file)
        expect(cache.cached(path: file.path) == nil, "a changed file is checked again")
        expect(HiResScan.flag([r, r]) == "Likely upsampled" && HiResScan.flag([]) == nil)
    }

    func bestCopy() {
        let hi = VersionFigures(label: "FLAC 24/96", lossy: false, sampleRate: 96_000, bitDepth: 24, dr: 8, verdict: .upsampled, cutoffHz: 22_250)
        let cd = VersionFigures(label: "FLAC 16/44.1", lossy: false, sampleRate: 44_100, bitDepth: 16, dr: 12, verdict: .genuine)
        let mp3 = VersionFigures(label: "MP3", lossy: true, sampleRate: 44_100, bitDepth: 16, dr: 14)
        let a = VersionFinder.best([hi, cd, mp3])
        expect(a.index == 1 && a.why.contains("dynamic range"), "more dynamic range wins: \(a)")
        var same = hi; same.dr = 12; same.verdict = .genuine
        expect(VersionFinder.best([cd, same]).index == 1, "with equal range the real resolution decides")
        expect(VersionFinder.best([mp3, hi]).index == 1, "lossless beats lossy")
        expect(VersionFinder.best([cd, cd]).why.contains("about the same"))
    }

    func playLog() {
        let file = dir.appendingPathComponent("log.jsonl")
        try? FileManager.default.removeItem(at: file)
        let log = PlayLog(file: file, limit: 3)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func play(_ id: UUID, _ title: String, from: Double, seconds: Int) {
            for s in 0...seconds { log.feed(id: id, path: "/m/\(title)", title: title, artist: "A", album: "B", duration: 300, playing: true, now: start.addingTimeInterval(from + Double(s))) }
        }
        play(UUID(), "one", from: 0, seconds: 90)
        play(UUID(), "skipped", from: 100, seconds: 4)
        play(UUID(), "two", from: 200, seconds: 30)
        let e = log.entries()
        expect(e.map(\.title) == ["one", "two"], "short plays are left out: \(e.map(\.title))")
        expect(abs((e.first?.seconds ?? 0) - 90) < 0.5 && abs((e.last?.seconds ?? 0) - 30) < 0.5, "seconds heard: \(e.map(\.seconds))")
        expect(PlayLog(file: file, limit: 3).entries() == e, "read back, one line per play")
        play(UUID(), "three", from: 300, seconds: 20)
        play(UUID(), "four", from: 400, seconds: 20)
        expect(log.entries().map(\.title) == ["two", "three", "four"], "capped, newest kept")
        expect(PlayLog.parse(Data("not json\n{}\n".utf8), limit: 5).entries.isEmpty)
    }

    func report() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        let y2023 = 1_700_000_000.0, y2024 = 1_720_000_000.0
        let entries = [PlayLogEntry(date: y2023, path: "/a", title: "S", artist: "X", album: "L", seconds: 100),
                       PlayLogEntry(date: y2024, path: "/a", title: "S", artist: "X", album: "L", seconds: 200),
                       PlayLogEntry(date: y2024 + 60, path: "/b", title: "T", artist: "Y", album: "", seconds: 50)]
        let r = ListeningReport.make(entries, year: 2024, tracks: [:], calendar: cal)
        expect(r.plays == 2 && r.seconds == 250 && r.artists.map(\.name) == ["X", "Y"] && r.albums.count == 1, "one year only: \(r)")
        expect(r.formats == [ListeningReport.Share(name: "Unknown", seconds: 250)])
        expect(r.busiestHour != nil && r.since == Date(timeIntervalSince1970: y2023))
        expect(ListeningReport.years(entries, calendar: cal) == [2024, 2023])
    }
}

func insightTests() -> [(String, TestFn)] {
    let t = InsightTests()
    return [("insight.genuine", t.genuine), ("insight.upsampled", t.upsampled), ("insight.lossy", t.lossy), ("insight.cannotTell", t.cannotTell), ("insight.paddedBits", t.paddedBits),
            ("insight.hiResCache", t.cacheRoundTrip), ("insight.bestCopy", t.bestCopy), ("insight.playLog", t.playLog), ("insight.report", t.report)]
}
