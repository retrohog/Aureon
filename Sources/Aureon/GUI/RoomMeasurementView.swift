import SwiftUI
import AppKit
import CoreAudio
import UniformTypeIdentifiers

// Guided room correction: measure a few listening spots, look at the predicted result, then load the filter into the convolution stage.

@MainActor
final class RoomModel: ObservableObject {
    static let shared = RoomModel()

    @Published var outputs: [OutputDeviceInfo] = []
    @Published var inputs: [InputDeviceInfo] = []
    @Published var output: AudioDeviceID = 0
    @Published var mic: AudioDeviceID = 0
    @Published var levelDB = -30.0
    @Published var upperHz = 500.0 { didSet { if oldValue != upperHz { redesign() } } }
    @Published private(set) var calibration: [RoomMath.CalibrationPoint] = []
    @Published private(set) var calibrationName: String?
    @Published private(set) var spots: [RoomMath.Spot] = []
    @Published private(set) var design: RoomDesign?
    @Published private(set) var busy = false
    @Published private(set) var message: String?

    private var abortFlag = Atomic<Bool>(false)

    func refresh() {
        outputs = listOutputDevices()
        inputs = InputDeviceInfo.all()
        if !outputs.contains(where: { $0.id == output }) { output = 0 }
        if !inputs.contains(where: { $0.id == mic }) { mic = 0 }
    }

    var canMeasure: Bool { !busy && output != 0 && mic != 0 }

    func abort() { abortFlag.store(true, ordering: .relaxed) }

    func clear() { spots = []; design = nil; message = nil }

    func removeLast() {
        if !spots.isEmpty { spots.removeLast() }
        redesign()
    }

    func chooseCalibration() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.plainText, .commaSeparatedText, .data]
        p.allowsMultipleSelection = false
        p.message = "Choose the microphone's calibration file (frequency and dB on each line)"
        guard p.runModal() == .OK, let u = p.url else { return }
        let size = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0, size <= 1_000_000, let data = try? Data(contentsOf: u) else { message = "That file is empty, too large or unreadable."; return }
        let points = RoomMath.parseCalibration(String(decoding: data, as: UTF8.self))
        guard points.count >= 2 else { message = "No frequency and dB pairs were found in that file."; return }
        calibration = points
        calibrationName = u.lastPathComponent
        clear()                                  // spots measured without it would not match
    }

    func removeCalibration() { calibration = []; calibrationName = nil; clear() }

    func measure() {
        guard canMeasure else { return }
        if let why = LabShared.claimDevices() { message = why; return }
        guard let rate = spots.first?.rate ?? RoomMath.rate(output: output, mic: mic) else { message = "The output and the microphone share no sample rate."; return }
        let flag = Atomic<Bool>(false)
        abortFlag = flag
        busy = true; message = "Playing the sweep. Stay quiet."
        let (o, m, level, cal) = (output, mic, levelDB, calibration)
        Task {
            defer { busy = false }
            guard await LabShared.inputAllowed() else { message = LabShared.refused; return }
            do {
                let spot = try await Task.detached(priority: .userInitiated) {
                    try RoomMath.capture(output: o, mic: m, levelDB: level, calibration: cal, rate: rate, abort: flag)
                }.value
                spots.append(spot)
                message = "Spot \(spots.count) measured. Move the microphone for the next one, or look at the result below."
                redesign()
            } catch {
                message = LabShared.describe(error)
            }
        }
    }

    private func redesign() {
        guard let rate = spots.first?.rate else { design = nil; return }
        design = RoomMath.design(freqs: RoomMath.grid(), fine: spots.map(\.fine), broad: spots.map(\.broad), upperHz: upperHz, rate: rate)
    }

    /// Writes the filter next to Aureon's other data and switches room correction on with it.
    func useFilter() {
        guard let d = design, let m = AppDelegate.model else { return }
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Aureon/RoomCorrection", isDirectory: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HHmmss"
        let url = folder.appendingPathComponent("Room \(stamp.string(from: Date())).wav")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try RoomMath.wav(d.filter, rate: d.rate).write(to: url, options: .atomic)
        } catch {
            message = LabShared.describe(error)
            return
        }
        m.settings.rt.convolution.irPath = url.path
        m.settings.rt.convolution.enabled = true
        message = "Room correction is on with \(url.lastPathComponent)."
    }
}

struct RoomMeasurementView: View {
    @ObservedObject private var x = RoomModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Card(title: "Room correction", subtitle: "Measure where you listen, then tame the bass peaks your room adds.") {
                Note(text: "Put the microphone where your ears are. Start with a low level and your amplifier turned down: the sweep goes from deep bass to high treble. Measure three to five spots around the listening position.")
                devices
                settings
                actions
            }
            if let d = x.design { result(d) }
        }
        .onAppear { x.refresh() }
        .onDisappear { x.abort() }
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabOutputPicker(title: "Output", selection: $x.output, devices: x.outputs)
            LabInputPicker(title: "Microphone", selection: $x.mic, devices: x.inputs)
            HStack(spacing: 12) {
                RuleButton(title: "Calibration File", symbol: "doc.text") { x.chooseCalibration() }
                if let n = x.calibrationName {
                    Text(n).font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
                    RuleButton(title: "Remove", symbol: "xmark") { x.removeCalibration() }
                } else {
                    Text("Optional").font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary)
                }
            }
        }
        .disabled(x.busy)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("Sweep level").frame(width: 110, alignment: .leading)
                Slider(value: $x.levelDB, in: -54 ... -12, step: 1)
                Text(String(format: "%.0f dB", x.levelDB)).monospacedDigit().frame(width: 72, alignment: .trailing)
            }
            HStack(spacing: 12) {
                Text("Correct up to").frame(width: 110, alignment: .leading)
                Slider(value: $x.upperHz, in: 100...2000, step: 50)
                Text(String(format: "%.0f Hz", x.upperHz)).monospacedDigit().frame(width: 72, alignment: .trailing)
            }
        }
        .disabled(x.busy)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if x.busy {
                    RuleButton(title: "Stop Sound", symbol: "stop.fill", filled: true) { x.abort() }
                    ProgressView().controlSize(.small)
                } else {
                    RuleButton(title: x.spots.isEmpty ? "Measure First Spot" : "Measure Next Spot", symbol: "mic", filled: true) { x.measure() }
                        .disabled(!x.canMeasure).opacity(x.canMeasure ? 1 : 0.4)
                    if !x.spots.isEmpty {
                        RuleButton(title: "Remove Last", symbol: "arrow.uturn.backward") { x.removeLast() }
                        RuleButton(title: "Start Over", symbol: "trash") { x.clear() }
                    }
                }
            }
            if let m = x.message { Note(text: m) }
        }
    }

    private func result(_ d: RoomDesign) -> some View {
        Card(title: "Predicted result", subtitle: "\(x.spots.count) spot\(x.spots.count == 1 ? "" : "s") averaged. The after line is calculated, not measured.") {
            RoomGraph(design: d)
                .frame(height: 220)
            HStack(spacing: 16) {
                Label("Before", systemImage: "minus").foregroundStyle(Brand.inkSecondary)
                Label("After (predicted)", systemImage: "minus").foregroundStyle(Brand.accent)
            }
            .font(Typo.sans(12))
            Note(text: "Cuts up to 15 dB, boosts up to 3 dB, nothing above the chosen limit. Deep narrow dips are left alone. If the filter boosts, the convolution stage may lower the overall level to prevent clipping.")
            RuleButton(title: "Save and Use Filter", symbol: "checkmark", filled: true) { x.useFilter() }
        }
    }
}

/// Response over log frequency, ±18 dB around the target.
struct RoomGraph: View {
    let design: RoomDesign
    private static let span = 18.0
    private static let marks: [(Double, String)] = [(50, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1k"), (5000, "5k"), (10_000, "10k")]

    var body: some View {
        Canvas { context, size in
            grid(context, size)
            line(context, size, design.before, Brand.inkSecondary)
            line(context, size, design.after, Brand.accent)
        }
        .accessibilityLabel("Frequency response before and predicted after correction")
    }

    private func x(_ f: Double, _ width: CGFloat) -> CGFloat { width * CGFloat(log(f / 20) / log(1000)) }
    private func y(_ db: Double, _ height: CGFloat) -> CGFloat {
        let held = min(max(db, -Self.span), Self.span)
        return height * CGFloat(0.5 - held / (2 * Self.span))
    }

    private func grid(_ context: GraphicsContext, _ size: CGSize) {
        for mark in Self.marks {
            var p = Path()
            p.move(to: CGPoint(x: x(mark.0, size.width), y: 0))
            p.addLine(to: CGPoint(x: x(mark.0, size.width), y: size.height))
            context.stroke(p, with: .color(Brand.rule), lineWidth: 1)
            context.draw(Text(mark.1).font(Typo.sans(10)).foregroundColor(Brand.inkSecondary), at: CGPoint(x: x(mark.0, size.width) + 10, y: size.height - 8))
        }
        for level in [-12.0, 0, 12] {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: y(level, size.height)))
            p.addLine(to: CGPoint(x: size.width, y: y(level, size.height)))
            context.stroke(p, with: .color(Brand.rule), lineWidth: level == 0 ? 1.5 : 1)
            context.draw(Text("\(Int(level)) dB").font(Typo.sans(10)).foregroundColor(Brand.inkSecondary), at: CGPoint(x: 22, y: y(level, size.height) - 8))
        }
    }

    private func line(_ context: GraphicsContext, _ size: CGSize, _ values: [Double], _ color: Color) {
        var p = Path()
        for (i, f) in design.freqs.enumerated() where i < values.count {
            let point = CGPoint(x: x(f, size.width), y: y(values[i], size.height))
            if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
        }
        context.stroke(p, with: .color(color), lineWidth: 1.6)
    }
}
