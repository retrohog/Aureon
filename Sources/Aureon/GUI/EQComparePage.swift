import SwiftUI

// Two EQ settings side by side, switched while the music plays, with a blind test. What is heard is handed straight to the engine through
// `DSPModel.apply`, so the DSP draft (and every saved profile) stays as it was until the page is left with another side chosen.

/// The arithmetic of the comparison: responses from the same biquad formulas the headphone EQ uses, and an estimate of loudness.
enum EQCompare {
    static let sampleRate = 48_000.0

    static func filter(_ b: EQBand) -> EQFilter {
        let kind: EQFilter.Kind
        switch b.kind {
        case .peak: kind = .peak
        case .lowShelf: kind = .lowShelf
        case .highShelf: kind = .highShelf
        case .lowCut: kind = .highPass
        case .highCut: kind = .lowPass
        }
        return EQFilter(kind: kind, fc: b.frequency, gainDB: b.gainDB, q: b.kind == .peak ? max(b.q, 0.05) : 0.707, enabled: b.enabled)
    }

    static func sections(_ s: EQSettings) -> [BiquadSection] {
        s.bands.prefix(10).filter(\.enabled).compactMap { BiquadSection.coefficients(filter($0), sampleRate: sampleRate) }
    }

    /// The bands' combined response at `f`, without the pre-amp.
    static func responseDB(_ sections: [BiquadSection], atHz f: Double) -> Double {
        sections.reduce(0) { $0 + $1.responseDB(atHz: f, sampleRate: sampleRate) }
    }

    /// How much a frequency counts towards how loud typical music sounds, per step of a logarithmic grid: even energy per octave, less
    /// in the lowest and highest octaves, then the ear-like K weighting reduced to its high-pass and high shelf.
    static func weight(_ f: Double) -> Double {
        let low = pow(f / 60, 2), high = pow(f / 10_000, 2)
        let spectrum = (low / (1 + low)) / (1 + high)
        let rumble = pow(f / 38, 4)
        let ear = rumble / (1 + rumble)
        let lift = pow(f / 1700, 2)
        let shelf = (1 + lift * pow(10, 0.4)) / (1 + lift)
        return spectrum * ear * shelf
    }

    /// Estimated change in loudness the settings make, in dB, pre-amp included.
    static func loudnessDB(_ s: EQSettings) -> Double {
        let sec = sections(s)
        var power = 0.0, total = 0.0
        for i in 0..<120 {
            let f = 20 * pow(1000, Double(i) / 119)
            let w = weight(f)
            power += w * pow(10, responseDB(sec, atHz: f) / 10)
            total += w
        }
        return 10 * log10(power / total) + s.effectivePreampDB
    }

    /// What to take off each side so both are as loud as the quieter one. Never positive, so it cannot add clipping.
    static func trims(_ a: EQSettings, _ b: EQSettings) -> (a: Double, b: Double) {
        let la = loudnessDB(a), lb = loudnessDB(b), quieter = min(la, lb)
        return (quieter - la, quieter - lb)
    }

    /// The settings as they are played: switched on, with the pre-amp fixed at its effective value plus the trim.
    static func matched(_ s: EQSettings, trim: Double) -> EQSettings {
        var m = s
        m.preampDB = s.effectivePreampDB + trim
        m.autoPreamp = false
        m.enabled = true
        return m
    }

    static func audible(_ s: EQBand) -> Bool { s.enabled && (s.kind == .lowCut || s.kind == .highCut || s.gainDB != 0) }
}

@MainActor
final class EQCompareModel: ObservableObject {
    static let shared = EQCompareModel()

    enum Choice: Equatable { case a, b, x }

    @Published private(set) var a = EQSettings()
    @Published private(set) var b = EQSettings()
    @Published private(set) var aName = "Current settings"
    @Published private(set) var bName = "Flat"
    @Published private(set) var side = ABXSlot.a
    @Published private(set) var session: ABXSession?
    @Published private(set) var choice = Choice.a       // during a blind test
    @Published var trialCount = 10

    private weak var dsp: DSPModel?
    private var initialA = EQSettings()
    private var pushScheduled = false
    private var trialStarted = Date()

    private init() { b.enabled = true }

    var testing: Bool { session != nil }
    var inTrial: Bool { session.map { !$0.finished } ?? false }
    var trims: (a: Double, b: Double) { EQCompare.trims(a, b) }

    func begin(_ model: DSPModel) {
        dsp = model
        var now = model.draft.eq
        now.enabled = true
        a = now; initialA = now
        aName = model.active?.name ?? "Current settings"
        side = .a; session = nil; choice = .a
        push()
    }

    /// Leaving the page: the chosen side stays in the DSP settings as an unsaved change. Untouched, everything goes back as it was.
    func end() {
        guard let dsp else { return }
        let picked = side == .a ? a : b
        if side != .a || a != initialA {
            var d = dsp.draft
            d.eq = picked; d.enabled = true
            dsp.draft = d
        }
        dsp.applyNow()
        self.dsp = nil; session = nil; side = .a
    }

    private var audibleSlot: ABXSlot {
        guard let s = session else { return side }
        switch choice {
        case .a: return .a
        case .b: return .b
        case .x: return s.currentX ?? .a
        }
    }

    private func push() {
        guard let dsp else { return }
        let t = trims, slot = audibleSlot
        var d = dsp.draft
        d.enabled = true
        d.eq = EQCompare.matched(slot == .a ? a : b, trim: slot == .a ? t.a : t.b)
        dsp.apply(d)
    }

    /// Dragging a dot changes the settings many times a second: the engine gets them at most every 60 ms.
    private func pushSoon() {
        guard !pushScheduled else { return }
        pushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pushScheduled = false
                self.push()
            }
        }
    }

    // MARK: editing

    func listen(_ s: ABXSlot) { guard !testing else { return }; side = s; push() }

    func setBand(_ slot: ABXSlot, _ index: Int, frequency: Double, gainDB: Double) {
        guard !inTrial else { return }
        var s = slot == .a ? a : b
        guard s.bands.indices.contains(index) else { return }
        s.bands[index].frequency = frequency
        s.bands[index].gainDB = gainDB
        if slot == .a { a = s } else { b = s }
        pushSoon()
    }

    func load(_ slot: ABXSlot, _ settings: EQSettings, name: String) {
        guard !inTrial else { return }
        var s = settings
        s.enabled = true
        if slot == .a { a = s; aName = name } else { b = s; bName = name }
        push()
    }

    func copyAToB() { guard !inTrial else { return }; b = a; bName = aName + " (copy)"; push() }

    // MARK: blind test

    func startTest() { session = ABXSession(count: trialCount); choice = .a; trialStarted = Date(); push() }
    func stopTest() { session = nil; choice = .a; push() }

    func select(_ c: Choice) {
        guard inTrial else { return }
        if c != choice { session?.noteSwitch() }
        choice = c
        push()
    }

    /// Playback returns to A after each answer, so a change of X is never heard as it happens.
    func answer(_ s: ABXSlot) {
        guard var sess = session, !sess.finished else { return }
        sess.answer(s, seconds: Date().timeIntervalSince(trialStarted))
        session = sess
        choice = .a
        trialStarted = Date()
        push()
    }
}

/// Shown in place of the DSP page's cards.
struct EQComparePage: View {
    let done: () -> Void
    @EnvironmentObject var dsp: DSPModel
    @ObservedObject private var c = EQCompareModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) { EQComparePanel(slot: .a).frame(minWidth: 380); EQComparePanel(slot: .b).frame(minWidth: 380) }
                VStack(spacing: 16) { EQComparePanel(slot: .a); EQComparePanel(slot: .b) }
            }
            footer
            if c.testing { EQBlindPanel() }
        }
        .onAppear { c.begin(dsp) }
        .onDisappear { c.end() }
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Compare two EQs").font(Typo.serif(26, .medium))
                Text("The music keeps playing. Both sides are matched in loudness by estimate, so the louder one doesn't win.")
                    .font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !c.testing { RuleButton(title: "Switch to \(c.side == .a ? "B" : "A")", symbol: "arrow.left.arrow.right", filled: true) { c.listen(c.side == .a ? .b : .a) } }
            RuleButton(title: "Done", symbol: "checkmark") { done() }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Note(text: "The dashed line is the other EQ. Drag a dot to change a band while you listen.")
                Spacer(minLength: 8)
                RuleButton(title: "Copy A to B", symbol: "doc.on.doc") { c.copyAToB() }.disabled(c.inTrial)
                if !c.testing { RuleButton(title: "Start a blind test", symbol: "eye.slash") { c.startTest() }.disabled(c.a.bands == c.b.bands && c.a.preampDB == c.b.preampDB) }
            }
            Note(text: String(format: "Estimated loudness match: A %+.1f dB, B %+.1f dB. Curves are calculated from the filter settings. Plug-ins stay on for both sides. The side you leave on stays as an unsaved change; no profile is saved.", c.trims.a, c.trims.b))
        }
    }
}

struct EQComparePanel: View {
    let slot: ABXSlot
    @EnvironmentObject var dsp: DSPModel
    @ObservedObject private var c = EQCompareModel.shared

    private var mine: EQSettings { slot == .a ? c.a : c.b }
    private var heard: Bool { !c.testing && c.side == slot }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            title
            EQCompareChart(slot: slot, highlighted: heard)
            table
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(radius: 16, fill: heard ? 0.08 : 0.04)
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius(16), style: .continuous).strokeBorder(Brand.accent, lineWidth: heard ? 2 : 0))
    }

    private var title: some View {
        HStack(spacing: 14) {
            Button { c.listen(slot) } label: {
                Text(slot.label).font(Typo.sans(24, .bold)).frame(width: 52, height: 52)
                    .background(RoundedRectangle(cornerRadius: Metrics.radius(12), style: .continuous).fill(heard ? Brand.accent : Brand.ink.opacity(0.1)))
                    .foregroundStyle(heard ? Brand.onAccent : Brand.ink)
            }
            .buttonStyle(.plain).disabled(c.testing).help("Listen to \(slot.label)")
            VStack(alignment: .leading, spacing: 2) {
                Text(slot == .a ? c.aName : c.bName).font(Typo.sans(16, .semibold)).lineLimit(1)
                Text(c.testing ? "Blind test" : (heard ? "You are hearing this one" : "Ready")).font(Typo.sans(12.5)).foregroundStyle(heard ? Brand.accentText : Brand.inkSecondary)
            }
            Spacer(minLength: 0)
            loadMenu
        }
    }

    private var loadMenu: some View {
        Menu("Load") {
            ForEach(dsp.profiles) { p in Button(p.name) { c.load(slot, p.dsp.eq, name: p.name) } }
            if !dsp.profiles.isEmpty { Divider() }
            ForEach(EQPreset.all, id: \.name) { p in
                Button(p.name) { var s = EQSettings(); s.bands = p.apply(to: s.bands); c.load(slot, s, name: p.name) }
            }
        }
        .fixedSize().disabled(c.inTrial)
    }

    private var table: some View {
        let bands = mine.bands.filter(EQCompare.audible)
        return VStack(spacing: 4) {
            row("Band", "Frequency", "Gain", "Q").foregroundStyle(Brand.inkSecondary)
            if bands.isEmpty { Note(text: "Flat: no band changes the sound.") }
            ForEach(bands) { b in
                let cut = b.kind == .lowCut || b.kind == .highCut
                row(b.kind.title,
                    b.frequency >= 1000 ? String(format: "%.3g kHz", b.frequency / 1000) : String(format: "%.0f Hz", b.frequency),
                    cut ? "cut" : String(format: "%+.1f dB", b.gainDB),
                    b.kind == .peak ? String(format: "%.1f", b.q) : "")
            }
        }
        .font(Typo.sans(13)).monospacedDigit()
    }

    private func row(_ name: String, _ freq: String, _ gain: String, _ q: String) -> some View {
        HStack {
            Text(name).frame(maxWidth: .infinity, alignment: .leading)
            Text(freq).frame(width: 90, alignment: .trailing)
            Text(gain).frame(width: 80, alignment: .trailing)
            Text(q).frame(width: 44, alignment: .trailing)
        }
    }
}

/// Where the dots and curves go: 20 Hz to 20 kHz across, +12 to -12 dB down.
private struct EQPlot {
    let size: CGSize
    static let range = 12.0
    func x(_ f: Double) -> CGFloat { CGFloat(log10(f / 20) / 3) * size.width }
    func y(_ db: Double) -> CGFloat { CGFloat((Self.range - min(max(db, -Self.range), Self.range)) / (2 * Self.range)) * size.height }
    func frequency(_ x: CGFloat) -> Double { 20 * pow(1000, Double(min(max(x / max(size.width, 1), 0), 1))) }

    func curve(_ sections: [BiquadSection]) -> Path {
        var p = Path()
        for i in 0...160 {
            let f = 20 * pow(1000, Double(i) / 160)
            let point = CGPoint(x: x(f), y: y(EQCompare.responseDB(sections, atHz: f)))
            if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
        }
        return p
    }
}

private struct EQGrab { var index: Int; var frequency: Double; var gain: Double }

struct EQCompareChart: View {
    let slot: ABXSlot
    let highlighted: Bool
    @ObservedObject private var c = EQCompareModel.shared
    @StateObject private var grab = Box<EQGrab?>(nil)

    var body: some View {
        let mine = slot == .a ? c.a : c.b, other = slot == .a ? c.b : c.a
        let sections = EQCompare.sections(mine), behind = EQCompare.sections(other)
        let ink = highlighted ? Brand.accent : Brand.inkSecondary
        GeometryReader { g in
            let plot = EQPlot(size: g.size)
            ZStack {
                grid(plot)
                plot.curve(behind).stroke(Brand.inkTertiary, style: StrokeStyle(lineWidth: 1.5, dash: [5, 6]))
                plot.curve(sections).stroke(ink, style: StrokeStyle(lineWidth: 3, lineJoin: .round))
                ForEach(mine.bands.filter(\.enabled)) { b in
                    Circle().strokeBorder(ink, lineWidth: 2.5).background(Circle().fill(Brand.panel))
                        .frame(width: 12, height: 12)
                        .position(x: plot.x(min(max(b.frequency, 20), 20_000)), y: plot.y(EQCompare.responseDB(sections, atHz: b.frequency)))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag($0, plot) }.onEnded { _ in grab.v = nil })
        }
        .frame(height: 200)
        .accessibilityLabel(Text("Frequency response of side \(slot.label), with the other side behind it"))
    }

    private func grid(_ plot: EQPlot) -> some View {
        ZStack {
            Path { p in
                for db in [-12.0, -6, 0, 6, 12] { p.move(to: CGPoint(x: 0, y: plot.y(db))); p.addLine(to: CGPoint(x: plot.size.width, y: plot.y(db))) }
                for f in [100.0, 1000, 10_000] { p.move(to: CGPoint(x: plot.x(f), y: 0)); p.addLine(to: CGPoint(x: plot.x(f), y: plot.size.height)) }
            }
            .stroke(Brand.rule, lineWidth: 1)
            ForEach([-6.0, 0, 6], id: \.self) { db in
                Text(db == 0 ? "0" : String(format: "%+.0f", db)).font(Typo.sans(10)).foregroundStyle(Brand.inkTertiary).position(x: 12, y: plot.y(db) - 7)
            }
            ForEach([100.0, 1000, 10_000], id: \.self) { f in
                Text(f < 1000 ? "100" : (f < 10_000 ? "1k" : "10k")).font(Typo.sans(10)).foregroundStyle(Brand.inkTertiary).position(x: plot.x(f) + 14, y: plot.size.height - 8)
            }
        }
    }

    private func drag(_ v: DragGesture.Value, _ plot: EQPlot) {
        let mine = slot == .a ? c.a : c.b
        if grab.v == nil {
            let sections = EQCompare.sections(mine)
            var best: (Int, CGFloat)?
            for (i, b) in mine.bands.enumerated() where b.enabled {
                let d = hypot(plot.x(b.frequency) - v.startLocation.x, plot.y(EQCompare.responseDB(sections, atHz: b.frequency)) - v.startLocation.y)
                if d < 18, d < (best?.1 ?? .infinity) { best = (i, d) }
            }
            guard let hit = best else { return }
            grab.v = EQGrab(index: hit.0, frequency: mine.bands[hit.0].frequency, gain: mine.bands[hit.0].gainDB)
        }
        guard let g = grab.v, mine.bands.indices.contains(g.index) else { return }
        let moved = abs(v.translation.width) > 2 || abs(v.translation.height) > 2
        guard moved else { return }
        let kind = mine.bands[g.index].kind
        let f = (plot.frequency(plot.x(g.frequency) + v.translation.width) * 10).rounded() / 10
        let raw = g.gain - Double(v.translation.height / max(plot.size.height, 1)) * 2 * EQPlot.range
        let gain = kind == .lowCut || kind == .highCut ? g.gain : min(max((raw * 2).rounded() / 2, -12), 12)
        c.setBand(slot, g.index, frequency: f, gainDB: gain)
    }
}

/// The blind test: X is one of the two sides, drawn by the same trials and statistics as the ABX page.
struct EQBlindPanel: View {
    @ObservedObject private var c = EQCompareModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Blind test").font(Typo.serif(18, .medium))
            if let s = c.session {
                if s.finished { results(s) } else { running(s) }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(radius: 16)
    }

    private func running(_ s: ABXSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trial \(s.index + 1) of \(s.total). X is A or B. \(ABXStats.needed(trials: s.total)) right answers give p < 0.05.")
                .font(Typo.sans(13)).monospacedDigit()
            HStack(spacing: 12) {
                RuleButton(title: "Hear A", filled: c.choice == .a) { c.select(.a) }
                RuleButton(title: "Hear X", filled: c.choice == .x) { c.select(.x) }
                RuleButton(title: "Hear B", filled: c.choice == .b) { c.select(.b) }
                Spacer()
                RuleButton(title: "X is A", symbol: "a.square") { c.answer(.a) }
                RuleButton(title: "X is B", symbol: "b.square") { c.answer(.b) }
                RuleButton(title: "Stop", symbol: "xmark") { c.stopTest() }
            }
        }
    }

    private func results(_ s: ABXSession) -> some View {
        let ci = s.interval
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(s.correct) of \(s.answered) correct, p = \(ABXSession.format(s.pValue))").font(Typo.sans(16, .semibold)).monospacedDigit()
            Note(text: String(format: "95 %% interval for the hit rate: %.0f to %.0f %%.", ci.low * 100, ci.high * 100))
            Note(text: s.verdict + " Loudness was matched by estimate, so a small level difference may remain.")
            HStack(spacing: 12) {
                RuleButton(title: "New test", symbol: "arrow.counterclockwise") { c.startTest() }
                RuleButton(title: "Close", symbol: "xmark") { c.stopTest() }
            }
        }
    }
}
