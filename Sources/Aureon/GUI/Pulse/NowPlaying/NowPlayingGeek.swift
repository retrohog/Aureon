import SwiftUI

// Geek mode: the cover and the title in the middle, the way the sound takes on the left and live readings on the right. Everything shown is read from the
// engine or the device; a figure that is not known is left out.

/// What Geek mode writes, as plain values.
enum GeekMath {
    /// The way of the sound, from the file to the device, one step a line.
    static func path(source: StreamInfo?, output: StreamInfo?, stages: [String], bitPerfect: Bool, exclusive: Bool, device: String, isDoP: Bool, buffered: Double, inMemory: Bool) -> [NPSignalStep] {
        guard let source else { return [] }
        let bits = source.sourceBits == 1 ? "DSD" : "\(source.sourceBits)-bit"
        let rate = NPSignal.rate(source.sourceRate ?? source.sampleRate)
        var out = [NPSignalStep(title: "File", detail: "\(source.codec), \(bits) / \(rate) kHz")]
        out.append(NPSignalStep(title: "Decoder", detail: isDoP ? "DSD bits, packed as DoP" : "32-bit integers"))
        out.append(NPSignalStep(title: "Processing", detail: stages.isEmpty ? "Off, samples untouched" : stages.joined(separator: ", ")))
        out.append(NPSignalStep(title: "Buffer", detail: inMemory ? "Whole track in memory" : String(format: "%.1f s decoded ahead", buffered)))
        var dest = exclusive ? "Exclusive" : "Shared with other apps"
        if let o = output { dest += ", \(NPSignal.rate(o.sampleRate)) kHz" }
        out.append(NPSignalStep(title: "Output", detail: dest))
        if !device.isEmpty { out.append(NPSignalStep(title: device, detail: bitPerfect ? "Receives the samples unchanged" : "Receives processed samples")) }
        return out
    }

    /// The readings under the graph.
    static func rows(clock: Double?, latency: Double?, ioFrames: Int, truePeak: Double?, dynamicRange: Double?, gain: Double?) -> [NPCredit] {
        var out: [NPCredit] = []
        if let clock, clock > 0 { out.append(NPCredit(label: "Device clock", value: String(format: "%.1f Hz", clock))) }
        if let latency, latency > 0 { out.append(NPCredit(label: "Latency", value: String(format: "%.1f ms", latency * 1000))) }
        if ioFrames > 0 { out.append(NPCredit(label: "Device buffer", value: "\(ioFrames) frames")) }
        if let truePeak { out.append(NPCredit(label: "True peak", value: String(format: "%.1f dBTP", truePeak))) }
        if let dynamicRange, dynamicRange > 0 { out.append(NPCredit(label: "Dynamic range", value: String(format: "DR %.0f", dynamicRange))) }
        if let gain { out.append(NPCredit(label: "ReplayGain", value: String(format: "%+.1f dB", gain))) }
        return out
    }

    /// The graph's bars, 0…1 of the fullest the buffer has been, newest last and always `count` long.
    static func bars(_ history: [Double], count: Int) -> [Double] {
        let recent = Array(history.suffix(count))
        let top = max(0.001, recent.max() ?? 0)
        return [Double](repeating: 0, count: count - recent.count) + recent.map { min(1, max(0, $0 / top)) }
    }
}

/// The room of Geek mode: two panels of one width, and the cover as large as what is left under the words.
struct GeekPlan: Equatable {
    var panel: CGFloat, centre: CGFloat, gutter: CGFloat
    var cover: CGFloat, titleHeight: CGFloat, namesHeight: CGFloat, tagsHeight: CGFloat, lyricHeight: CGFloat, gap: CGFloat

    static func make(inner: CGFloat, height: CGFloat, s: CGFloat, tags: Bool, lyrics: Bool) -> GeekPlan {
        let gutter = max(20, 40 * s)
        let centreMin = max(220, 360 * s)
        let panel = max(0, min(max(230, 330 * s), (inner - 2 * gutter - centreMin) / 2))
        let centre = inner - 2 * gutter - 2 * panel
        let gap = 8 * s, title = 46 * s, names = 28 * s
        let tagH: CGFloat = tags ? max(40, 52 * s) : 0
        let words: CGFloat = lyrics ? max(60, 96 * s) : 0
        let gaps = gap * (2 + (tags ? 1 : 0) + (lyrics ? 1 : 0))
        let left = height - title - names - tagH - words - gaps
        return GeekPlan(panel: panel, centre: centre, gutter: gutter, cover: max(80, min(centre, left)), titleHeight: title, namesHeight: names, tagsHeight: tagH, lyricHeight: words, gap: gap)
    }
}

/// The readings, taken twice a second while the page is open.
@MainActor
final class GeekReadings: ObservableObject {
    @Published private(set) var status = PlayerStatus()
    @Published private(set) var history: [Double] = []
    @Published private(set) var clock: Double?
    @Published private(set) var latency: Double?
    @Published private(set) var ioFrames = 0
    private var turns = 0

    func sample(_ m: PlayerModel) {
        status = m.player.status
        history.append(status.bufferedSeconds)
        if history.count > 40 { history.removeFirst(history.count - 40) }
        // the device is asked every two seconds, and only when the sound goes to it and not to a room or a Cast speaker
        if turns % 4 == 0 {
            let direct = m.zone.sinkFactory == nil && m.cast.sinkFactory == nil
            let device = direct && m.deviceID != 0 ? OutputDevice(id: m.deviceID) : nil
            clock = device.flatMap { $0.actualRate ?? $0.currentRate }
            latency = device?.outputLatencySeconds
            ioFrames = device?.ioBufferFrames ?? 0
        }
        turns += 1
    }
}

struct NPGeek: View {
    let c: NPCanvas
    @EnvironmentObject var m: PlayerModel
    @StateObject private var readings = GeekReadings()

    var body: some View {
        NPFrame(c, content: { size in
            columns(size).padding(.horizontal, c.margin).padding(.top, 14 * c.s)
        }, dock: {
            NPDock(c, seek: .slim, left: { HStack(spacing: 4) { NPActions(size: 44) } }, right: { NPCluster(showsChip: false) })
        })
        .task {
            while !Task.isCancelled {
                readings.sample(m)
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func columns(_ size: CGSize) -> some View {
        let height = size.height - 14 * c.s
        let plan = GeekPlan.make(inner: size.width - 2 * c.margin, height: height, s: c.s, tags: m.look.showSignalTags, lyrics: m.look.showLyrics)
        return HStack(alignment: .center, spacing: plan.gutter) {
            panel(plan.panel, height) { pathPanel }
            centre(plan)
            panel(plan.panel, height) { livePanel }
        }
        .frame(height: height)
    }

    private func panel<Content: View>(_ width: CGFloat, _ height: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        ViewThatFits(in: .vertical) {
            card(content())
            ScrollView(showsIndicators: false) { card(content()) }
        }
        .frame(width: width).frame(maxHeight: height)
    }

    private func card<Content: View>(_ content: Content) -> some View {
        content.padding(20 * c.s).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Brand.panel2.opacity(0.88)))
            .ruled(radius: Metrics.cardRadius)
    }

    private func centre(_ plan: GeekPlan) -> some View {
        let d = m.focusDisplay
        return VStack(spacing: plan.gap) {
            NPCover(side: plan.cover, radius: 20)
            Text(d?.title ?? "Nothing playing").npFont(32, .medium).lineLimit(1).minimumScaleFactor(0.5).foregroundStyle(Brand.ink).frame(height: plan.titleHeight)
            Text(d?.artist ?? "").npFont(18).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(Brand.inkSecondary).frame(height: plan.namesHeight)
            if plan.tagsHeight > 0 { NPTags(alignment: .center).frame(height: plan.tagsHeight, alignment: .top).zIndex(10) }
            if plan.lyricHeight > 0 { NPLyricArea(size: 22, height: plan.lyricHeight, centered: true) }
        }
        .frame(width: plan.centre)
    }

    // MARK: the panels

    private var pathPanel: some View {
        let st = readings.status
        let steps = GeekMath.path(source: st.sourceInfo, output: st.info, stages: st.pipeline, bitPerfect: st.bitPerfect, exclusive: m.exclusive, device: st.deviceName,
                                  isDoP: st.info?.isDoP ?? false, buffered: st.bufferedSeconds, inMemory: st.ramBytes > 0)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Signal path").npFont(18, .medium)
            Text(steps.isEmpty ? "Play a song to see where its sound goes." : (st.bitPerfect ? "Bit-perfect from file to device" : "Changed on the way"))
                .npFont(14).foregroundStyle(st.bitPerfect ? Brand.accentText : Brand.inkSecondary).padding(.top, 2).padding(.bottom, 16 * c.s)
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in line(step, last: i == steps.count - 1) }
        }
    }

    private func line(_ step: NPSignalStep, last: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Circle().fill(Brand.accent).frame(width: 9, height: 9).padding(.top, 5)
                if !last { Rectangle().fill(Brand.ink.opacity(0.18)).frame(width: 1.5).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).npFont(15, .medium).lineLimit(1)
                Text(step.detail).npFont(14).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, last ? 0 : 14 * c.s)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var livePanel: some View {
        let st = readings.status, a = m.focusItem?.analysis
        let rows = GeekMath.rows(clock: readings.clock, latency: readings.latency, ioFrames: readings.ioFrames, truePeak: a?.truePeakDB, dynamicRange: a?.dynamicRange, gain: st.replayGainDB)
        return VStack(alignment: .leading, spacing: 12 * c.s) {
            Text("Right now").npFont(18, .medium)
            HStack(alignment: .top, spacing: 24 * c.s) {
                figure("\(st.underruns)", st.underruns == 1 ? "dropout" : "dropouts")
                figure(String(format: "%.1f s", st.bufferedSeconds), "in the buffer")
            }
            graph
            ForEach(rows) { r in
                HStack(alignment: .firstTextBaseline) {
                    Text(r.label).npFont(14.5).foregroundStyle(Brand.inkSecondary)
                    Spacer(minLength: 8)
                    Text(r.value).npFont(14.5).monospacedDigit().lineLimit(1)
                }
            }
        }
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).npFont(34, .medium).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(label).npFont(13.5).foregroundStyle(Brand.inkSecondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private var graph: some View {
        let bars = GeekMath.bars(readings.history, count: 40)
        return VStack(alignment: .leading, spacing: 4) {
            Canvas { ctx, size in
                let step = size.width / CGFloat(bars.count)
                for (i, v) in bars.enumerated() where v > 0 {
                    let h = max(1, size.height * CGFloat(v))
                    let rect = CGRect(x: CGFloat(i) * step, y: size.height - h, width: max(1, step - 2), height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(Brand.accent))
                }
            }
            .frame(height: 64 * c.s)
            Text("Buffer, last 20 seconds").npFont(13).foregroundStyle(Brand.inkSecondary)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Buffer over the last 20 seconds")
    }
}
