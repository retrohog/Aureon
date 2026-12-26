import SwiftUI
import CoreAudio

/// What an output can do, as plain values (Sound → Output).
struct DACFacts: Equatable {
    var depths: [Int] = []
    var latency = 0.0, clock: Double?, ioFrames = 0, format = ""

    init() {}
    init(_ device: OutputDevice) {
        depths = device.integerDepths; latency = device.outputLatencySeconds ?? 0; clock = device.actualRate; ioFrames = device.ioBufferFrames
        if let stream = device.outputStreams.first, let f = getValue(stream, addr(kAudioStreamPropertyPhysicalFormat), default: AudioStreamBasicDescription()), f.mBitsPerChannel > 0 {
            let kind = f.mFormatFlags & kAudioFormatFlagIsFloat != 0 ? "float" : "integer"
            format = "\(f.mBitsPerChannel)-bit \(kind)"
        }
    }

    /// The rates music comes in, lowest first; the ones the device has are lit.
    static let ladder: [Double] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000, 705_600, 768_000]

    /// The highest DSD rate that fits inside the device's PCM rates as DoP. Whether it understands DoP cannot be asked.
    static func dopCeiling(_ rates: [Double]) -> String? {
        rates.map { $0 * 16 }.filter { $0.truncatingRemainder(dividingBy: 2_822_400) == 0 }.max().map(dsdRateName)
    }
}

/// The output in use: what it can do, how it is doing, and the settings Aureon keeps for it.
struct DACCard: View {
    @EnvironmentObject var m: PlayerModel
    @StateObject private var facts = Box(DACFacts())

    var body: some View {
        Card(title: m.selectedDevice?.name ?? "No output") {
            rates
            health
            Divider()
            profile
            Divider()
            test
        }
        .task(id: m.deviceID) {
            while !Task.isCancelled {
                facts.v = OutputDevice(id: m.deviceID).map { DACFacts($0) } ?? DACFacts()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private var rates: some View {
        let have = m.selectedDevice?.rates ?? []
        return VStack(alignment: .leading, spacing: 10) {
            rateGrid(have)
            Note(text: "Rates in kHz. Grey ones are not offered by this device.")
            if !facts.v.depths.isEmpty { Note(text: "Integer formats: " + facts.v.depths.map { "\($0)-bit" }.joined(separator: ", ")) }
            if let dsd = DACFacts.dopCeiling(have) { Note(text: "Room for up to \(dsd) as DoP, if the DAC understands DoP. A device does not say whether it does: check its manual.") }
        }
    }

    /// Five equal cells to a row: every rate keeps its place whatever the device has.
    private func rateGrid(_ have: [Double]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 5), spacing: 0) {
            ForEach(DACFacts.ladder, id: \.self) { r in rateCell(r, have: have) }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).fill(Brand.window))
    }

    private func rateCell(_ r: Double, have: [Double]) -> some View {
        let on = have.contains { abs($0 - r) < 1 }
        let now = on && m.isActive && abs((m.status.info?.sampleRate ?? 0) - r) < 1
        return Text(NPSignal.rate(r)).font(Typo.mono(12, now ? .semibold : .regular))
            .frame(maxWidth: .infinity).frame(height: 32)
            .foregroundStyle(now ? Brand.onAccent : (on ? Brand.ink : Brand.inkTertiary))
            .background(RoundedRectangle(cornerRadius: Metrics.radius(8), style: .continuous).fill(now ? Brand.accent : Color.clear))
            .accessibilityLabel("\(formatRate(r)), \(now ? "in use" : (on ? "supported" : "not supported"))")
    }

    private var health: some View {
        let st = m.status, f = facts.v
        return VStack(spacing: 0) {
            row("Format in use", f.format.isEmpty ? "Unknown" : f.format)
            if let c = f.clock { row("Clock", String(format: "%.1f Hz", c)) }
            if f.latency > 0 { row("Latency", String(format: "%.1f ms", f.latency * 1000)) }
            if f.ioFrames > 0 { row("Device buffer", "\(f.ioFrames) frames") }
            row("Decoded ahead", String(format: "%.1f s", st.bufferedSeconds))
            row("Dropouts since playback started", "\(st.underruns)", color: st.underruns > 0 ? Brand.caution : Brand.ink)
        }
    }

    private func row(_ label: String, _ value: String, color: Color = Brand.ink) -> some View {
        SoundRow {
            Text(label).foregroundStyle(Brand.inkSecondary)
            Spacer(minLength: 12)
            Text(value).monospacedDigit().foregroundStyle(color)
        }
    }

    private var profile: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Kept for this output").microLabel().foregroundStyle(Brand.inkTertiary)
            Toggle("Move the music here when it is plugged in", isOn: Binding(get: { m.outputTakesOver }, set: { m.outputTakesOver = $0 }))
            Toggle("Change the Mac's output and this one together", isOn: $m.syncOutput)
            Note(text: "Pick an output here or in the menu bar and the other follows. With exclusive access on, the Mac keeps its own output for other sounds.")
            Note(text: "Also kept: exclusive access, following each track's rate, DSD, upsampling, headphone correction and the volume limit. A new output starts with DoP off.")
        }
    }

    private var test: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                RuleButton(title: m.diagRunning ? "Testing…" : "Test this output", symbol: "stethoscope") { m.diagHog = true; m.diagRates = true; m.runDiagnostics() }
                    .disabled(m.diagRunning || m.selectedDevice == nil)
                if m.diagRunning { ProgressView().controlSize(.small) }
            }
            Note(text: "Runs through its rates and exclusive access in silence. Music stops while it runs.")
            ForEach(m.diagSteps.filter { $0.status == .warn || $0.status == .fail }) { s in Note(text: "\(s.title): \(s.detail)", color: Brand.caution) }
            if !m.diagRunning, !m.diagSteps.isEmpty, !m.diagSteps.contains(where: { $0.status == .warn || $0.status == .fail }) { Note(text: "Every check passed.") }
        }
    }
}
