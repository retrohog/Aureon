import SwiftUI

// VU meters: two large needles across the page, with the song under them. The needles read the same meters as the analyser, from a copy of the audio.

/// The look of the meters.
enum VUFace: String, CaseIterable, Identifiable {
    case lamp, blue, graphite
    var id: String { rawValue }
    var title: String { switch self { case .lamp: "Lamp-lit"; case .blue: "Blue glass"; case .graphite: "Graphite" } }

    var plate: Color { switch self { case .lamp: Color(red: 0.914, green: 0.812, blue: 0.596); case .blue: Color(red: 0.043, green: 0.227, blue: 0.388); case .graphite: Color(red: 0.082, green: 0.098, blue: 0.118) } }
    var glow: Color { switch self { case .lamp: Color(red: 0.984, green: 0.925, blue: 0.796); case .blue: Color(red: 0.09, green: 0.451, blue: 0.69); case .graphite: Color(red: 0.137, green: 0.165, blue: 0.196) } }
    var ink: Color { switch self { case .lamp: Color(red: 0.165, green: 0.129, blue: 0.094); case .blue: Color(red: 0.918, green: 0.965, blue: 1); case .graphite: Color(red: 0.875, green: 0.89, blue: 0.91) } }
    var hot: Color { switch self { case .lamp: Color(red: 0.702, green: 0.149, blue: 0.118); case .blue: Color(red: 1, green: 0.761, blue: 0.659); case .graphite: Color(red: 1, green: 0.561, blue: 0.49) } }
    var needle: Color { switch self { case .lamp: Color(red: 0.106, green: 0.082, blue: 0.063); case .blue: .white; case .graphite: Color(red: 0.537, green: 0.765, blue: 0.996) } }
}

enum VUDial {
    static let marks: [Double] = [-20, -10, -7, -5, -3, -2, -1, 0, 1, 2, 3]
    /// Where the needle points, in degrees from upright, for a level in VU. The dial spans 90°, with +3 at the right end.
    static func angle(_ vu: Double) -> Double { -45 + 90 * VUMeterView.fraction(vu) }
}

/// One meter, drawn on a 600 × 350 face and scaled to the room it is given.
struct NPVUMeter: View {
    let level: Float
    let peak: Float
    let label: String
    let face: VUFace

    var body: some View {
        Canvas { ctx, size in
            let k = size.width / 600
            ctx.scaleBy(x: k, y: k)
            let plate = CGRect(x: 0, y: 0, width: 600, height: 350)
            ctx.clip(to: Path(roundedRect: plate, cornerRadius: 14))
            ctx.fill(Path(plate), with: .color(face.plate))
            ctx.fill(Path(ellipseIn: CGRect(x: -30, y: 130, width: 660, height: 460)), with: .color(face.glow))
            scale(&ctx)
            needle(&ctx)
        }
        .aspectRatio(600 / 350, contentMode: .fit)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(LinearGradient(colors: [Color(white: 0.26), Color(white: 0.11)], startPoint: .top, endPoint: .bottom)))
        .accessibilityElement(children: .ignore).accessibilityLabel("\(label) channel level")
    }

    private func point(_ angle: Double, _ r: CGFloat) -> CGPoint {
        let a = angle * .pi / 180
        return CGPoint(x: 300 + r * CGFloat(sin(a)), y: 400 - r * CGFloat(cos(a)))
    }

    private func arc(from a: Double, to b: Double, _ r: CGFloat) -> Path {
        var p = Path()
        for i in 0...40 {
            let at = point(a + (b - a) * Double(i) / 40, r)
            if i == 0 { p.move(to: at) } else { p.addLine(to: at) }
        }
        return p
    }

    private func scale(_ ctx: inout GraphicsContext) {
        ctx.stroke(arc(from: VUDial.angle(-20), to: VUDial.angle(0), 288), with: .color(face.ink), lineWidth: 3)
        ctx.stroke(arc(from: VUDial.angle(0), to: VUDial.angle(3), 288), with: .color(face.hot), lineWidth: 9)
        for vu in VUDial.marks {
            let a = VUDial.angle(vu), color = vu > 0 ? face.hot : face.ink
            var tick = Path()
            tick.move(to: point(a, 288)); tick.addLine(to: point(a, 306))
            ctx.stroke(tick, with: .color(color), lineWidth: 3)
            ctx.draw(Text("\(Int(abs(vu)))").font(Typo.sans(19, .semibold)).foregroundColor(color), at: point(a, 326))
        }
        ctx.draw(Text("VU").font(Typo.sans(40, .semibold)).foregroundColor(face.ink), at: CGPoint(x: 300, y: 205))
        ctx.draw(Text(label).font(Typo.sans(22, .semibold)).foregroundColor(face.ink), at: CGPoint(x: 40, y: 312), anchor: .leading)
        ctx.draw(Text("Peak").font(Typo.sans(16)).foregroundColor(face.ink), at: CGPoint(x: 526, y: 312), anchor: .trailing)
        let lamp = Path(ellipseIn: CGRect(x: 537, y: 301, width: 22, height: 22))
        if peak > -1 { ctx.fill(lamp, with: .color(Color(red: 1, green: 0.294, blue: 0.227))) }
        ctx.stroke(lamp, with: .color(face.ink), lineWidth: 2)
    }

    private func needle(_ ctx: inout GraphicsContext) {
        let a = VUDial.angle(Double(level))
        var p = Path()
        p.move(to: point(a, 60)); p.addLine(to: point(a, 288))
        var shadow = ctx
        shadow.translateBy(x: 6, y: 5)
        shadow.stroke(p, with: .color(.black.opacity(0.18)), lineWidth: 4)
        ctx.stroke(p, with: .color(face.needle), style: StrokeStyle(lineWidth: 4, lineCap: .round))
        ctx.fill(Path(ellipseIn: CGRect(x: 210, y: 272, width: 180, height: 156)), with: .color(Color(red: 0.078, green: 0.094, blue: 0.11)))
    }
}

struct NPVUMeters: View {
    let c: NPCanvas
    @EnvironmentObject var m: PlayerModel
    @AppStorage("aureon.vuFace") private var faceID = VUFace.lamp.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var visible = Box(true)

    private var face: VUFace { VUFace(rawValue: faceID) ?? .lamp }

    var body: some View {
        NPFrame(c, content: { size in
            page(size).padding(.horizontal, c.margin).padding(.top, 14 * c.s)
        }, dock: {
            NPDock(c, seek: .slim, left: { HStack(spacing: 4) { NPActions(size: 44) } }, right: { NPCluster(showsChip: false) })
        })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { n in
            visible.v = (n.object as? NSWindow)?.occlusionState.contains(.visible) ?? true
        }
    }

    private func page(_ size: CGSize) -> some View {
        let s = c.s, inner = size.width - 2 * c.margin
        let foot = max(96, 132 * s), gap = 20 * s
        let room = max(80, size.height - 14 * s - foot - gap)
        // two meters side by side, as wide as the page or as tall as the room above the song
        let width = min((inner - gap) / 2, (room - 24) * 600 / 350 + 24)
        return VStack(spacing: gap) {
            meters(gap).frame(width: 2 * width + gap, height: room)
            song(foot).frame(height: foot)
        }
    }

    @ViewBuilder private func meters(_ gap: CGFloat) -> some View {
        if m.visualizerEnabled {
            TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : UIRate.analyserInterval, paused: !visible.v)) { _ in
                let now = m.player.analysis.frame().meters
                HStack(spacing: gap) {
                    NPVUMeter(level: now.vuL, peak: now.peakL, label: "Left", face: face)
                    NPVUMeter(level: now.vuR, peak: now.peakR, label: "Right", face: face)
                }
            }
        } else {
            VStack(spacing: 12) {
                Text("The meters are switched off.").npFont(18).foregroundStyle(Brand.inkSecondary)
                RuleButton(title: "Turn them on", symbol: "gauge", filled: true) { m.visualizerEnabled = true }
            }
        }
    }

    private func song(_ height: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 18 * c.s) {
            NPCover(side: height, radius: 12)
            NPTitleBlock(titleSize: 32, artistSize: 18, credits: false)
            Menu {
                Picker("Meter face", selection: $faceID) { ForEach(VUFace.allCases) { Text($0.title).tag($0.rawValue) } }.pickerStyle(.inline)
            } label: { Label(face.title, systemImage: "gauge") }
            .menuStyle(.button).fixedSize().help("Meter face")
        }
    }
}
