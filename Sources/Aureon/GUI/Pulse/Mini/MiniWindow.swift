import SwiftUI
import AppKit

// The windows of the mini player: a floating panel for the bar, the strip and the cards, and an item in the menu bar that opens a popover. Both read the
// same settings (`look.mini`) and change at once when they are changed. Nothing is created until it is asked for, and everything is closed and released
// when it is put away.

/// The floating panel. It can become key (so its controls answer) without making the app active, and it is dragged by its background.
final class MiniPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// When the countdown of the popover runs, and whether it waits. Pure, so the rule is testable.
enum PopoverCountdown {
    enum Action: Equatable { case close, wait(TimeInterval), none }
    /// What to do when `elapsed` seconds have passed since it opened: nothing when it never closes by itself; wait while the pointer is over it (if asked
    /// to); close once the time is up.
    static func action(autoClose seconds: Int, elapsed: TimeInterval, pointerInside: Bool, keepWhileOver: Bool) -> Action {
        guard seconds > 0 else { return .none }
        if elapsed < Double(seconds) { return .wait(Double(seconds) - elapsed) }
        return pointerInside && keepWhileOver ? .wait(1) : .close
    }
}

@MainActor
final class MiniPlayerController: NSObject, NSWindowDelegate, NSPopoverDelegate {
    private weak var model: PlayerModel?
    private var panel: MiniPanel?
    private var shownLayout: MiniLayout?
    /// The Aureon window while it is put away behind a floating mini player.
    private weak var hiddenMain: NSWindow?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var titleTimer: Timer?
    private var countdown: Timer?
    private var openedAt = Date()
    fileprivate var pointerInside = false
    private let defaults = UserDefaults.standard

    init(model: PlayerModel) { self.model = model; super.init() }

    private var settings: MiniSettings { model?.look.mini ?? MiniSettings() }
    var isFloatingOpen: Bool { panel?.isVisible == true }
    /// The open window (for tests).
    var floatingWindow: NSWindow? { panel }
    /// What the open window looks like (for tests): its frame, level, opacity and whether it follows to other desktops.
    var floatingState: (frame: NSRect, level: NSWindow.Level, alpha: CGFloat, onEveryDesktop: Bool)? {
        panel.map { ($0.frame, $0.level, $0.alphaValue, $0.collectionBehavior.contains(.canJoinAllSpaces)) }
    }
    var isPopoverOpen: Bool { popover?.isShown == true }
    /// Whether the app must stay open although it has no window of its own on screen: the mini player (or its popover) is showing, or the Aureon window is put away for it.
    var keepsAppAlive: Bool { isFloatingOpen || isPopoverOpen || hiddenMain != nil }
    private var snapshot: Bool { ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil || ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil }

    // MARK: entry points

    /// The mini player button: opens the chosen layout, or puts it away when it is open.
    func toggle() {
        if settings.layout == .popover { togglePopover(); return }
        if isFloatingOpen { closeFloating() } else { showFloating() }
    }

    /// Called when the settings change: a window is resized, re-levelled and re-dressed; the menu bar item appears, changes or goes.
    func settingsChanged() {
        if let panel, isFloatingOpen {
            if settings.layout.isWindow { place(panel, for: settings.layout) } else { closeFloating() }
        }
        syncStatusItem()
    }

    /// At launch: the menu bar item, if it is switched on.
    func start() { guard !snapshot else { return }; syncStatusItem() }

    func shutDown() { closeFloating(); closePopover(); removeStatusItem() }

    // MARK: the floating window

    func showFloating() {
        guard let model, settings.layout.isWindow else { togglePopover(); return }
        let layout = settings.layout
        let p = panel ?? makePanel()
        panel = p
        let host = NSHostingView(rootView: root(model, layout: layout))
        host.frame = NSRect(origin: .zero, size: layout.size)
        host.autoresizingMask = [.width, .height]
        p.contentView = host
        place(p, for: layout, firstTime: true)
        p.orderFrontRegardless()
        p.makeKey()
        if settings.hideMainWindow { hideMain() }
    }

    /// Puts the mini player away and brings the Aureon window back (when it was put away for it).
    func closeFloating() {
        guard let p = panel else { return }
        saveOrigin(p)
        p.orderOut(nil); p.contentView = nil
        panel = nil; shownLayout = nil
        restoreMain()
        CloseHides.shared.bringBack()          // it may have been closed while the mini player was open
    }

    /// After a drag: the window is brought back onto a screen if it was let go mostly outside every one.
    private func keepOnScreen() {
        guard let p = panel else { return }
        if let o = MiniSettings.onScreen(origin: p.frame.origin, size: p.frame.size, screens: NSScreen.screens.map(\.visibleFrame)) { p.setFrameOrigin(o) }
        saveOrigin(p)
    }

    /// For tests: stands in for the app's own window.
    var mainWindowProvider: (() -> NSWindow?)?

    /// The window of the app itself (not the mini player, not the launch animation); a visible one is preferred.
    private func mainWindow() -> NSWindow? {
        if let provider = mainWindowProvider { return provider() }
        let all = NSApp.windows.filter { $0.canBecomeMain && !($0 is MiniPanel) && !($0 is SplashWindow) }
        return all.first { $0.isVisible } ?? all.first
    }

    private func hideMain() {
        // a window already put away is left alone, or another window of ours would be taken for it
        guard mainWindowProvider != nil || !snapshot, !CloseHides.shared.isAway, let w = mainWindow(), w.isVisible, !w.styleMask.contains(.fullScreen) else { return }
        hiddenMain = w
        hiddenFrame = w.frame
        w.orderOut(nil)
    }

    /// The window comes back exactly where it was.
    private func restoreMain() {
        guard let w = hiddenMain else { return }
        hiddenMain = nil
        if let f = hiddenFrame, w.frame != f { w.setFrame(f, display: false) }
        hiddenFrame = nil
        w.makeKeyAndOrderFront(nil)
        if mainWindowProvider == nil { NSApp.activate(ignoringOtherApps: true) }
    }

    /// Whether the Aureon window is put away behind the mini player (for tests).
    var mainIsHidden: Bool { hiddenMain != nil }
    private var hiddenFrame: NSRect?

    /// The Dock icon (or the app switcher) was used while a mini player is open: the full app comes back and the mini player goes.
    func appReopened() { if isFloatingOpen { closeFloating() } }

    private func makePanel() -> MiniPanel {
        let p = MiniPanel(contentRect: NSRect(origin: .zero, size: CGSize(width: 520, height: 96)), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.delegate = self
        return p
    }

    private func root(_ model: PlayerModel, layout: MiniLayout) -> AnyView {
        var actions = MiniActions()
        actions.interactive = true
        // Closing releases the very view whose button was just pressed, so it is done after that button's action has returned.
        actions.close = { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.closeFloating() } } }
        actions.togglePin = { [weak self] in guard let self, let m = self.model else { return }; m.look.mini.alwaysOnTop.toggle() }
        actions.openApp = { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.openApp() } } }
        actions.isPinned = settings.alwaysOnTop
        actions.move = { [weak self] d in
            guard let p = self?.panel else { return }
            p.setFrameOrigin(NSPoint(x: p.frame.origin.x + d.width, y: p.frame.origin.y - d.height))
        }
        actions.settle = { [weak self] in self?.keepOnScreen() }
        return AnyView(MiniLayoutView(layout: layout).environment(\.miniActions, actions).miniEnvironment(model))
    }

    /// Size, level, opacity, desktops and place for the layout; the content is replaced when the layout changed.
    private func place(_ p: MiniPanel, for layout: MiniLayout, firstTime: Bool = false) {
        let s = settings
        if shownLayout != layout, let model, !firstTime { p.contentView = NSHostingView(rootView: root(model, layout: layout)) }
        else if let model, !firstTime { (p.contentView as? NSHostingView<AnyView>)?.rootView = root(model, layout: layout) }
        let size = layout.size
        let old = p.frame
        var origin = old.origin
        if firstTime || shownLayout == nil { origin = restoredOrigin(size: size, layout: layout) }
        else { origin.y += old.height - size.height }                          // grows and shrinks from the top edge
        p.setFrame(NSRect(origin: origin, size: size), display: true, animate: false)
        p.level = s.alwaysOnTop ? .floating : .normal
        p.alphaValue = CGFloat(s.clampedOpacity)
        p.collectionBehavior = s.onEveryDesktop ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.fullScreenAuxiliary]
        shownLayout = layout
    }

    /// The place is remembered for each display, by the display's own identity (the window is brought back to where it was on the display the Aureon window is on).
    private func displayKey(for window: NSWindow?) -> String {
        guard let s = window?.screen ?? mainWindow()?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return "none" }
        return WindowMemoryController.displayKey(s)
    }

    private func restoredOrigin(size: CGSize, layout: MiniLayout) -> CGPoint {
        let screens = NSScreen.screens.map(\.visibleFrame)
        let fallback = MiniSettings.defaultOrigin(size: size, in: (mainWindow()?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900))
        guard settings.rememberPosition else { return fallback }
        let table = defaults.dictionary(forKey: Self.placesKey) as? [String: [Double]] ?? [:]
        // a place saved by an earlier build (one place for every display) is used until the window is moved
        let legacy: [Double]? = (defaults.array(forKey: "aureon.mini.origin") as? [Double]).flatMap { $0.count == 2 ? [$0[0], $0[1], defaults.double(forKey: "aureon.mini.height")] : nil }
        guard let a = table[displayKey(for: nil)] ?? legacy, a.count == 3 else { return fallback }
        var o = CGPoint(x: a[0], y: a[1] + (a[2] - size.height))
        o = MiniSettings.onScreen(origin: o, size: size, screens: screens) ?? o
        return o
    }

    static let placesKey = "aureon.mini.places"
    /// Tests may write the place (it is otherwise not written while testing or taking snapshots).
    var persistsInTests = false

    private func saveOrigin(_ p: NSWindow) {
        guard settings.rememberPosition, !snapshot || persistsInTests else { return }
        var table = defaults.dictionary(forKey: Self.placesKey) as? [String: [Double]] ?? [:]
        table[displayKey(for: p)] = [Double(p.frame.origin.x), Double(p.frame.origin.y), Double(p.frame.height)]
        defaults.set(table, forKey: Self.placesKey)
    }

    func windowDidMove(_ notification: Notification) { if let w = notification.object as? NSWindow, w === panel { saveOrigin(w) } }

    /// "Open Aureon" and the expand button: the full app comes back, on the page it was on, and the mini player goes (one at a time).
    func openApp() {
        closePopover()
        if isFloatingOpen { closeFloating() }
        if mainWindowProvider == nil { NSApp.activate(ignoringOtherApps: true) }
        CloseHides.shared.bringBack()          // by itself: with a booklet or editor open, `mainWindow()` would pick that one
        if let w = mainWindow(), !w.isVisible { w.makeKeyAndOrderFront(nil) }
    }

    // MARK: the menu bar item and its popover

    private func syncStatusItem() {
        let wants = settings.menuBar.show || settings.layout == .popover       // the popover layout lives under the item, so it needs one
        guard wants, !snapshot else { removeStatusItem(); return }
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            statusItem = item
            if let b = item.button {
                b.target = self; b.action = #selector(statusClicked(_:))
                b.sendAction(on: [.leftMouseUp])
                b.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
                b.setAccessibilityLabel("Aureon")
            }
        }
        updateStatusLook()
        titleTimer?.invalidate()
        if settings.menuBar.shows != .logo { titleTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updateStatusLook() } } }
    }

    private func removeStatusItem() {
        titleTimer?.invalidate(); titleTimer = nil
        closePopover()
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
        statusItem = nil
    }

    /// The logo (a small template drawing of the mark) and/or the title of the song, as the settings say.
    private func updateStatusLook() {
        guard let b = statusItem?.button else { return }
        let s = settings.menuBar
        b.image = s.shows == .title ? nil : Self.logo
        b.imagePosition = s.shows == .logoTitle ? .imageLeft : .imageOnly
        let title = model?.focusDisplay?.title ?? ""
        let shown = title.count > 28 ? String(title.prefix(27)) + "…" : title
        b.title = s.shows == .logo ? "" : (shown.isEmpty ? "Aureon" : " " + shown)
        if s.shows == .title { b.imagePosition = .noImage }
    }

    /// The mark drawn as a template image, so the system colours it for the menu bar.
    static let logo: NSImage = {
        let img = NSImage(size: NSSize(width: 20, height: 18), flipped: true) { r in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let m = CableMark.fitted(in: r)
            ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.setLineWidth(m.width)
            ctx.addPath(m.cable); ctx.strokePath()
            ctx.addPath(m.grip); ctx.addPath(m.pin); ctx.fillPath()
            return true
        }
        img.isTemplate = true
        return img
    }()

    @objc private func statusClicked(_ sender: Any?) { togglePopover() }

    @objc func mouseEntered(with event: NSEvent) { if settings.menuBar.openOn == .hover, !isPopoverOpen { showPopover() } }

    func togglePopover() { if isPopoverOpen { closePopover() } else { showPopover() } }

    func showPopover() {
        guard let model, !snapshot else { return }
        if statusItem == nil { syncStatusItem() }
        guard let button = statusItem?.button else { return }
        let pop = NSPopover()
        pop.behavior = settings.menuBar.closeOnOutsideClick ? .transient : .applicationDefined
        pop.animates = true
        pop.delegate = self
        var actions = MiniActions(); actions.openApp = { [weak self] in self?.openApp() }
        let view = MiniPopoverView().environment(\.miniActions, actions).onHover { [weak self] inside in self?.pointerInside = inside }.miniEnvironment(model)
        pop.contentViewController = NSHostingController(rootView: view)
        pop.contentSize = MiniLayout.popover.size
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover = pop
        openedAt = Date(); pointerInside = false
        scheduleCountdown(after: Double(settings.menuBar.autoCloseSeconds))
    }

    func closePopover() {
        countdown?.invalidate(); countdown = nil
        let wasOpen = popover?.isShown == true
        popover?.close(); popover = nil
        if wasOpen, !settings.keepFloating { closeFloating() }
    }

    func popoverDidClose(_ notification: Notification) {
        countdown?.invalidate(); countdown = nil
        popover = nil
        if !settings.keepFloating { closeFloating() }
    }

    private func scheduleCountdown(after delay: TimeInterval) {
        countdown?.invalidate()
        guard delay > 0 else { return }
        countdown = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.countdownFired() } }
    }

    private func countdownFired() {
        let s = settings.menuBar
        switch PopoverCountdown.action(autoClose: s.autoCloseSeconds, elapsed: Date().timeIntervalSince(openedAt), pointerInside: pointerInside, keepWhileOver: s.keepOpenWhileOver) {
        case .close: closePopover()
        case .wait(let t): scheduleCountdown(after: max(0.2, t))
        case .none: break
        }
    }
}
