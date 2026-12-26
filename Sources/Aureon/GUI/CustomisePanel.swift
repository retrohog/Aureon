import SwiftUI

// The Customise panel: it takes the queue's place beside the page, so every change shows in the real window while it is made.

extension PlayerModel {
    static let queueMotion = Animation.smooth(duration: 0.28)

    private var customiseMoment: CustomiseHistory.Moment { .init(layout: layout, look: look, family: themeFamily, appearance: appearance) }

    func toggleCustomise() {
        if customising { closeCustomise(); return }
        if djMode { djMode = false }
        // Now Playing fills the window, and Settings is too wide to share it
        if tab == .player || tab == .settings { go(.tab(.home)) }
        for t in CustomiseTab.allCases { ScrollMemory.shared.set(t.scrollKey, 0) }
        customiseHistory.begin(customiseMoment)
        // no withAnimation here or below: the panel fades by itself (see `ContentView.shell`), the page takes its new width once
        customising = true
    }
    func closeCustomise() {
        customising = false
        customiseHistory.end()
    }
    func noteCustomise() { if customising, !undoingCustomise { customiseHistory.note(customiseMoment) } }
    func undoCustomise() {
        guard let back = customiseHistory.undo() else { return }
        undoingCustomise = true
        defer { undoingCustomise = false }
        changingLook { layout = back.layout; look = back.look; appearance = back.appearance; themeFamily = back.family }
    }
    /// Puts one tab of the panel back the way it came.
    func resetCustomise(_ tab: CustomiseTab) {
        let d = WindowLayout()
        changingLook {
            var l = layout
            switch tab {
            case .window:
                l.shownSidebar = d.sidebar; l.sidebarRight = d.sidebarRight; l.counts = d.counts
                l.topAddFolder = d.topAddFolder; l.topDownloads = d.topDownloads; l.topMini = d.topMini
            case .home:
                l.homeOrder = d.homeOrder; l.homeHidden = d.homeHidden; l.homeCover = d.homeCover; l.greeting = d.greeting; l.moodChips = d.moodChips
            case .player: l.bar = d.bar
            case .look: l.corners = d.corners; l.coverTint = d.coverTint
            }
            layout = l
            guard tab == .look else { return }
            var k = look
            k.density = LookSettings.defaults.density; k.textScale = LookSettings.defaults.textScale; k.accentHex = nil
            k.pureBlack = LookSettings.defaults.pureBlack
            look = k
            appearance = .system
            choose(family: Theme.standardFamily)
        }
    }

    /// The queue button: while the panel is open it takes the queue's place, so the button swaps them.
    func toggleQueue() {
        if customising { closeCustomise(); showQueue = true } else { showQueue.toggle() }
    }
    func toggleSidebar() { withAnimation(Self.queueMotion) { layout.sidebarHidden.toggle() } }
    func apply(_ p: LayoutPreset) { withAnimation(Self.queueMotion) { layout = p.applied(to: layout); showQueue = p.opensQueue } }
    func apply(_ s: SavedLayout) { withAnimation(Self.queueMotion) { layout = s.layout; showQueue = s.queue } }
}

enum CustomiseTab: String, CaseIterable, Identifiable {
    case window, home, player, look
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var scrollKey: String { "customise|" + rawValue }
}

struct CustomiseButton: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View {
        Button { m.toggleCustomise() } label: { Image(systemName: "slider.horizontal.3") }
            .buttonStyle(RoundIconStyle(on: m.customising, size: 40)).help("Customise the window")
            .accessibilityLabel("Customise").accessibilityValue(m.customising ? "Open" : "Closed").layoutProbe("top.customise")
    }
}

struct SidebarButton: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View {
        let hidden = m.layout.sidebarHidden
        Button { m.toggleSidebar() } label: { Image(systemName: m.layout.sidebarRight ? "sidebar.right" : "sidebar.left") }
            .buttonStyle(RoundIconStyle(size: 36, filled: m.theme.hasCapsuleBar)).help(hidden ? "Show the sidebar (⌃⌘S)" : "Hide the sidebar (⌃⌘S)")
            .accessibilityLabel(hidden ? "Show the sidebar" : "Hide the sidebar").layoutProbe("top.sidebar")
    }
}

struct CustomisePanel: View {
    @EnvironmentObject var m: PlayerModel
    /// The window is too narrow for the sidebar that was chosen, so it shows icons.
    var sidebarGivesWay = false
    @StateObject private var chrome = ChromeState()

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 4) {
                    Text("Customise").font(Typo.serif(20, .medium))
                    Spacer(minLength: 8)
                    Button { m.undoCustomise() } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(IconButtonStyle()).disabled(m.customiseHistory.past.isEmpty).help("Undo the last change").accessibilityLabel("Undo")
                    Button("Done") { m.closeCustomise() }.buttonStyle(.solid)
                }
                SegmentedChoice(selection: $m.customiseTab, items: CustomiseTab.allCases, label: { $0.title }, singleLine: true)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
            Rule(strength: 0.6)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch m.customiseTab {
                    case .window: CustomiseWindow(sidebarGivesWay: sidebarGivesWay)
                    case .home: CustomiseHome()
                    case .player: CustomisePlayer()
                    case .look: CustomiseLook()
                    }
                    Button("Reset \(m.customiseTab.title.lowercased()) to the original") { m.resetCustomise(m.customiseTab) }
                        .buttonStyle(.plain).font(Typo.sans(13, .medium)).foregroundStyle(Brand.accentText)
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            // a new colour, spacing or corner rebuilds the window: the panel stays where it was scrolled
            .modifier(UnderChromeScroll(chrome: chrome, inset: 0))
            .environment(\.scrollKey, m.customiseTab.scrollKey)
            .id(m.customiseTab)
        }
        .onChangeCompat(of: m.customiseTab) { _, t in if t == .home, m.tab != .home { m.go(.tab(.home)) } }
        .frame(width: QueuePanel.width).frame(maxHeight: .infinity)
        .background(Brand.sheet)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.sheetRadius, style: .continuous))
        .layoutProbe("customise.panel")
    }
}

// MARK: - Parts

private struct CustomiseGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Typo.sans(12.5, .medium)).foregroundStyle(Brand.inkSecondary)
            content
        }
    }
}

private struct CustomiseSwitch: View {
    let title: String
    @Binding var on: Bool
    var body: some View {
        HStack {
            Text(title).font(Typo.sans(14))
            Spacer(minLength: 8)
            Toggle("", isOn: $on).labelsHidden().accessibilityLabel(title).fixedSize()
        }
        .frame(minHeight: 28)
    }
}

/// Rows with a switch each, put in order by dragging (or with Move up and Move down in the right-click menu).
struct ArrangeList<Item: Hashable>: View {
    let items: [Item]
    let title: (Item) -> String
    let isOn: (Item) -> Bool
    let set: (Item, Bool) -> Void
    let reorder: ([Item]) -> Void
    @StateObject private var dragged = Box<Item?>(nil)

    var body: some View {
        VStack(spacing: 2) {
            ForEach(items, id: \.self) { it in row(it) }
        }
    }

    private func row(_ it: Item) -> some View {
        let i = items.firstIndex(of: it) ?? 0
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").font(Typo.sans(12)).foregroundStyle(Brand.inkTertiary)
            Text(title(it)).font(Typo.sans(14)).foregroundStyle(isOn(it) ? Brand.ink : Brand.inkSecondary).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(get: { isOn(it) }, set: { set(it, $0) })).labelsHidden().accessibilityLabel(title(it)).fixedSize()
        }
        .padding(.horizontal, 10).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).fill(Brand.panel2))
        .contentShape(Rectangle())
        .contextMenu {
            Button("Move up") { step(it, to: i - 1) }.disabled(i == 0)
            Button("Move down") { step(it, to: i + 1) }.disabled(i + 1 >= items.count)
        }
        .reorders(it, dragged: dragged) { from in
            // a drag that moves nothing must not write: it would save an order nobody chose
            let next = Arrange.drag(from, onto: it, in: items)
            if next != items { withAnimation(Motion.glide) { reorder(next) } }
        }
    }

    private func step(_ it: Item, to i: Int) {
        guard items.indices.contains(i) else { return }
        withAnimation(Motion.glide) { reorder(Arrange.drag(it, onto: items[i], in: items)) }
    }
}

// MARK: - Tabs

private struct CustomiseWindow: View {
    @EnvironmentObject var m: PlayerModel
    let sidebarGivesWay: Bool
    @StateObject private var name = Box("")

    var body: some View {
        CustomiseGroup(title: "Layouts") {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(LayoutPreset.allCases) { p in
                    tile(p.title, icon: p.icon, on: p.applied(to: m.layout) == m.layout && m.showQueue == p.opensQueue) { m.apply(p) }
                }
                ForEach(m.savedLayouts) { s in
                    tile(s.name, icon: "bookmark", on: s.layout == m.layout && s.queue == m.showQueue) { m.apply(s) }
                        .contextMenu {
                            Button("Update with the window as it is now") {
                                if let i = m.savedLayouts.firstIndex(where: { $0.id == s.id }) { m.savedLayouts[i].layout = m.layout; m.savedLayouts[i].queue = m.showQueue }
                            }
                            Button("Delete “\(s.name)”") { m.savedLayouts.removeAll { $0.id == s.id } }
                        }
                }
            }
            HStack(spacing: 8) {
                TextField("Name this layout", text: $name.v).textFieldStyle(.plain).font(Typo.sans(13.5)).onSubmit(save)
                    .padding(.horizontal, 12).frame(height: 32).background(Capsule().fill(Brand.panel2))
                Button("Save", action: save).buttonStyle(.rule).disabled(trimmed.isEmpty)
            }
            if m.showQueue { Text("The queue is open behind this panel.").font(Typo.caption).foregroundStyle(Brand.inkSecondary) }
        }
        CustomiseGroup(title: "Sidebar") {
            SegmentedChoice(selection: Binding(get: { m.layout.shownSidebar }, set: { v in withAnimation(PlayerModel.queueMotion) { m.layout.shownSidebar = v } }),
                            items: SidebarSize.allCases, label: { $0.title }, singleLine: true)
            SegmentedChoice(selection: Binding(get: { m.layout.sidebarRight }, set: { v in withAnimation(PlayerModel.queueMotion) { m.layout.sidebarRight = v } }),
                            items: [false, true], label: { $0 ? "Right" : "Left" }, singleLine: true)
            CustomiseSwitch(title: "Counts beside Albums, Artists and Songs", on: $m.layout.counts).disabled(m.layout.shownSidebar != .wide)
            if sidebarGivesWay {
                Text("There is no room for the wide sidebar beside this panel. It shows when you close the panel or widen the window.").font(Typo.caption).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        CustomiseGroup(title: "Top bar") {
            CustomiseSwitch(title: "Add folder", on: $m.layout.topAddFolder)
            CustomiseSwitch(title: "Downloads", on: $m.layout.topDownloads)
            CustomiseSwitch(title: "Mini player", on: $m.layout.topMini)
        }
    }

    private var trimmed: String { name.v.trimmingCharacters(in: .whitespaces) }
    private func save() {
        guard !trimmed.isEmpty else { return }
        m.savedLayouts.append(SavedLayout(name: trimmed, layout: m.layout, queue: m.showQueue))
        name.v = ""
    }

    private func tile(_ title: String, icon: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(Typo.sans(14))
                Text(title).font(Typo.sans(13.5, on ? .medium : .regular)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(on ? Brand.accentText : Brand.ink)
            .padding(.horizontal, 12).frame(height: 40)
            .background(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).fill(Brand.panel2))
            .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).strokeBorder(Brand.accent, lineWidth: on ? 1.5 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title + " layout").accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct CustomiseHome: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View {
        CustomiseGroup(title: "Sections, drag to reorder") {
            ArrangeList(items: m.layout.homeList, title: { $0.title }, isOn: { !m.layout.homeHidden.contains($0) },
                        set: { s, on in if on { m.layout.homeHidden.removeAll { $0 == s } } else { m.layout.homeHidden.append(s) } },
                        reorder: { m.layout.homeOrder = $0 })
            Text("A section shows when there is something to put in it.").font(Typo.caption).foregroundStyle(Brand.inkSecondary)
        }
        CustomiseGroup(title: "Top of the page") {
            CustomiseSwitch(title: "Greeting", on: $m.layout.greeting)
            CustomiseSwitch(title: "Mood buttons", on: $m.layout.moodChips)
        }
        LookSliderRow(title: "Cover size", value: $m.layout.homeCover, defaultValue: 1, range: WindowLayout.homeCoverRange, deferred: true)
        if m.tab != .home { Button("Go to Home") { m.go(.tab(.home)) }.buttonStyle(.rule) }
    }
}

/// The one control for the player bar, in this panel and in Settings.
struct BarStyleChoice: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View {
        SegmentedChoice(selection: $m.layout.bar.style, items: PlayerBarStyle.allCases, label: { $0.title }, singleLine: true)
    }
}

private struct CustomisePlayer: View {
    @EnvironmentObject var m: PlayerModel
    private var ownKnob: Bool { PlayerBar.shape(m.theme, m.layout.bar) == .frontPanel }
    var body: some View {
        CustomiseGroup(title: "Player bar") {
            BarStyleChoice()
            Text("Standard follows your theme. Hi-fi works with every theme.").font(Typo.caption).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
        }
        CustomiseGroup(title: "Volume") {
            if ownKnob {
                Text("The hi-fi bar has its own knob: drag around it to turn it.").font(Typo.caption).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
            } else {
                SegmentedChoice(selection: $m.layout.bar.volume, items: VolumeStyle.allCases, label: { $0.title }, singleLine: true)
            }
            if ownKnob {
                EmptyView()
            } else if m.layout.bar.volume == .slider {
                LookSliderRow(title: "Slider length", value: $m.layout.bar.sliderWidth, defaultValue: BarOptions().sliderWidth, range: BarOptions.sliderRange, deferred: true, format: { "\(Int($0.rounded()))" })
            } else if m.layout.bar.volume == .knob {
                Text("Drag around the knob to turn it.").font(Typo.caption).foregroundStyle(Brand.inkSecondary)
            } else {
                Text("The button opens the slider.").font(Typo.caption).foregroundStyle(Brand.inkSecondary)
            }
        }
        CustomiseGroup(title: "Buttons") {
            CustomiseSwitch(title: "Heart", on: $m.layout.bar.like)
            CustomiseSwitch(title: "Add to playlist", on: $m.layout.bar.add)
            CustomiseSwitch(title: "Lyrics", on: $m.layout.bar.lyrics)
            CustomiseSwitch(title: "Queue", on: $m.layout.bar.queue)
            CustomiseSwitch(title: "Full screen", on: $m.layout.bar.fullScreen)
            CustomiseSwitch(title: "Output", on: $m.layout.bar.output)
            CustomiseSwitch(title: "Sleep timer", on: $m.layout.bar.sleep)
            CustomiseSwitch(title: "Sound quality", on: $m.layout.bar.quality)
        }
        CustomiseGroup(title: "Time on the right") {
            SegmentedChoice(selection: $m.layout.bar.timeLeft, items: [false, true], label: { $0 ? "Time left" : "Length" }, singleLine: true)
        }
        Text("In a narrow window the bar puts the least important things away by itself.").font(Typo.caption).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct CustomiseLook: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View {
        CustomiseGroup(title: "Mode") {
            SegmentedChoice(selection: $m.appearance, items: AppearanceMode.pickerOrder, label: { $0.title }, icon: { $0.icon }, singleLine: true)
            CustomiseSwitch(title: "Pure black in dark mode", on: $m.look.pureBlack)
        }
        CustomiseGroup(title: "Colour") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(Theme.families) { f in family(f) }
            }
        }
        CustomiseGroup(title: "Accent") {
            AccentPicker(compact: true)
        }
        CustomiseGroup(title: "Corners") {
            SegmentedChoice(selection: $m.layout.corners, items: CornerStyle.allCases, label: { $0.title }, singleLine: true)
        }
        CustomiseGroup(title: "Spacing") {
            SegmentedChoice(selection: $m.look.density, items: UIDensity.allCases, label: { $0.title }, singleLine: true)
        }
        LookSliderRow(title: "Text size", value: $m.look.textScale, defaultValue: 1, range: LookSettings.textScaleRange, deferred: true)
        CustomiseSwitch(title: "Cover colours behind Home", on: $m.layout.coverTint)
        Button("More in Settings") { m.closeCustomise(); m.go(.settings(.appearance)) }.buttonStyle(.rule)
    }

    private func family(_ f: Theme.Family) -> some View {
        let on = m.themeFamily == f.id, t = m.theme.isLight ? f.light : f.dark
        return Button { m.choose(family: f.id) } label: {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).fill(t.sidebar)
                    .overlay(Circle().fill(t.accent).frame(width: 14, height: 14))
                    .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).strokeBorder(on ? Brand.accent : Brand.controlEdge, lineWidth: on ? 2 : 1))
                    .frame(height: 38)
                Text(f.name).font(Typo.sans(12, on ? .medium : .regular)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(f.name).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The columns of the Songs page.
struct ColumnsButton: View {
    @EnvironmentObject var m: PlayerModel
    @StateObject private var open = Box(false)
    var body: some View {
        Button { open.v.toggle() } label: { Image(systemName: "tablecells") }
            .buttonStyle(IconButtonStyle()).help("Choose and order the columns").accessibilityLabel("Columns")
            .windowPopover(isPresented: $open.v, edge: .bottom) { ColumnsEditor().environmentObject(m) }
    }
}

private struct ColumnsEditor: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Columns").font(Typo.serif(16, .medium))
                Spacer()
                Button("Reset") { let d = WindowLayout(); m.layout.columns = d.columns; m.layout.columnOrder = d.columnOrder }.buttonStyle(.plain).font(Typo.sans(13, .medium)).foregroundStyle(Brand.accentText)
            }
            ArrangeList(items: m.layout.columnOrder, title: { $0.title }, isOn: { m.layout.columns.contains($0) },
                        set: { c, on in if on { m.layout.columns.append(c) } else { m.layout.columns.removeAll { $0 == c } } },
                        reorder: { m.layout.columnOrder = $0 })
            Text("Drag to reorder. When the list is narrow, some step aside.").font(Typo.caption).foregroundStyle(Brand.inkSecondary)
        }
        .padding(14).frame(width: 270).background(Brand.canvas).foregroundStyle(Brand.ink)
    }
}
