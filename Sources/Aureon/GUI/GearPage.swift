import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// My gear: the equipment in a list, the chosen item beside it.
struct GearPage: View {
    @EnvironmentObject var m: PlayerModel
    @ObservedObject var gear: GearStore
    @ObservedObject var speakers: SpeakerModel
    let hp: HeadphoneModel
    @StateObject private var adding = Box(false)
    @StateObject private var finding = Box(false)
    @StateObject private var dropping = Box(false)

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 32) {
                list.frame(width: 350)
                panel.frame(minWidth: 480, idealWidth: 480, maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 24) { list; panel }
        }
        .onAppear { gear.seed(current: m.settings.rt.headphoneEQ.profile) }
        .task(id: plugged.map(\.uid)) { await findDACs() }
        .onDrop(of: [.fileURL], isTargeted: Binding(get: { dropping.v }, set: { dropping.v = $0 }), perform: drop)
    }

    private var plugged: [OutputDeviceInfo] { m.devices.filter(\.isPluggedIn) }
    private var hasSpeakers: Bool { speakers.setup.members.count >= 2 }

    /// The chosen item while it is still there; else the headphone in use, else the first thing in the list.
    private var shown: GearPick? {
        switch gear.pick {
        case .dac(let uid)? where plugged.contains(where: { $0.uid == uid }): return gear.pick
        case .headphone(let id)? where gear.headphones.contains(where: { $0.id == id }): return gear.pick
        case .speakers? where hasSpeakers: return gear.pick
        default: break
        }
        if let h = gear.headphones.first(where: { GearStore.isOn($0, m.settings.rt.headphoneEQ) }) ?? gear.headphones.first { return .headphone(h.id) }
        if let d = plugged.first { return .dac(d.uid) }
        return hasSpeakers ? .speakers : nil
    }

    // MARK: list

    private var list: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("My gear").font(Typo.title(34)).padding(.bottom, 8)
            if !plugged.isEmpty {
                heading("DACs and amps")
                ForEach(plugged) { d in
                    row(.dac(d.uid), "hifireceiver", d.name, gear.dacs[d.uid] == nil ? "Connected" : "Connected, can store EQ")
                }
            }
            if !gear.headphones.isEmpty {
                heading("Headphones")
                ForEach(gear.headphones) { h in
                    row(.headphone(h.id), "headphones", h.name, status(h))
                }
            }
            if hasSpeakers {
                heading("Speakers")
                row(.speakers, "hifispeaker.2", speakerNames, speakerJobs)
            }
            addRow
        }
    }

    private func status(_ h: GearHeadphone) -> String {
        if h.profile == nil { return "No EQ yet" }
        return GearStore.isOn(h, m.settings.rt.headphoneEQ) ? "EQ on" : "EQ off"
    }

    private var speakerNames: String { speakers.setup.members.map(\.name).joined(separator: " and ") }
    private var speakerJobs: String { speakers.setup.enabled ? speakers.setup.members.map(\.role.title).joined(separator: ", ") : "Off" }

    private func heading(_ t: String) -> some View {
        Text(t).font(Typo.sans(12, .medium)).foregroundStyle(Brand.inkSecondary).padding(.horizontal, 16).padding(.top, 14)
    }

    private func row(_ pick: GearPick, _ icon: String, _ title: String, _ sub: String) -> some View {
        let on = shown == pick
        return Button { gear.select(pick) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(Typo.sans(20, .light)).frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.sans(14.5, .medium)).lineLimit(1)
                    Text(sub).font(Typo.sans(12)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: Metrics.radius(16), style: .continuous).fill(on ? Brand.panel2 : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private var addRow: some View {
        Button { hp.query = ""; adding.v.toggle() } label: {
            HStack(spacing: 14) {
                Image(systemName: "plus").font(Typo.sans(18, .light)).frame(width: 34)
                Text("Add gear").font(Typo.sans(14.5, .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .windowPopover(isPresented: Binding(get: { adding.v }, set: { adding.v = $0 }), edge: .trailing) {
            GearSearch(hp: hp,
                       onPick: { p in adding.v = false; add(p.name, p) },
                       onOpenFile: { adding.v = false; openFile(for: nil) },
                       onName: { n in adding.v = false; add(n, nil) })
        }
    }

    // MARK: detail

    private var panel: some View {
        VStack(alignment: .leading, spacing: 16) {
            detail
            if let n = gear.note { Note(text: n) }
            if let f = gear.failure { Note(text: f, color: .red) }
        }
        .padding(.horizontal, 28).padding(.vertical, 24)
        .frame(maxWidth: .infinity, minHeight: 480, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Metrics.sheetRadius, style: .continuous).fill(Brand.tile))
        .overlay(RoundedRectangle(cornerRadius: Metrics.sheetRadius, style: .continuous).strokeBorder(Brand.accent, lineWidth: dropping.v ? 2 : 0))
    }

    @ViewBuilder private var detail: some View {
        switch shown {
        case .headphone(let id)?:
            if let h = gear.headphones.first(where: { $0.id == id }) { headphone(h) }
        case .dac(let uid)?:
            if let d = plugged.first(where: { $0.uid == uid }) { dac(d) }
        case .speakers?: speakerDetail
        case nil: Note(text: "Add your headphones, or drop an EQ file here.")
        }
    }

    private func title(_ t: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(t).font(Typo.title(28)).lineLimit(2)
            Text(sub).font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func headphoneLine(_ h: GearHeadphone) -> String {
        var s = "On \(m.selectedDevice?.name ?? "no output")."
        if let source = h.profile?.source, !source.isEmpty { s += " EQ by \(source)" }
        return s
    }

    private func headphone(_ h: GearHeadphone) -> some View {
        let on = GearStore.isOn(h, m.settings.rt.headphoneEQ)
        let uid = m.selectedDevice?.uid ?? ""
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                title(h.name, headphoneLine(h))
                Spacer(minLength: 12)
                if let p = h.profile {
                    Button { setOn(!on, p) } label: { OnOffSwitch(on: on) }
                        .buttonStyle(.plain).accessibilityLabel("Headphone EQ").accessibilityValue(on ? "on" : "off")
                }
                Menu { Button("Remove") { remove(h) } } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().foregroundStyle(Brand.inkSecondary).accessibilityLabel("More")
            }
            if on, let saved = gear.savedEQ[uid] {
                Note(text: "This DAC already applies an EQ (\(saved)), so both are applied now.", color: Brand.caution)
            }
            if let p = h.profile {
                GearCurve(profile: p).frame(height: 240)
                GearFilterTable(filters: p.filters.filter(\.enabled))
            }
            ScrollView(.horizontal, showsIndicators: false) { actions(h) }
        }
    }

    private func actions(_ h: GearHeadphone) -> some View {
        HStack(spacing: 12) {
            if let p = h.profile, let d = m.selectedDevice, let dac = gear.dacs[d.uid], dac.model.bands > 0 {
                Button("Save to DAC") { saveToDAC(p, dac, d.uid) }.buttonStyle(.solid).disabled(gear.saving)
            }
            if h.profile == nil { findButton(h, "Find EQ") }
            Button("Open EQ file") { openFile(for: h.id) }.buttonStyle(.rule)
            if h.profile != nil { findButton(h, "Find another EQ") }
        }
    }

    private func findButton(_ h: GearHeadphone, _ label: String) -> some View {
        Button(label) { hp.query = h.name; hp.loadIndex(); finding.v.toggle() }
            .buttonStyle(.rule)
            .windowPopover(isPresented: Binding(get: { finding.v }, set: { finding.v = $0 }), edge: .top) {
                GearSearch(hp: hp, onPick: { p in finding.v = false; use(p, for: h.id) })
            }
    }

    private func dac(_ d: OutputDeviceInfo) -> some View {
        let model = gear.dacs[d.uid]?.model
        return VStack(alignment: .leading, spacing: 12) {
            title(d.name, d.rates.map(formatRate).joined(separator: ", "))
            if let model {
                Text(model.bands > 0 ? "Stores EQ, \(model.bands) bands" : "Cannot store EQ").font(Typo.sans(13))
                if !model.tested { Note(text: "Not tested on a real device yet") }
                if let saved = gear.savedEQ[d.uid] { Text("Last saved EQ: \(saved)").font(Typo.sans(13)) }
            }
        }
    }

    private var speakerDetail: some View {
        VStack(alignment: .leading, spacing: 18) {
            title(speakerNames, speakerJobs)
            ForEach(speakers.setup.members) { member in
                if let b = speakers.member(member.uid) { level(b) }
            }
            Button("Speaker set-up") { m.showLevelSpeakers() }.buttonStyle(.rule)
        }
    }

    private func level(_ b: Binding<SpeakerMember>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(b.wrappedValue.name).font(Typo.sans(14.5, .medium))
            Text(b.wrappedValue.role.title).font(Typo.sans(12)).foregroundStyle(Brand.inkSecondary)
            HStack {
                Text("Level").frame(width: 60, alignment: .leading)
                ValueSlider(value: b.trimDB, in: -24...6, step: 0.5)
                Text(String(format: "%+.1f dB", b.wrappedValue.trimDB)).monospacedDigit().frame(width: 64, alignment: .trailing)
            }
            .font(Typo.sans(13))
        }
    }

    // MARK: actions

    private func setOn(_ on: Bool, _ p: HeadphoneProfile) {
        if on { m.settings.rt.headphoneEQ = HeadphoneEQSettings(enabled: true, profile: p) }
        else { m.settings.rt.headphoneEQ.enabled = false }
    }

    /// A newly chosen EQ is applied at once, as choosing one on the Sound page does.
    private func use(_ p: HeadphoneProfile, for id: UUID) {
        gear.select(.headphone(id))
        gear.setProfile(p, for: id)
        setOn(true, p)
    }

    private func add(_ name: String, _ p: HeadphoneProfile?) {
        gear.select(.headphone(gear.add(name: name, profile: p)))
        if let p { setOn(true, p) }
    }

    private func remove(_ h: GearHeadphone) {
        if GearStore.isOn(h, m.settings.rt.headphoneEQ) { m.settings.rt.headphoneEQ = HeadphoneEQSettings() }
        gear.remove(h.id)
        gear.select(nil)
    }

    private func openFile(for id: UUID?) {
        let p = NSOpenPanel(); p.canChooseFiles = true; p.canChooseDirectories = false; p.allowedContentTypes = [.plainText, .json]
        p.message = "Choose an EQ file (.txt or .json)"
        if p.runModal() == .OK, let u = p.url { open(u, for: id) }
    }

    private func open(_ url: URL, for id: UUID?) {
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= EQFile.maxBytes else { throw AureonError.message("This file is larger than 1 MB.") }
            let p = try EQFile.read(data: Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
            if let id { use(p, for: id) } else { add(p.name, p) }
        } catch {
            gear.failure = error.localizedDescription
        }
    }

    /// A dropped file goes to the headphone on screen, else becomes a new one.
    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let first = providers.first else { return false }
        var target: UUID?
        if case .headphone(let id)? = shown { target = id }
        _ = first.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { open(url, for: target) } }
        }
        return true
    }

    private func findDACs() async {
        let devices = plugged
        gear.dacs = await Task.detached {
            var found: [String: ConnectedDAC] = [:]
            for d in devices {
                if let out = OutputDevice(id: d.id), let dac = DACEQ.connected(for: out) { found[d.uid] = dac }
            }
            return found
        }.value
    }

    private func saveToDAC(_ p: HeadphoneProfile, _ dac: ConnectedDAC, _ uid: String) {
        let fit = DACEQ.fit(p, to: dac.model)
        var lines = ["It replaces the custom EQ stored in the DAC and stays on with any player."] + fit.changes
        if !dac.model.tested { lines.append("This model has not been tested with Aureon yet.") }
        let a = NSAlert()
        a.messageText = "Save this EQ in \(dac.model.name)?"
        a.informativeText = lines.joined(separator: "\n\n")
        a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        gear.note = nil; gear.failure = nil; gear.saving = true
        Task {
            do {
                try await DACEQ.save(fit, to: dac)
                m.turnOffHeadphoneEQ(output: uid)
                gear.setSaved(p.name, output: uid)
                gear.note = "Saved in \(dac.model.name). Aureon's own EQ is off for this output, so it is not applied twice."
            } catch {
                gear.failure = error.localizedDescription
            }
            gear.saving = false
        }
    }
}

/// The AutoEQ search in a popover; with the other ways of adding gear when it is used for that.
private struct GearSearch: View {
    @ObservedObject var hp: HeadphoneModel
    let onPick: (HeadphoneProfile) -> Void
    var onOpenFile: (() -> Void)? = nil
    var onName: ((String) -> Void)? = nil

    private var typed: String { hp.query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Search your headphones, e.g. HD 650", text: $hp.query).textFieldStyle(.plain).ruleField().onSubmit { hp.loadIndex() }
                    .onChangeCompat(of: hp.query) { _, _ in if !hp.indexLoaded { hp.loadIndex() } }
                if hp.loading { ProgressView().controlSize(.small) }
            }
            if !hp.results.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(hp.results.prefix(8)) { e in result(e) }
                }
            }
            if let e = hp.error { Note(text: e, color: .red) }
            if let onOpenFile, let onName {
                HStack(spacing: 8) {
                    Button("Open EQ file", action: onOpenFile).buttonStyle(.rule)
                    Button("Add without EQ") { onName(typed) }.buttonStyle(.rule).disabled(typed.isEmpty)
                }
            }
        }
        .font(Typo.sans(13))
        .padding(14).frame(width: 380)
    }

    private func result(_ e: AutoEQEntry) -> some View {
        Button { hp.fetch(e) { p in onPick(p) } } label: {
            HStack {
                Text(e.name).lineLimit(1)
                Spacer()
                Text(e.source + (e.rig.isEmpty ? "" : " · " + e.rig)).font(Typo.caption).foregroundStyle(Brand.inkSecondary).lineLimit(1)
            }
            .contentShape(Rectangle()).padding(.vertical, 5)
        }
        .buttonStyle(.plain)
    }
}

/// The EQ's response with a dot on each filter.
private struct GearCurve: View {
    let profile: HeadphoneProfile
    private let rate = 48_000.0

    var body: some View {
        Canvas { ctx, size in draw(ctx, size) }
            .accessibilityLabel("EQ curve")
    }

    private func response(_ f: Double) -> Double { profile.responseDB(atHz: f, sampleRate: rate, includePreamp: false) }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let left: CGFloat = 46, bottom: CGFloat = 24
        let steps = 240
        let values = (0...steps).map { response(20 * pow(1000, Double($0) / Double(steps))) }
        let span = max(9, ceil((values.map(abs).max() ?? 0) + 1))
        func x(_ f: Double) -> CGFloat { left + (size.width - left - 4) * CGFloat(logX(f)) }
        func y(_ db: Double) -> CGFloat { (size.height - bottom) * CGFloat(0.5 - db / (2 * span)) }
        func label(_ t: String) -> Text { Text(t).font(Typo.sans(11)).foregroundColor(Brand.inkSecondary) }

        for (db, t) in [(6.0, "+6 dB"), (0, "0 dB"), (-6, "-6 dB")] {
            var grid = Path(); grid.move(to: CGPoint(x: left, y: y(db))); grid.addLine(to: CGPoint(x: size.width, y: y(db)))
            ctx.stroke(grid, with: .color(Brand.rule), lineWidth: 1)
            ctx.draw(label(t), at: CGPoint(x: 0, y: y(db)), anchor: .leading)
        }
        for (hz, t) in [(50.0, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1k"), (2000, "2k"), (5000, "5k"), (10000, "10k")] {
            ctx.draw(label(t), at: CGPoint(x: x(hz), y: size.height - 8))
        }
        var line = Path()
        for (i, db) in values.enumerated() {
            let pt = CGPoint(x: x(20 * pow(1000, Double(i) / Double(steps))), y: y(db))
            if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
        }
        ctx.stroke(line, with: .color(Brand.accent), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
        for f in profile.filters where f.enabled && f.fc >= 20 && f.fc <= 20_000 {
            let c = CGPoint(x: x(f.fc), y: y(response(f.fc)))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9)), with: .color(Brand.ink))
        }
    }
}

private struct GearFilterTable: View {
    let filters: [EQFilter]

    var body: some View {
        VStack(spacing: 0) {
            line("Filter", "Frequency", "Gain", "Q").font(Typo.sans(12, .medium)).foregroundStyle(Brand.inkSecondary)
            ForEach(filters.indices, id: \.self) { i in row(filters[i]) }
        }
    }

    private func row(_ f: EQFilter) -> some View {
        let passes = f.kind == .lowPass || f.kind == .highPass
        let gain = passes ? "" : String(format: "%+.1f dB", f.gainDB)
        return VStack(spacing: 0) {
            Rule()
            line(name(f.kind), "\(Int(f.fc.rounded()).formatted()) Hz", gain, String(format: "%.2f", f.q)).font(Typo.sans(13)).monospacedDigit()
        }
    }

    private func line(_ a: String, _ b: String, _ c: String, _ d: String) -> some View {
        HStack(spacing: 8) {
            Text(a).frame(maxWidth: .infinity, alignment: .leading)
            Text(b).frame(maxWidth: .infinity, alignment: .trailing)
            Text(c).frame(maxWidth: .infinity, alignment: .trailing)
            Text(d).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 4).padding(.vertical, 7)
    }

    private func name(_ k: EQFilter.Kind) -> String {
        switch k {
        case .peak: "Peak"
        case .lowShelf: "Low shelf"
        case .highShelf: "High shelf"
        case .lowPass: "Low pass"
        case .highPass: "High pass"
        }
    }
}
