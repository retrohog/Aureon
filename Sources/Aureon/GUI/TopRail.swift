import SwiftUI

// The top bar of the Pulse shell and the page tabs under it (the rail down the left is in RailViews.swift). The top bar holds the window buttons, the mark, Back and Forward, Home, the always-visible search,
// the output chip and Settings. On Now Playing the bar rests: it fades after
// a few seconds without the pointer, and returns with any movement or key.

/// Whether the interface is awake. Pointer movement and keys wake it; a few seconds of nothing lets the Gallery's controls and the rail fall away.
/// One timer, rescheduled lazily: a pointer move only records the time, so waking costs nothing per event.
@MainActor
final class IdleTracker: ObservableObject {
    @Published private(set) var awake = true
    /// Whether to stay awake whatever the time (not on the Gallery, paused, in tests and snapshots).
    var holdsAwake: () -> Bool = { false }
    static let delay: TimeInterval = 3.5
    /// Tests and snapshots show the whole interface (`AUREON_IDLE=1` asks a snapshot for the resting one).
    static let disabled: Bool = {
        let e = ProcessInfo.processInfo.environment
        return e["AUREON_IDLE"] == nil && (e["AUREON_TESTING"] != nil || e["AUREON_SNAPSHOT"] != nil)
    }()
    private var lastPoke = Date()
    private var timer: Timer?

    func poke() {
        lastPoke = Date()
        if !awake { withAnimation(Motion.glide) { awake = true } }
        if timer == nil { schedule(Self.delay) }
    }

    private func schedule(_ after: TimeInterval) {
        timer = Timer.scheduledTimer(withTimeInterval: after, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    /// What to do when the timer fires: keep the interface in view (resting is off, a snapshot or test, or something needs it), wait for the rest of the delay, or rest.
    enum Decision: Equatable { case stayAwake, waitMore(TimeInterval), rest }
    static func decision(restControls: Bool, idle: TimeInterval, holds: Bool, disabled: Bool) -> Decision {
        if !restControls { return .stayAwake }
        if idle < delay { return .waitMore(delay - idle) }
        return disabled || holds ? .waitMore(delay) : .rest
    }

    private func check() {
        timer = nil
        switch Self.decision(restControls: Look.current.restControls, idle: Date().timeIntervalSince(lastPoke), holds: holdsAwake(), disabled: Self.disabled) {
        case .stayAwake: if !awake { awake = true }
        case .waitMore(let t): schedule(t)
        case .rest: withAnimation(Motion.carpet) { awake = false }
        }
    }

    /// Starts resting at once (a snapshot of the resting state).
    func rest() { withAnimation(Motion.carpet) { awake = false } }
}

/// The planet mark: a small world with its orbit, drawn with fine strokes. The only ornament of the interface.
struct PlanetMark: View {
    var size: CGFloat = 24
    var body: some View {
        Canvas { ctx, sz in
            let c = CGPoint(x: sz.width / 2, y: sz.height / 2), r = min(sz.width, sz.height) * 0.27
            let gold = Brand.accentText
            // the far half of the orbit passes behind the planet, the near half in front
            let orbit = CGRect(x: c.x - sz.width * 0.46, y: c.y - sz.height * 0.14, width: sz.width * 0.92, height: sz.height * 0.28)
            var ring = Path(ellipseIn: orbit)
            ring = ring.applying(CGAffineTransform(translationX: -c.x, y: -c.y).rotated(by: -.pi / 9).translatedBy(x: c.x, y: c.y))
            ctx.stroke(ring, with: .color(gold.opacity(0.55)), lineWidth: 0.75)
            let disc = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            ctx.fill(disc, with: .color(Brand.canvas))
            ctx.fill(disc, with: .color(gold.opacity(0.14)))
            ctx.stroke(disc, with: .color(gold), lineWidth: 1)
            // a fine meridian across the planet, and the moon on the orbit
            var meridian = Path(); meridian.addArc(center: c, radius: r, startAngle: .degrees(-100), endAngle: .degrees(100), clockwise: false)
            meridian = meridian.applying(CGAffineTransform(translationX: -c.x, y: -c.y).scaledBy(x: 0.45, y: 1).translatedBy(x: c.x, y: c.y))
            ctx.stroke(meridian, with: .color(gold.opacity(0.6)), lineWidth: 0.5)
            let moon = CGPoint(x: c.x + sz.width * 0.40, y: c.y - sz.height * 0.14)
            ctx.fill(Path(ellipseIn: CGRect(x: moon.x - 1.6, y: moon.y - 1.6, width: 3.2, height: 3.2)), with: .color(gold))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Aureon")
    }
}

/// A round icon button of the top bar and the player bar: 36 points, a soft disc under the pointer, the accent when it is on.
struct RoundIconStyle: ButtonStyle {
    var on = false
    var size: CGFloat = 36
    var filled = false
    func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration, on: on, size: size, filled: filled) }
    private struct Inner: View {
        let configuration: Configuration
        let on: Bool
        let size: CGFloat
        let filled: Bool
        @StateObject private var hover = Box(false)
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(Typo.sans(16, .regular))
                .foregroundStyle(on ? Brand.accentText : (hover.v || configuration.isPressed || Theme.current.isLight ? Brand.ink : Brand.inkSecondary).opacity(enabled ? 1 : 0.4))
                .frame(width: size, height: size)
                .background(Circle().fill(Brand.ink.opacity(configuration.isPressed ? 0.14 : (hover.v && enabled ? 0.08 : 0))))
                .background(Circle().fill(Brand.panel2).opacity(filled ? 1 : 0))
                .overlay(Circle().strokeBorder(Brand.controlEdge, lineWidth: 1))
                .contentShape(Circle())
                .animation(Motion.touch, value: hover.v)
                .onHover { hover.v = $0 }
        }
    }
}

/// The bar across the top of the window.
struct PulseTopBar: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var idle: IdleTracker
    @State private var width: CGFloat = 1100
    @State private var rightWidth: CGFloat = 280

    private var resting: Bool { !idle.awake && m.tab == .player && !m.djMode }
    /// In a narrow window the Add folder button is its icon only.
    private var compact: Bool { width < 1000 }
    /// Now Playing has no sidebar and nothing to arrange.
    private var fullWindow: Bool { m.tab == .player }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                Color.clear.frame(width: 92, height: 1)          // room for the window buttons (placed by `WindowChrome`, ending at 78) and clear space after them
                PlanetMark(size: 28).help("Aureon")
                if !fullWindow { SidebarButton().padding(.leading, 8) }
                NavButtons().padding(.leading, fullWindow ? 12 : 4)
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                HomeButton()
                TopSearchField()
                if m.layout.topAddFolder { AddFolderButton(compact: compact) }
            }
            .frame(maxWidth: 600)
            // the search sits between the buttons at the left and the controls at the right, whatever their width (they never overlap it)
            .padding(.leading, 250).padding(.trailing, max(250, rightWidth + 28))
            HStack(spacing: 8) {
                if m.layout.topDownloads { DownloadsControl() }
                // a narrow window takes the room of the Customise button from the chip, not from the search
                OutputChip().frame(maxWidth: compact && !fullWindow ? 182 : 230)
                if m.layout.topMini { MiniToggleButton() }
                if !fullWindow { CustomiseButton() }
                SettingsButton()
            }
            .fixedSize()
            // what the controls at the right need: the search keeps clear of it
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { rightWidth = $0 + 16 }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 16)
            // ⌥⌘D: the quick control panel
            Button { withAnimation(Motion.glide) { m.toggleQuickPanel(.rail) } } label: { Color.clear }
                .buttonStyle(.plain).keyboardShortcut("d", modifiers: [.option, .command]).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .frame(height: Metrics.topBarHeight)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .opacity(resting ? 0 : 1)
        .allowsHitTesting(!resting)
        .accessibilityElement(children: .contain)
    }
}

/// Add folder, beside the search, on every page: it opens the same choice of folders as the Library's own button. In a narrow window it is the icon alone.
struct AddFolderButton: View {
    @EnvironmentObject var m: PlayerModel
    var compact = false
    @StateObject private var hover = Box(false)

    var body: some View {
        Button { m.chooseMusicFolders() } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder.badge.plus").font(Typo.sans(14, .regular))
                if !compact { Text("Add folder").font(Typo.sans(13.5, .medium)).lineLimit(1).fixedSize() }
            }
            .foregroundStyle(hover.v || Theme.current.isLight ? Brand.ink : Brand.inkSecondary)
            .padding(.horizontal, compact ? 12 : 16).frame(height: 38)
            .background(Capsule().fill(Brand.panel2))
            .overlay(Capsule().strokeBorder(Brand.controlEdge, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).onHover { hover.v = $0 }.animation(Motion.touch, value: hover.v)
        .help("Add a music folder…").accessibilityLabel("Add folder").layoutProbe("top.addFolder")
    }
}

extension PlayerModel {
    /// The choice of music folders (the one the Library's Add folder button opens).
    func chooseMusicFolders() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true
        p.message = "Choose the folder(s) that contain your music"
        DispatchQueue.main.async { [weak self] in if p.runModal() == .OK { p.urls.forEach { self?.library.addFolder($0) } } }
    }
}

extension PlayerModel {
    /// The destination that is on screen. Diagnostics are a section of the settings page that belongs to Sound.
    var currentDestination: RailDestination {
        if djMode { return .sound }
        return RailDestination.of(tab)
    }
}

struct HomeButton: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View {
        let on = m.currentDestination == .home && m.tab == .home
        Button { withAnimation(Motion.page) { m.go(.tab(.home)) } } label: { Image(systemName: on ? "house.fill" : "house") }
            .buttonStyle(RoundIconStyle(on: on, size: 40))
            .help("Home").accessibilityLabel("Home").accessibilityAddTraits(on ? .isSelected : []).layoutProbe("top.home")
    }
}

/// The mini player button of the top bar, on every page and in every Now Playing layout: it opens the mini player, or puts it away when it is open.
struct MiniToggleButton: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View {
        let on = m.mini.isFloatingOpen || m.mini.isPopoverOpen
        Button { m.mini.toggle() } label: { Image(systemName: "pip") }
            .buttonStyle(RoundIconStyle(on: on, size: 40)).help("Mini player (⌥⌘M)")
            .accessibilityLabel("Mini player").accessibilityIdentifier("top.mini").layoutProbe("top.mini")
    }
}

struct SettingsButton: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View {
        let on = m.currentDestination == .settings
        Button { withAnimation(Motion.page) { m.go(.settings(m.settingsSection)) } } label: { Image(systemName: "gearshape") }
            .buttonStyle(RoundIconStyle(on: on, size: 40)).help("Settings").accessibilityLabel("Settings").layoutProbe("top.settings")
    }
}

/// The search field, always in the bar: a real text field. Clicking it opens the Search page, typing shows suggestions under it and the results behind it
/// at once (no Return needed), the arrow keys move through the suggestions, Return searches, Escape closes the list and then clears the field. ⌘K is the
/// separate quick-find for pages and actions.
struct TopSearchField: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View { TopSearchFieldBody(s: m.search) }
}

private struct TopSearchFieldBody: View {
    @EnvironmentObject var m: PlayerModel
    @ObservedObject var s: SearchModel
    @FocusState private var focused: Bool
    @StateObject private var hover = Box(false)
    @State private var tipsOpen = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(Typo.sans(14, .regular))
            TextField("Search songs, albums, artists", text: $m.searchText)
                .textFieldStyle(.plain).font(Typo.sans(14.5, .medium)).focused($focused)
                .onSubmit { if s.highlight < 0 { m.submitSearch() } }
                // Focus alone never navigates: the system gives the field its focus back when a page is rebuilt (opening Now Playing, for one), and
                // that must not pull the window back to Search. A click on the field opens the Search page (see the tap below).
                .onChangeCompat(of: focused) { _, now in
                    s.focused = now
                    s.dropdownOpen = now && !m.searchText.trimmingCharacters(in: .whitespaces).isEmpty && m.tab == .search
                }
                // leaving the Search page (Now Playing, the Library…) puts the field away: no focus, no list
                .onChangeCompat(of: m.tab) { _, tab in if tab != .search { focused = false; s.dropdownOpen = false; s.highlight = -1 } }
                .onChangeCompat(of: m.searchText) { _, t in s.highlight = -1; s.dropdownOpen = focused && !t.trimmingCharacters(in: .whitespaces).isEmpty }
            if !m.searchText.isEmpty {
                Button { m.searchText = ""; s.dropdownOpen = false; focused = true } label: { Image(systemName: "xmark.circle.fill").font(Typo.sans(14)) }
                    .buttonStyle(.plain).help("Clear the search").accessibilityLabel("Clear the search")
            }
            Button { tipsOpen.toggle() } label: { Image(systemName: "questionmark.circle").font(Typo.sans(14)) }
                .buttonStyle(.plain).help("Search tips").accessibilityLabel("Search tips")
                .popover(isPresented: $tipsOpen, arrowEdge: .bottom) { SearchTips { tipsOpen = false }.environmentObject(m) }
            Button { withAnimation(Motion.glide) { m.showPalette = true } } label: {
                Text("⌘K").font(Typo.mono(11, .regular)).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: Metrics.tagRadius, style: .continuous).fill(Brand.ink.opacity(0.08)))
            }
            .buttonStyle(.plain).keyboardShortcut("k", modifiers: .command).help("Find a page or an action (⌘K)").accessibilityLabel("Quick find")
        }
        .foregroundStyle(hover.v || focused ? Brand.ink : Brand.inkSecondary)
        .padding(.horizontal, 16).frame(height: 38).frame(maxWidth: .infinity)
        .background(Capsule().fill(Brand.panel2))
        .overlay(Capsule().strokeBorder(Brand.accent.opacity(focused ? 0.9 : 0), lineWidth: 1.5))
        .contentShape(Capsule())
        .simultaneousGesture(TapGesture().onEnded { focused = true; if m.tab != .search { withAnimation(Motion.page) { m.go(.tab(.search)) } } })
        .onHover { hover.v = $0 }.animation(Motion.touch, value: hover.v).animation(Motion.touch, value: focused)
        // the keys that move through the list: only while it is open, and a handled key never reaches the text field
        .onKeyMonitor(.downArrow, active: s.dropdownOpen) { let n = m.searchSuggestions().count; if n > 0 { s.highlight = min(n - 1, s.highlight + 1) }; return .handled }
        .onKeyMonitor(.upArrow, active: s.dropdownOpen) { s.highlight = max(-1, s.highlight - 1); return .handled }
        .onKeyMonitor(.return, active: s.dropdownOpen && s.highlight >= 0, repeats: false) {
            let rows = m.searchSuggestions()
            if rows.indices.contains(s.highlight) { m.activate(rows[s.highlight]) } else { m.submitSearch() }
            return .handled
        }
        .onKeyMonitor(.escape, active: focused, repeats: false) {
            if s.dropdownOpen { s.dropdownOpen = false; s.highlight = -1 } else { m.searchText = ""; focused = false }
            return .handled
        }
        .anchorPreference(key: SearchFieldAnchorKey.self, value: .bounds) { $0 }
        .help("Search your library").accessibilityLabel("Search").layoutProbe("top.search")
    }
}

/// The output and its rate, as a chip: a dot in the accent, the device, the rate it runs at. It opens the quick controls.
struct OutputChip: View {
    @EnvironmentObject var m: PlayerModel
    /// The top bar's chip is `.rail`; the chip in the controls of Now Playing is `.stage`.
    var anchor: QuickPanelAnchor = .rail
    @StateObject private var hover = Box(false)

    private var text: String {
        let name = ProcessInfo.processInfo.environment["AUREON_SNAPSHOT_DEVICE"] ?? m.selectedDevice.map { QuickDevices.shortName($0.name) } ?? "No device"
        guard m.isActive, let rate = m.status.info?.sampleRate, rate > 0 else { return name }
        return name + " · " + formatRate(rate)
    }

    var body: some View {
        Button { withAnimation(Motion.glide) { m.toggleQuickPanel(anchor) } } label: {
            HStack(spacing: 8) {
                Circle().fill(Brand.accent).frame(width: 8, height: 8)
                Text(text).font(Typo.sans(13, .medium)).lineLimit(1)
            }
            .foregroundStyle(m.quickPanel == anchor || hover.v || Theme.current.isLight ? Brand.ink : Brand.inkSecondary)
            .padding(.horizontal, 14).frame(height: Metrics.pillHeight)
            .background(Capsule().fill(Brand.ink.opacity(m.quickPanel == anchor ? 0.1 : (hover.v ? 0.06 : 0))))
            .background(Capsule().fill(Brand.panel2).opacity(m.theme.hasCapsuleBar ? 1 : 0))
            .overlay(Capsule().strokeBorder(Brand.controlEdge, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).onHover { hover.v = $0 }.animation(Motion.touch, value: hover.v)
        .help("Output: \(m.selectedDevice?.name ?? "none"). Quick controls (⌥⌘D)")
        .accessibilityLabel("Output").accessibilityValue(text).layoutProbe("output.\(anchor)")
        .windowPopover(isPresented: Binding(get: { m.quickPanel == anchor }, set: { if !$0, m.quickPanel == anchor { m.quickPanel = nil } }), edge: anchor == .rail ? .bottom : .top) {
            QuickPanelView().environmentObject(m)
        }
    }
}

/// The pages of a destination in one row of plain words: the one you are on in ink with a line of the accent under it, a hairline under the whole row.
/// The row starts where the page's content does and scrolls sideways under a soft edge when the window is narrow.
struct SubNavBar: View {
    @EnvironmentObject var m: PlayerModel
    let destination: RailDestination

    private func hidden(_ t: NavTarget) -> Bool { if case .tab(let tab) = t { return m.sidebar.isHidden(tab) } else { return false } }

    private func line(_ items: [NavTarget]) -> some View {
        HStack(spacing: 28) {
            ForEach(items) { t in
                SubNavTab(title: t.title, on: m.isCurrent(t)) { withAnimation(Motion.page) { m.go(t) } }
                    .contextMenu { if let e = RailEntry.target(t) { RailPinButton(entry: e) } }
            }
        }.fixedSize()
    }

    var body: some View {
        let items = destination.subNav.filter { !hidden($0) || m.isCurrent($0) }
        ViewThatFits(in: .horizontal) {
            line(items).frame(maxWidth: .infinity, alignment: .leading)
            ScrollView(.horizontal, showsIndicators: false) { line(items) }
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.94), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
        }
        .frame(height: 40)
        .background(alignment: .bottom) { Rule() }
        .padding(.horizontal, 28)
        .layoutProbe("subnav")
    }
}

private struct SubNavTab: View {
    let title: String
    let on: Bool
    let action: () -> Void
    @StateObject private var hover = Box(false)

    var body: some View {
        Button(action: action) {
            Text(title).font(Typo.sans(15, on ? .medium : .regular)).lineLimit(1)
                .foregroundStyle(on || hover.v ? Brand.ink : Brand.inkSecondary)
                .frame(height: 40)
                .overlay(alignment: .bottom) { Rectangle().fill(on ? Brand.accent : Color.clear).frame(height: 2) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover.v = $0 }
        .animation(Motion.touch, value: hover.v)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
