import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Effects: the list in the order the sound passes through them, the chosen one beside it.
struct EffectsPage: View {
    @EnvironmentObject var m: PlayerModel
    @ObservedObject var effects: EffectsModel
    @StateObject private var dragged = Box<EffectKind?>(nil)
    @StateObject private var holding = Box(false)

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 32) {
                list.frame(width: 350)
                panel.frame(minWidth: 480, idealWidth: 480, maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 24) { list; panel }
        }
        .onDisappear { bypass(false) }
    }

    private var setup: EffectsSettings { m.settings.rt.effects }
    private var shown: EffectKind { effects.selected }

    // MARK: list

    private var list: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Effects").font(Typo.title(34))
                    Text("Drag to change the order").font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary)
                }
                Spacer(minLength: 0)
                presetMenu
            }
            .padding(.bottom, 8)
            ForEach(setup.items) { s in entry(s) }
        }
    }

    private var presetMenu: some View {
        Menu("Presets") {
            ForEach(EffectsPreset.builtIn) { p in Button(p.name) { m.choosePreset(p) } }
            if !effects.book.presets.isEmpty {
                Divider()
                ForEach(effects.book.presets) { p in Button(p.name) { m.choosePreset(p) } }
                Menu("Delete a preset") {
                    ForEach(effects.book.presets) { p in Button(p.name) { effects.deletePreset(p.name) } }
                }
            }
            Divider()
            Button("Turn all off") { m.turnAllEffectsOff() }
        }
        .menuStyle(.button).buttonStyle(.rule).fixedSize()
    }

    @ViewBuilder private func entry(_ s: EffectState) -> some View {
        if s.kind.ordered {
            row(s)
                .reorders(s.kind, dragged: dragged) { d in m.editEffects { $0.drag(d, over: s.kind) } }
                .contextMenu {
                    Button("Move up") { shift(s.kind, -1) }
                    Button("Move down") { shift(s.kind, 1) }
                }
        } else {
            row(s)
        }
    }

    private func row(_ s: EffectState) -> some View {
        let picked = shown == s.kind
        return HStack(spacing: 8) {
            picker(s, picked)
            Button { switchEffect(s.kind) } label: { OnOffSwitch(on: s.on) }
                .buttonStyle(.plain).accessibilityLabel(s.kind.title).accessibilityValue(s.on ? "on" : "off").accessibilityToggleTrait()
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Metrics.radius(16), style: .continuous).fill(picked ? Brand.panel2 : Color.clear))
    }

    @ViewBuilder private func picker(_ s: EffectState, _ picked: Bool) -> some View {
        let button = Button { effects.selected = s.kind } label: {
            HStack(spacing: 14) {
                EffectDrawing(kind: s.kind, color: Brand.ink).frame(width: 58, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.kind.title).font(Typo.sans(14.5, .medium)).lineLimit(1)
                    if s.on { Text(setup.summary(s.kind)).font(Typo.sans(12)).foregroundStyle(Brand.inkSecondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(picked ? .isSelected : [])
        if s.kind.ordered {
            button
                .accessibilityAction(named: Text("Move up")) { shift(s.kind, -1) }
                .accessibilityAction(named: Text("Move down")) { shift(s.kind, 1) }
        } else {
            button
        }
    }

    // MARK: detail

    private var panel: some View {
        let s = setup[shown]
        return VStack(alignment: .leading, spacing: 16) {
            header(s)
            if m.isDoP { Note(text: dsdLine, color: Brand.caution) }
            if shown == .reverb { reverb(s) }
            else { EffectDrawing(kind: shown, color: Brand.accent).frame(height: 230) }
            VStack(spacing: 8) {
                ForEach(shown.controls) { c in control(c, s) }
            }
            actions
        }
        .padding(.horizontal, 28).padding(.vertical, 24)
        .frame(maxWidth: .infinity, minHeight: 480, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Metrics.sheetRadius, style: .continuous).fill(Brand.tile))
    }

    private var dsdLine: String {
        m.settings.dsdOutput.enabled
            ? "Effects are off while music goes to the DAC as DSD. Turn off Convert music to DSD to use them."
            : "Effects are off while DSD goes to the DAC untouched. Switch DSD to PCM to use them."
    }

    private func header(_ s: EffectState) -> some View {
        HStack(spacing: 12) {
            Text(s.kind.title).font(Typo.title(28)).lineLimit(2)
            Spacer(minLength: 12)
            if !s.values.isEmpty { Button("Reset") { reset(s.kind) }.buttonStyle(.rule).controlSize(.small) }
            Button { switchEffect(s.kind) } label: { OnOffSwitch(on: s.on) }
                .buttonStyle(.plain).accessibilityLabel(s.kind.title).accessibilityValue(s.on ? "on" : "off").accessibilityToggleTrait()
        }
    }

    private func reverb(_ s: EffectState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            WrapLayout(spacing: 10, lineSpacing: 10) {
                ForEach(ReverbSpace.allCases) { space in pill(space) }
            }
            if setup.space == .own, let path = setup.irPath { Note(text: (path as NSString).lastPathComponent) }
            ReverbDrawing(length: s["length"], brightness: s["bright"]).frame(height: 230)
        }
    }

    @ViewBuilder private func pill(_ space: ReverbSpace) -> some View {
        let button = Button(space.title) { choose(space) }
        if setup.space == space { button.buttonStyle(.solid).accessibilityAddTraits(.isSelected) }
        else { button.buttonStyle(.rule) }
    }

    @ViewBuilder private func control(_ c: EffectControl, _ s: EffectState) -> some View {
        if c.unit == .toggle {
            let on = s[c.id] >= 0.5
            Button { m.editEffects { $0.adjust(s.kind, c.id, on ? 0 : 1) } } label: {
                HStack {
                    Text(c.title)
                    Spacer(minLength: 8)
                    OnOffSwitch(on: on)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).font(Typo.sans(13)).accessibilityValue(on ? "on" : "off").accessibilityToggleTrait()
        } else {
            slider(c, s)
        }
    }

    private func slider(_ c: EffectControl, _ s: EffectState) -> some View {
        let value = s.kind == .speed ? effects.pending[c.id] ?? s[c.id] : s[c.id]
        return HStack(spacing: 16) {
            Text(c.title).lineLimit(1).minimumScaleFactor(0.8).frame(width: 110, alignment: .leading)
            ValueSlider(value: Binding(get: { value }, set: { set(s.kind, c.id, $0) }), in: c.range, step: c.step)
                .accessibilityLabel(c.title).accessibilityValue(c.text(value))
            Text(c.text(value)).monospacedDigit().frame(width: 76, alignment: .trailing)
        }
        .font(Typo.sans(13))
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { saveButton; albumButton; Spacer(minLength: 0); holdButton }
            WrapLayout(spacing: 12, lineSpacing: 12) { saveButton; albumButton; holdButton }
        }
    }

    private var saveButton: some View {
        Button("Save as preset") { savePreset() }.buttonStyle(.solid)
    }

    @ViewBuilder private var albumButton: some View {
        if effects.onlyThisAlbum {
            Button("Only for this album") { m.setEffectsForAlbumOnly(false) }.buttonStyle(.solid).accessibilityAddTraits(.isSelected)
        } else {
            Button("Use for this album only") { m.setEffectsForAlbumOnly(true) }.buttonStyle(.rule).disabled(effects.album == nil)
        }
    }

    private var holdButton: some View {
        HoldToHear(on: holding.v) { bypass($0) }
    }

    // MARK: actions

    private func bypass(_ on: Bool) {
        guard holding.v != on else { return }
        holding.v = on
        m.player.setEffectsBypass(on)
    }

    private func shift(_ kind: EffectKind, _ step: Int) {
        m.editEffects { $0.shift(kind, by: step) }
    }

    private func switchEffect(_ kind: EffectKind) {
        if kind == .speed { effects.cancelPending() }
        m.editEffects { $0[kind].on.toggle() }
    }

    private func reset(_ kind: EffectKind) {
        if kind == .speed { effects.cancelPending() }
        m.editEffects { $0.reset(kind) }
    }

    private func set(_ kind: EffectKind, _ control: String, _ value: Double) {
        guard kind == .speed else { return m.editEffects { $0.adjust(kind, control, value) } }
        effects.hold(control, value) { [weak m = m] values in
            m?.editEffects { s in for (c, v) in values { s.adjust(.speed, c, v) } }
        }
    }

    private func choose(_ space: ReverbSpace) {
        guard space == .own else { return m.editEffects { $0.choose(space) } }
        let p = NSOpenPanel(); p.canChooseFiles = true; p.canChooseDirectories = false; p.allowedContentTypes = [.wav]
        p.message = "Choose an impulse response (.wav)"
        guard p.runModal() == .OK, let u = p.url else { return }
        m.editEffects { s in s.irPath = u.path; s.choose(.own) }
    }

    private func savePreset() {
        guard let name = promptForText(title: "Save as preset", message: "Give this set of effects a name.", confirm: "Save") else { return }
        effects.savePreset(name, setup)
    }
}

/// The effects are left out for as long as this is pressed.
private struct HoldToHear: View {
    let on: Bool
    let set: (Bool) -> Void
    /// Goes back to false by itself when the press ends or is cancelled.
    @GestureState private var down = false

    var body: some View {
        Text("Hold to hear without")
            .font(Typo.sans(13)).foregroundStyle(Brand.ink)
            .padding(.horizontal, 16).frame(minHeight: Metrics.pillHeight)
            .background(Capsule().fill(on ? Brand.ink.opacity(0.16) : Brand.panel2))
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).updating($down) { _, state, _ in state = true })
            .onChangeCompat(of: down) { _, pressed in set(pressed) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in set(false) }
            .onDisappear { set(false) }
            .accessibilityElement()
            .accessibilityLabel("Hear without effects")
            .accessibilityValue(on ? "on" : "off")
            .accessibilityAddTraits(.isButton)
            .accessibilityToggleTrait()
            .accessibilityAction { set(!on) }
    }
}

/// The same numbers on every draw, so a drawing does not change by itself.
private struct Noise {
    private var seed = 77
    mutating func next() -> Double {
        seed = seed * 16807 % 2_147_483_647
        return Double(seed) / 2_147_483_647
    }
}

private enum Strokes {
    static let style = StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round)

    /// A dying row of strokes; `decay` sets how far it reaches.
    static func tail(_ ctx: GraphicsContext, width: CGFloat, height: CGFloat, decay: Double, count: Int, color: Color) {
        var noise = Noise()
        var path = Path()
        for i in 0..<max(count, 1) {
            let p = Double(i) / Double(max(count, 1))
            let level = i == 0 ? 1 : exp(-p / decay * 1.6) * (0.45 + 0.55 * noise.next())
            let a = CGFloat(level) * height * 0.46
            if a < 0.8 { continue }
            let x = 2 + CGFloat(p) * (width - 4)
            path.move(to: CGPoint(x: x, y: height / 2 - a))
            path.addLine(to: CGPoint(x: x, y: height / 2 + a))
        }
        ctx.stroke(path, with: .color(color), style: style)
    }
}

private struct EffectDrawing: View {
    let kind: EffectKind
    let color: Color

    var body: some View {
        Canvas { ctx, size in draw(ctx, size) }
            .accessibilityHidden(true)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        if kind == .reverb {
            Strokes.tail(ctx, width: size.width, height: size.height, decay: 0.42, count: Int((size.width / 5).rounded()), color: color)
            return
        }
        let width = max(Int(size.width), 1)
        var path = Path()
        for i in 0...width {
            let y = size.height / 2 - CGFloat(wave(Double(i) / Double(width))) * size.height * 0.42
            let point = CGPoint(x: CGFloat(i), y: y)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        ctx.stroke(path, with: .color(color), style: Strokes.style)
    }

    private func wave(_ p: Double) -> Double {
        let turn = 2 * Double.pi
        func s(_ cycles: Double) -> Double { sin(turn * cycles) }
        switch kind {
        case .reverb: return 0
        case .bass: return 0.95 * s(2 * p)
        case .tube: return tanh(3 * s(3 * p)) * 0.85
        case .tape: return 0.8 * s(3 * p + 0.12 * s(2 * p))
        case .vinyl:
            let click = abs(p - 0.31) < 0.008 || abs(p - 0.74) < 0.008
            return 0.55 * s(3 * p) + (click ? 0.5 : 0)
        case .lofi: return (3 * s(2.5 * p)).rounded() / 3 * 0.85
        case .radio: return 0.3 * s(9 * p)
        case .echo:
            let k = (p * 4).truncatingRemainder(dividingBy: 1)
            return pow(0.6, (p * 4).rounded(.down)) * exp(-k * 6) * s(5 * k)
        case .chorus: return 0.45 * (s(4 * p) + s(4.7 * p))
        case .eightD: return s(p) * s(12 * p)
        case .wide:
            let side: Double = p < 0.5 ? -1 : 1
            return side * pow(abs(2 * p - 1), 0.7) * 0.8 * s(5 * p)
        case .night: return 0.45 * s(6 * p)
        case .speed: return 0.8 * s(2 * p + 4 * p * p)
        }
    }
}

/// How the reverb dies away, over its length in seconds. A brighter one rings on for longer.
private struct ReverbDrawing: View {
    let length: Double
    let brightness: Double

    var body: some View {
        Canvas { ctx, size in draw(ctx, size) }
            .accessibilityLabel(String(format: "Reverb dies away over %.1f seconds", length))
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let height = size.height - 26
        let count = min(170, Int(size.width / 4))
        Strokes.tail(ctx, width: size.width, height: height, decay: 0.3 + 0.2 * brightness / 100, count: count, color: Brand.accent)
        let step = [0.05, 0.1, 0.2, 0.5, 1, 2].first { length / $0 <= 4.5 } ?? 2
        for i in 0...Int(length / step) {
            let t = Double(i) * step
            let x = CGFloat(t / length) * size.width
            let label = Text(String(format: "%g s", t)).font(Typo.sans(11)).foregroundColor(Brand.inkSecondary)
            let anchor: UnitPoint = i == 0 ? .leading : x > size.width - 24 ? .trailing : .center
            ctx.draw(label, at: CGPoint(x: x, y: size.height - 8), anchor: anchor)
        }
    }
}
