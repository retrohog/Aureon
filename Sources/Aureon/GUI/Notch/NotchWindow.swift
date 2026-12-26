import SwiftUI
import AppKit
import Combine

// The window of the notch player. It exists only while there is something to show; hidden, there is no window and no timer.

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // AppKit otherwise pushes a window down below the menu bar
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// The player and its light share these.
    static func clear() -> NotchPanel {
        let p = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovable = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.appearance = NSAppearance(named: .darkAqua)
        return p
    }
}

/// The panel never becomes key, so the first click has to count.
private final class NotchHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Hover is tracked here because it has to work while another app is in front.
private final class NotchTrackingView: NSView {
    var pointer: (Bool) -> Void = { _ in }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { pointer(true) }
    override func mouseExited(with event: NSEvent) { pointer(false) }
}

@MainActor
final class NotchController: ObservableObject {
    static let shared = NotchController()
    static let key = "aureon.notch"

    private static let quiet = ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil || ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil

    /// On until the person switches it off.
    nonisolated static func isOn(_ stored: Any?) -> Bool { stored as? Bool ?? true }

    @Published var enabled = !NotchController.quiet && NotchController.isOn(UserDefaults.standard.object(forKey: NotchController.key)) {
        didSet {
            guard enabled != oldValue, !Self.quiet else { return }
            UserDefaults.standard.set(enabled, forKey: Self.key)
            apply()
        }
    }
    @Published private(set) var state = NotchState.hidden
    @Published private(set) var geometry = NotchGeometry()
    private(set) weak var model: PlayerModel?
    private var machine = NotchMachine()
    private var panel: NotchPanel?
    private var glow: NotchGlow?
    private var timer: Timer?
    private var watching: Set<AnyCancellable> = []
    private var lyricsKey = ""

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func start(_ model: PlayerModel) {
        guard self.model !== model else { return }           // the window's onAppear runs again each time it is reopened
        self.model = model
        apply()
    }

    private func apply() {
        watching = []; timer?.invalidate(); timer = nil
        machine = NotchMachine(); state = .hidden; lyricsKey = ""
        removePanel()
        guard enabled, let model, !Self.quiet else { return }
        geometry = Self.currentGeometry()
        // the model announces a change before making it, so it is read on the next turn of the main queue
        model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }.store(in: &watching)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.screensChanged() } }.store(in: &watching)
        NotchGlowSettings.shared.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.placeGlow(); self?.updateGlow() } }.store(in: &watching)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateGlow() } }.store(in: &watching)
        model.progress.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.glow?.follow() } }.store(in: &watching)
        sync()
    }

    private func sync() {
        guard let m = model else { return }
        let song = m.focusItem.map { "\($0.id)|\(m.status.live?.title ?? "")" }
        let playing = m.isActive && (m.status.state == .playing || m.status.state == .loading)
        machine.playback(song: song, playing: playing, at: now)
        refresh()
    }

    func click() { machine.click(at: now); refresh() }
    func close() { machine.close(at: now); refresh() }

    func openApp() {
        close()
        model?.mini.openApp()
    }

    private func pointer(_ inside: Bool) { machine.pointer(inside: inside, at: now); refresh() }

    private func fired() {
        if let panel {
            let inside = panel.frame.insetBy(dx: -1, dy: -1).contains(NSEvent.mouseLocation)
            // the window may have shrunk away from a resting pointer without an exit event
            if !inside && !machine.isOpen { machine.pointer(inside: false, at: now) }
            // a drag on the seek bar that strays outside must not close the player under it
            if !inside && machine.isLeaving && NSEvent.pressedMouseButtons != 0 { machine.pointer(inside: false, at: now) }
        }
        refresh()
    }

    private func refresh() {
        machine.update(at: now)
        if machine.state != state {
            state = machine.state
            place(animated: true)
        }
        if state == .open, let m = model {
            let key = "\(m.focusItem?.path ?? "")|\(m.lyricsDuration > 0)"
            if key != lyricsKey { lyricsKey = key; LyricsDriver.start(m) }
        } else { lyricsKey = "" }
        updateGlow()
        timer?.invalidate(); timer = nil
        if let at = machine.nextDeadline {
            let t = Timer(timeInterval: max(0, at - now) + 0.01, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.fired() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    // MARK: the panel

    /// The screen with the notch; with the lid closed or on a Mac without one, the screen with the menu bar.
    private static func currentGeometry() -> NotchGeometry {
        let screens = NSScreen.screens
        guard let s = screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? screens.first else { return NotchGeometry() }
        return NotchGeometry(screen: s.frame, safeTop: s.safeAreaInsets.top, leftWidth: s.auxiliaryTopLeftArea?.width, rightWidth: s.auxiliaryTopRightArea?.width,
                             menuBarHeight: s.frame.maxY - s.visibleFrame.maxY)
    }

    private func screensChanged() {
        geometry = Self.currentGeometry()
        place(animated: false)
    }

    private func place(animated: Bool) {
        guard state != .hidden, geometry.screen.width > 0 else { removePanel(); return }
        let frame = geometry.frame(state)
        guard let p = panel else {
            guard let p = makePanel() else { return }
            panel = p
            p.setFrame(frame, display: true)
            p.orderFrontRegardless()
            placeGlow()
            return
        }
        let light = NotchGeometry.glowFrame(around: frame)
        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            p.setFrame(frame, display: true)
            glow?.panel.setFrame(light, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.3
            c.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.61, 0.36, 1)
            p.animator().setFrame(frame, display: true)
            glow?.panel.animator().setFrame(light, display: true)
        }
    }

    /// The light is there only while the player is and the glow is on.
    private func placeGlow() {
        guard let panel, let model, NotchGlowSettings.shared.on else { glow?.remove(); glow = nil; return }
        guard glow == nil else { return }
        let g = NotchGlow(model: model)
        g.panel.setFrame(NotchGeometry.glowFrame(around: geometry.frame(state)), display: true)
        g.panel.order(.below, relativeTo: panel.windowNumber)
        glow = g
    }

    private func updateGlow() { glow?.update(open: state == .open) }

    private func makePanel() -> NotchPanel? {
        guard let model else { return nil }
        let p = NotchPanel.clear()
        let host = NotchHost(rootView: AnyView(NotchView(notch: self)
            .environmentObject(model).environmentObject(model.progress).environmentObject(model.collections).environmentObject(model.albumArt)))
        host.sizingOptions = []          // the window's size is set here, not by the contents
        host.autoresizingMask = [.width, .height]
        let tracking = NotchTrackingView()
        tracking.pointer = { [weak self] inside in self?.pointer(inside) }
        tracking.addSubview(host)
        p.contentView = tracking
        return p
    }

    private func removePanel() {
        glow?.remove(); glow = nil
        panel?.orderOut(nil); panel?.contentView = nil; panel = nil
    }
}

/// The switches on the Mini player page of Settings.
struct NotchCard: View {
    @ObservedObject private var notch = NotchController.shared
    @ObservedObject private var glow = NotchGlowSettings.shared
    var body: some View {
        Card(title: "Notch player", subtitle: "The song around the notch at the top of the screen. Without a notch it is a small pill in the menu bar") {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notch player").font(Typo.sans(14))
                    Text("Shows while music plays. Rest the pointer on it for the controls.").font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $notch.enabled).accessibilityLabel("Notch player").fixedSize()
            }
            if notch.enabled {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Glow").font(Typo.sans(14))
                        Text("Light along the notch in the colours of the cover.").font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: $glow.on).accessibilityLabel("Glow").fixedSize()
                }
                if glow.on {
                    choice("Style", SegmentedChoice(selection: $glow.style, items: NotchGlowStyle.allCases, label: { $0.title }))
                    choice("Strength", SegmentedChoice(selection: $glow.strength, items: NotchGlowStrength.allCases, label: { $0.title }))
                    choice("Colour", SegmentedChoice(selection: $glow.colour, items: NotchGlowColour.allCases, label: { $0.title }))
                }
            }
        }
    }

    private func choice<Control: View>(_ title: String, _ control: Control) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Typo.sans(13, .medium))
            control.frame(maxWidth: 360)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
