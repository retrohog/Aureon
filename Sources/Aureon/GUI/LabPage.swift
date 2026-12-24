import SwiftUI
import AppKit
import AVFoundation
import CoreAudio
import UniformTypeIdentifiers

// The Lab page: three measuring tools. Bit-perfect proof and DAC against DAC are here; room correction is in RoomMeasurementView.

enum LabShared {
    /// Recording needs the system's permission, for microphones and digital inputs alike.
    static func inputAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    static let refused = "Aureon may not record audio. Allow it in System Settings, Privacy & Security, Microphone."

    /// Stops whatever else is using the outputs. Returns why the tool cannot start, or nil.
    @MainActor static func claimDevices() -> String? {
        ABXModel.shared.release()
        guard let m = AppDelegate.model else { return nil }
        if m.djMode { return "Leave DJ mode first." }
        if m.isActive { m.player.stop() }
        return nil
    }

    @MainActor static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func describe(_ error: Error) -> String {
        if error is CancellationError { return "Stopped." }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

struct LabOutputPicker: View {
    let title: String
    @Binding var selection: AudioDeviceID
    let devices: [OutputDeviceInfo]
    var body: some View {
        Picker(title, selection: $selection) {
            Text("Choose…").tag(AudioDeviceID(0))
            ForEach(devices) { Text($0.name).tag($0.id) }
        }
    }
}

struct LabInputPicker: View {
    let title: String
    @Binding var selection: AudioDeviceID
    let devices: [InputDeviceInfo]
    var body: some View {
        Picker(title, selection: $selection) {
            Text("Choose…").tag(AudioDeviceID(0))
            ForEach(devices) { Text($0.name).tag($0.id) }
        }
    }
}

// MARK: - Bit-perfect model

@MainActor
final class LoopbackModel: ObservableObject {
    static let shared = LoopbackModel()

    @Published var outputs: [OutputDeviceInfo] = []
    @Published var inputs: [InputDeviceInfo] = []
    @Published var output: AudioDeviceID = 0 { didSet { if oldValue != output { confirmed = false } } }
    @Published var input: AudioDeviceID = 0
    /// First channel of the pair, counted from 1.
    @Published var outChannel = 1 { didSet { if oldValue != outChannel { confirmed = false } } }
    @Published var inChannel = 1
    @Published var bits = 24
    @Published var rate = 44_100.0
    @Published var everyRate = false
    @Published var confirmed = false
    @Published private(set) var busy = false
    @Published private(set) var progress = ""
    @Published private(set) var reports: [LoopbackRateReport] = []
    @Published private(set) var message: String?

    private var abortFlag = Atomic<Bool>(false)

    func refresh() {
        outputs = listOutputDevices()
        inputs = InputDeviceInfo.all()
        if !outputs.contains(where: { $0.id == output }) { output = 0 }
        if !inputs.contains(where: { $0.id == input }) { input = 0 }
    }

    var canRun: Bool { !busy && output != 0 && input != 0 && confirmed }

    func abort() { abortFlag.store(true, ordering: .relaxed) }

    func run() {
        guard canRun else { return }
        if let why = LoopbackRun.refusal(for: output) { message = why; return }
        if let why = LabShared.claimDevices() { message = why; return }
        let flag = Atomic<Bool>(false)
        abortFlag = flag
        busy = true; message = nil; reports = []
        let (o, i, oc, ic, b) = (output, input, outChannel - 1, inChannel - 1, bits)
        let rates = everyRate ? LoopbackRun.rates : [rate]
        Task {
            defer { busy = false; progress = ""; confirmed = false }
            guard await LabShared.inputAllowed() else { message = LabShared.refused; return }
            for r in rates {
                progress = "Playing and recording at \(formatRate(r))…"
                do {
                    let report = try await Task.detached(priority: .userInitiated) {
                        try LoopbackRun.test(output: o, input: i, outFirst: oc, inFirst: ic, rate: r, bits: b, abort: flag)
                    }.value
                    reports.append(report)
                } catch {
                    message = LabShared.describe(error)
                    return
                }
            }
        }
    }

    var reportText: String {
        let out = outputs.first { $0.id == output }?.name ?? "?"
        let inp = inputs.first { $0.id == input }?.name ?? "?"
        var lines = ["Aureon bit-perfect test", "Output: \(out), channels \(outChannel) and \(outChannel + 1)",
                     "Input: \(inp), channels \(inChannel) and \(inChannel + 1)", "Test signal: \(bits)-bit pseudo-random noise", ""]
        for r in reports { lines += r.lines }
        lines.append("")
        lines.append("This covers the path between these two devices at these settings, from Aureon's test signal; it does not measure the analogue side.")
        return lines.joined(separator: "\n")
    }
}

// MARK: - DAC comparison model

@MainActor
final class DACCompareModel: ObservableObject {
    static let shared = DACCompareModel()

    enum Choice: Equatable { case a, b, x }

    @Published var outputs: [OutputDeviceInfo] = []
    @Published var inputs: [InputDeviceInfo] = []
    @Published var deviceA: AudioDeviceID = 0 { didSet { if oldValue != deviceA { stop() } } }
    @Published var deviceB: AudioDeviceID = 0 { didSet { if oldValue != deviceB { stop() } } }
    @Published var mic: AudioDeviceID = 0
    @Published private(set) var url: URL?
    /// The common level for both, dB. Starts low.
    @Published var levelDB = -30.0 { didSet { applyGains() } }
    /// Positive turns A down, negative turns B down.
    @Published var offsetDB = 0.0 { didSet { applyGains() } }
    @Published private(set) var running = false
    @Published private(set) var choice = Choice.a
    @Published private(set) var session: ABXSession?
    @Published var trialCount = 16
    @Published private(set) var busy = false
    @Published private(set) var message: String?

    private var engine: DACCompareEngine?
    private var trialStarted = Date()
    private var abortFlag = Atomic<Bool>(false)

    func refresh() {
        outputs = listOutputDevices()
        inputs = InputDeviceInfo.all()
        if !outputs.contains(where: { $0.id == deviceA }) { deviceA = 0 }
        if !outputs.contains(where: { $0.id == deviceB }) { deviceB = 0 }
        if !inputs.contains(where: { $0.id == mic }) { mic = 0 }
    }

    var ready: Bool { url != nil && deviceA != 0 && deviceB != 0 && deviceA != deviceB && !busy }
    var inTest: Bool { session.map { !$0.finished } ?? false }
    var names: (a: String, b: String) {
        (outputs.first { $0.id == deviceA }?.name ?? "A", outputs.first { $0.id == deviceB }?.name ?? "B")
    }

    func chooseSong() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audio]
        p.allowsMultipleSelection = false
        p.message = "Choose a song to play on both outputs"
        if p.runModal() == .OK, let u = p.url { stop(); url = u }
    }

    func start() {
        guard ready, !running, let url else { return }
        if let why = LabShared.claimDevices() { message = why; return }
        do {
            let e = try DACCompareEngine(path: url.path, a: deviceA, b: deviceB)
            engine = e
            applyGains()
            try e.start()
            e.core.selected.store(0, ordering: .relaxed)
            e.core.playing.store(true, ordering: .relaxed)
            choice = .a
            running = true
            message = e.conversion.map { "Played \($0)." }
        } catch {
            engine = nil
            message = LabShared.describe(error)
        }
    }

    func stop() {
        abortFlag.store(true, ordering: .relaxed)
        engine?.stop()
        engine = nil
        running = false
        session = nil
        choice = .a
    }

    private func applyGains() {
        guard let engine else { return }
        let g = DACCompareCore.gains(levelDB: levelDB, offsetDB: offsetDB)
        engine.core.setGain(g.a, side: 0)
        engine.core.setGain(g.b, side: 1)
    }

    func select(_ c: Choice) {
        guard let engine else { return }
        let slot: ABXSlot
        switch c {
        case .a: slot = .a
        case .b: slot = .b
        case .x:
            guard let x = session?.currentX else { return }
            slot = x
        }
        engine.core.selected.store(slot.rawValue, ordering: .relaxed)
        if c != choice, inTest { session?.noteSwitch() }
        choice = c
    }

    func startTest() {
        guard running else { return }
        session = ABXSession(count: trialCount)
        trialStarted = Date()
        select(.x)
    }

    func stopTest() { session = nil; if choice == .x { select(.a) } }

    func answer(_ s: ABXSlot) {
        guard var sess = session, !sess.finished, let engine else { return }
        sess.answer(s, seconds: Date().timeIntervalSince(trialStarted))
        session = sess
        trialStarted = Date()
        if sess.finished { select(.a); return }
        // a new X may be the other output: a short silence first, so that the change itself tells nothing
        guard choice == .x, let next = sess.currentX else { return }
        engine.core.playing.store(false, ordering: .relaxed)
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard self.engine === engine else { return }
            if choice == .x { engine.core.selected.store(next.rawValue, ordering: .relaxed) }
            engine.core.playing.store(true, ordering: .relaxed)
        }
    }

    /// Plays the same noise on each output and sets the offset from what the microphone hears.
    func matchByMicrophone() {
        guard !busy, mic != 0, deviceA != 0, deviceB != 0, deviceA != deviceB else { return }
        stop()
        if let why = LabShared.claimDevices() { message = why; return }
        let flag = Atomic<Bool>(false)
        abortFlag = flag
        busy = true
        message = "Playing noise on each output. Keep the microphone still."
        let (a, b, m) = (deviceA, deviceB, mic)
        let gain = DACCompareCore.gains(levelDB: levelDB, offsetDB: 0).a
        Task {
            defer { busy = false }
            guard await LabShared.inputAllowed() else { message = LabShared.refused; return }
            do {
                let found = try await Task.detached(priority: .userInitiated) {
                    let la = try DACLevelMatch.measure(output: a, mic: m, gain: gain, abort: flag)
                    let lb = try DACLevelMatch.measure(output: b, mic: m, gain: gain, abort: flag)
                    return DACLevelMatch.offset(levelA: la, levelB: lb)
                }.value
                offsetDB = found
                message = String(format: "Offset set to %+.1f dB from the microphone. Check it by ear.", found)
            } catch {
                message = LabShared.describe(error)
            }
        }
    }

    var resultsText: String {
        guard let s = session else { return "" }
        let ci = s.interval
        var lines = ["Aureon DAC comparison", "A: \(names.a)", "B: \(names.b)", "Song: \(url?.lastPathComponent ?? "")",
                     String(format: "Level %+.1f dB, offset %+.1f dB", levelDB, offsetDB),
                     "Score: \(s.correct) of \(s.answered)",
                     "p-value (one-sided binomial): \(ABXSession.format(s.pValue))",
                     String(format: "95%% confidence interval for the hit rate: %.0f%% – %.0f%%", ci.low * 100, ci.high * 100), ""]
        for (i, t) in s.trials.enumerated() {
            lines.append("\(i + 1). X = \(t.x.label), answered \(t.answer?.label ?? "-") \(t.correct == true ? "✓" : "✗")")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Page

struct LabPage: View {
    enum Tool: String, CaseIterable { case loopback = "Bit-perfect", dacs = "DAC vs DAC", room = "Room correction" }
    @StateObject private var tool = Box(Tool.loopback)

    var body: some View {
        PageScaffold(title: "Lab", subtitle: "Measure what you hear") {
            SegmentedChoice(selection: $tool.v, items: Tool.allCases, label: { $0.rawValue })
                .frame(maxWidth: 520)
            switch tool.v {
            case .loopback: LoopbackView()
            case .dacs: DACCompareView()
            case .room: RoomMeasurementView()
            }
        }
    }
}

struct LoopbackView: View {
    @ObservedObject private var x = LoopbackModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Card(title: "Bit-perfect proof", subtitle: "Plays a known signal and records it on a digital input, then compares every sample.") {
                Note(text: "You need a digital loopback: an S/PDIF or AES cable from the output back to an input, or a loopback audio device. The test signal is loud-sounding noise, never connect speakers or headphones to the output under test.")
                devices
                options
                Toggle("I confirm no speakers or headphones are connected to this output", isOn: $x.confirmed)
                    .disabled(x.busy)
                actions
            }
            if !x.reports.isEmpty { results }
        }
        .onAppear { x.refresh() }
        .onDisappear { x.abort() }
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabOutputPicker(title: "Output", selection: $x.output, devices: x.outputs)
            Stepper("Output channels \(x.outChannel) and \(x.outChannel + 1)", value: $x.outChannel, in: 1...63).fixedSize()
            LabInputPicker(title: "Digital input", selection: $x.input, devices: x.inputs)
            Stepper("Input channels \(x.inChannel) and \(x.inChannel + 1)", value: $x.inChannel, in: 1...63).fixedSize()
        }
        .disabled(x.busy)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Test depth", selection: $x.bits) { Text("24-bit").tag(24); Text("16-bit").tag(16) }
            Picker("Sample rate", selection: $x.rate) { ForEach(LoopbackRun.rates, id: \.self) { Text(formatRate($0)).tag($0) } }
                .disabled(x.everyRate)
            Toggle("Repeat for every rate both devices offer", isOn: $x.everyRate)
        }
        .disabled(x.busy)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if x.busy {
                    RuleButton(title: "Stop", symbol: "stop.fill", filled: true) { x.abort() }
                    ProgressView().controlSize(.small)
                    Text(x.progress).font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary)
                } else {
                    RuleButton(title: "Run Test", symbol: "checkmark.seal", filled: true) { x.run() }
                        .disabled(!x.canRun).opacity(x.canRun ? 1 : 0.4)
                }
            }
            if let m = x.message { Note(text: m, color: Brand.caution) }
        }
    }

    private var results: some View {
        Card(title: "Result") {
            ForEach(x.reports, id: \.rate) { r in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: r.result?.cause == .identical ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .foregroundStyle(r.result?.cause == .identical ? Brand.accentText : Brand.caution)
                        Text("\(formatRate(r.rate)): \(r.summary)").font(Typo.sans(13, .medium))
                    }
                    Text(r.lines.dropFirst().joined(separator: "\n")).font(Typo.readout).foregroundStyle(Brand.inkSecondary).textSelection(.enabled)
                }
            }
            RuleButton(title: "Copy Report", symbol: "doc.on.doc") { LabShared.copy(x.reportText) }
        }
    }
}

struct DACCompareView: View {
    @ObservedObject private var x = DACCompareModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Card(title: "DAC vs DAC", subtitle: "One song on two outputs, switched at once.") {
                notes
                devices
                levels
                transport
            }
            if x.running { test }
        }
        .onAppear { x.refresh() }
        .onDisappear { x.stop() }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Note(text: "Two DACs run on separate clocks. The one you hear plays the frames in order; the silent one is moved to follow it, so any drift is taken up where you cannot hear it. Timing is lined up from the latency each device reports, which may be a few milliseconds out.")
            Note(text: "Aureon never changes a device's own volume. A level below 0 dB is applied to the samples, so a side that is turned down is no longer bit-perfect during the comparison.")
        }
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                RuleButton(title: "Choose Song", symbol: "music.note") { x.chooseSong() }
                Text(x.url?.lastPathComponent ?? "No song").font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
            }
            LabOutputPicker(title: "Output A", selection: $x.deviceA, devices: x.outputs)
            LabOutputPicker(title: "Output B", selection: $x.deviceB, devices: x.outputs)
        }
        .disabled(x.busy || x.inTest)
    }

    private var levels: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("Level").frame(width: 80, alignment: .leading)
                Slider(value: $x.levelDB, in: -60...0, step: 1)
                Text(String(format: "%+.0f dB", x.levelDB)).monospacedDigit().frame(width: 72, alignment: .trailing)
            }
            HStack(spacing: 12) {
                Text("Offset").frame(width: 80, alignment: .leading)
                Slider(value: $x.offsetDB, in: -12...12, step: 0.1)
                Text(String(format: "%+.1f dB", x.offsetDB)).monospacedDigit().frame(width: 72, alignment: .trailing)
            }
            Note(text: "Positive offset turns A down, negative turns B down. Match by ear, or with a microphone at the listening position.")
            HStack(spacing: 12) {
                LabInputPicker(title: "Microphone", selection: $x.mic, devices: x.inputs)
                RuleButton(title: "Match Levels", symbol: "mic") { x.matchByMicrophone() }
            }
        }
        .disabled(x.busy || x.inTest)
    }

    private var transport: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if x.running || x.busy {
                    RuleButton(title: "Stop", symbol: "stop.fill", filled: true) { x.stop() }
                } else {
                    RuleButton(title: "Play", symbol: "play.fill", filled: true) { x.start() }
                        .disabled(!x.ready).opacity(x.ready ? 1 : 0.4)
                }
                if x.running {
                    choice(.a, "A: \(x.names.a)")
                    if x.session != nil { choice(.x, "X").disabled(!x.inTest) }
                    choice(.b, "B: \(x.names.b)")
                }
            }
            if let m = x.message { Note(text: m) }
        }
    }

    private func choice(_ c: DACCompareModel.Choice, _ title: String) -> some View {
        RuleButton(title: title, symbol: nil, filled: x.choice == c) { x.select(c) }
    }

    private var test: some View {
        Card(title: "Blind test") {
            if let s = x.session {
                if s.finished { finished(s) } else { trial(s) }
            } else {
                Note(text: "Each trial plays X, which is A or B at random. Switch as often as you like, then say which one X is. A difference in timing or a relay click from a device can give it away, so watch for that.")
                HStack(spacing: 12) {
                    Stepper("\(x.trialCount) trials", value: $x.trialCount, in: ABXSession.trialRange).fixedSize()
                    RuleButton(title: "Start Test", symbol: "eye.slash", filled: true) { x.startTest() }
                }
            }
        }
    }

    private func trial(_ s: ABXSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trial \(s.index + 1) of \(s.total)").font(Typo.sans(14, .semibold)).monospacedDigit()
            HStack(spacing: 12) {
                RuleButton(title: "X is A", symbol: "a.square", filled: true) { x.answer(.a) }
                RuleButton(title: "X is B", symbol: "b.square", filled: true) { x.answer(.b) }
                RuleButton(title: "Stop Test", symbol: "xmark") { x.stopTest() }
            }
        }
    }

    private func finished(_ s: ABXSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(s.correct) of \(s.answered) correct, p = \(ABXSession.format(s.pValue))").font(Typo.serif(20, .regular))
            Note(text: s.verdict)
            HStack(spacing: 12) {
                RuleButton(title: "Copy Results", symbol: "doc.on.doc") { LabShared.copy(x.resultsText) }
                RuleButton(title: "New Test", symbol: "arrow.counterclockwise") { x.startTest() }
            }
        }
    }
}
