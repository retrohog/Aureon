import SwiftUI
import AppKit
import Combine
import CoreGraphics
import IOKit
import IOKit.pwr_mgt

// The full-screen window: opening and closing it, the bar, keeping the display awake, and starting by itself.

private final class FullScreenWindow: NSWindow {
    var keys: (NSEvent) -> Bool = { _ in false }
    var escape: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // AppKit otherwise pushes a window down below the menu bar
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    // only what a focused button has not used arrives here
    override func keyDown(with event: NSEvent) { if !keys(event) { super.keyDown(with: event) } }
    override func cancelOperation(_ sender: Any?) { escape() }
}

@MainActor
final class FullScreenController: ObservableObject {
    static let shared = FullScreenController()

    private static let quiet = ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil || ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil

    enum Reason { case user, input, inactive, system }

    @Published private(set) var isOpen = false
    @Published private(set) var barVisible = false
    @Published var look = FullScreenLook.lights
    private(set) weak var model: PlayerModel?

    private var window: FullScreenWindow?
    private var auto = false
    private var monitor: Any?
    private var watching: Set<AnyCancellable> = []
    private var whileOpen: Set<AnyCancellable> = []
    private var savedOptions: NSApplication.PresentationOptions?
    private var previousApp: NSRunningApplication?
    private weak var previousWindow: NSWindow?
    private var openedPointer = CGPoint.zero
    private var openedAt = 0.0, closedAt: Double?
    private var activity: NSObjectProtocol?
    private var idleTimer: Timer?, barTimer: Timer?, pauseTimer: Timer?, watchTimer: Timer?
    private var barHovered = false, barFocused = false, lastMove = 0.0
    /// Tab was pressed while the bar is up. Until then a button may hold the focus unasked, and must not take the keys or keep the bar.
    private var tabbed = false
    private var song: UUID?

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var playing: Bool { model.map { $0.isActive && $0.status.state == .playing } ?? false }
    private var minutes: Int { FullScreenPrefs.idle(UserDefaults.standard.object(forKey: FullScreenPrefs.idleKey)) }

    func start(_ model: PlayerModel) {
        guard self.model !== model, !Self.quiet else { return }
        self.model = model
        watching = []
        // the model announces a change before making it, so it is read on the next turn of the main queue
        model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }.store(in: &watching)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }.store(in: &watching)
        sync()
    }

    private func sync() {
        // the idle check runs only while it could open something
        let wanted = window == nil && playing && minutes > 0
        if !wanted { idleTimer?.invalidate(); idleTimer = nil }
        else if idleTimer == nil { idleTimer = timer(10, repeats: true) { $0.checkIdle() } }
        guard window != nil, let m = model else { return }
        keepAwake()
        let id = m.focusItem?.id
        if id != song {
            if song != nil, FullScreenPrefs.rotate(UserDefaults.standard.object(forKey: FullScreenPrefs.rotateKey)) { look = FullScreenRules.next(after: look) }
            song = id
        }
    }

    private func timer(_ seconds: Double, repeats: Bool = false, _ action: @escaping @MainActor (FullScreenController) -> Void) -> Timer {
        let t = Timer(timeInterval: seconds, repeats: repeats) { [weak self] _ in MainActor.assumeIsolated { if let self { action(self) } } }
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    // MARK: opening and closing

    func toggle() { if window == nil { open() } else { close(.user) } }

    /// The look picked in the bar is remembered.
    func pick(_ l: FullScreenLook) {
        look = l
        UserDefaults.standard.set(l.rawValue, forKey: FullScreenPrefs.lookKey)
    }

    func open(auto byItself: Bool = false) {
        guard !Self.quiet, window == nil, let model else { return }
        let main = NSApp.mainWindow ?? NSApp.windows.first { $0.canBecomeMain && $0.isVisible }
        let pointer = NSEvent.mouseLocation
        guard let screen = main?.screen ?? NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        auto = byItself
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        previousWindow = NSApp.keyWindow
        openedPointer = pointer; openedAt = now
        look = FullScreenPrefs.look(UserDefaults.standard.object(forKey: FullScreenPrefs.lookKey))
        song = model.focusItem?.id

        let w = FullScreenWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.backgroundColor = .black
        w.appearance = NSAppearance(named: .darkAqua)
        w.animationBehavior = .none
        w.acceptsMouseMovedEvents = true
        w.keys = { [weak self] e in self?.key(e) ?? false }
        w.escape = { [weak self] in self?.close(.user) }
        let host = NSHostingView(rootView: AnyView(FullScreenView(controller: self)
            .environmentObject(model).environmentObject(model.progress).environmentObject(model.albumArt)))
        host.sizingOptions = []
        w.contentView = host
        w.setFrame(screen.frame, display: true)
        window = w
        isOpen = true
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()

        // a window in native full screen has its own options, and the two must not be mixed; the level covers the menu bar anyway
        if !NSApp.presentationOptions.contains(.fullScreen), !NSApp.windows.contains(where: { $0.styleMask.contains(.fullScreen) }) {
            savedOptions = NSApp.presentationOptions
            NSApp.presentationOptions = [.hideMenuBar, .hideDock]
        }

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]) { [weak self] e in
            MainActor.assumeIsolated { self?.swallows(e) ?? false } ? nil : e
        }
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.close(.inactive) } }.store(in: &whileOpen)
        // hiding the Dock can announce a change of its own, so only the screens themselves count
        let frames = NSScreen.screens.map(\.frame)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { if NSScreen.screens.map(\.frame) != frames { self?.close(.system) } } }.store(in: &whileOpen)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.close(.system) } }.store(in: &whileOpen)

        model.fullScreenOpen = true
        activity = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Full screen look")
        keepAwake()
        if auto {
            barVisible = false
            NSCursor.setHiddenUntilMouseMoves(true)
            // while another app still has the keyboard, its events do not come here
            watchTimer = timer(0.25, repeats: true) { $0.watch() }
        } else {
            wake()
        }
        sync()
    }

    func close(_ reason: Reason = .user) {
        guard let w = window else { return }
        window = nil
        [barTimer, pauseTimer, watchTimer].forEach { $0?.invalidate() }
        barTimer = nil; pauseTimer = nil; watchTimer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        whileOpen = []
        w.orderOut(nil); w.contentView = nil
        if let savedOptions { NSApp.presentationOptions = savedOptions }
        savedOptions = nil
        endActivity()
        NSCursor.setHiddenUntilMouseMoves(false)
        barVisible = false; barHovered = false; barFocused = false; tabbed = false
        isOpen = false
        closedAt = now
        model?.fullScreenOpen = false
        if reason != .inactive && reason != .system && NSApp.isActive {
            if auto, let app = previousApp {
                if #available(macOS 14, *) { NSApp.yieldActivation(to: app) }
                app.activate(options: [])
            } else if let p = previousWindow, p.isVisible {
                p.makeKeyAndOrderFront(nil)
            }
        }
        previousApp = nil
        sync()
    }

    // MARK: input

    /// Pointer and key events before anything else sees them; true when the event is used up.
    private func swallows(_ e: NSEvent) -> Bool {
        guard window != nil else { return false }
        if auto {
            if e.type == .mouseMoved, !FullScreenRules.moved(from: openedPointer, to: NSEvent.mouseLocation) { return true }
            close(.input)
            return true
        }
        if e.type != .keyDown { wake(); return false }
        if e.keyCode == 48 { tabbed = true; wake() }          // Tab brings the bar up to be walked through
        return !tabbed && key(e)
    }

    private func key(_ e: NSEvent) -> Bool {
        guard let m = model, e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch e.keyCode {
        case 53: close(.user); return true
        case 49: if !e.isARepeat { m.togglePlay() }
        case 123: m.player.send(.previous)
        case 124: m.player.send(.next)
        case 125: pick(FullScreenRules.next(after: look))
        case 126: pick(FullScreenRules.next(after: look, by: -1))
        default:
            guard let n = e.characters.flatMap({ Int($0) }), (1...FullScreenLook.allCases.count).contains(n) else { return false }
            pick(FullScreenLook.allCases[n - 1])
        }
        wake()
        return true
    }

    private func watch() {
        guard auto, !NSApp.isActive else { return }
        let elapsed = now - openedAt - 0.2
        let pressed = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .flagsChanged]
            .contains { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < elapsed }
        if pressed || FullScreenRules.moved(from: openedPointer, to: NSEvent.mouseLocation) { close(.input) }
    }

    // MARK: the bar

    func wake() {
        lastMove = now
        if !barVisible { barVisible = true }
        if barTimer == nil { barTimer = timer(FullScreenRules.barTime) { $0.barDue() } }
    }

    func barHover(_ inside: Bool) { barHovered = inside; wake() }
    func barFocus(_ on: Bool) { barFocused = on; wake() }

    private func barDue() {
        barTimer = nil
        guard window != nil else { return }
        if FullScreenRules.barShows(now: now, lastMove: lastMove, hovering: barHovered, focused: barFocused && tabbed) {
            let left = max(0.5, lastMove + FullScreenRules.barTime - now)
            barTimer = timer(left) { $0.barDue() }
        } else {
            barVisible = false; tabbed = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    // MARK: the display

    private func keepAwake() {
        if playing {
            pauseTimer?.invalidate(); pauseTimer = nil
            if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Full screen look") }
        } else if pauseTimer == nil, activity != nil {
            pauseTimer = timer(FullScreenRules.restAfter) { $0.endActivity() }
        }
    }

    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    // MARK: starting by itself

    private func checkIdle() {
        guard window == nil, let m = model, let anyInput = CGEventType(rawValue: ~0) else { return }
        var state = FullScreenIdle()
        state.minutes = minutes
        state.idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        state.sinceClosed = closedAt.map { now - $0 } ?? .infinity
        state.playing = playing
        state.dj = m.djMode
        let page = AddonNav.shared.page
        state.needsInput = KaraokeBackup.shared.on || page == .karaoke || page == .playlistImport || m.tab == .abx || m.tab == .lab || NSApp.modalWindow != nil
        guard state.mayStart else { return }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        state.locked = session?["CGSSessionScreenIsLocked"] as? Bool == true || session?["kCGSSessionOnConsoleKey"] as? Bool == false
        state.displayHeld = Self.displayHeld()
        if state.mayStart { open(auto: true) }
    }

    /// Whether another process keeps the display awake. When that cannot be read, it is taken to be so.
    private static func displayHeld() -> Bool {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let all = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return true }
        var held: [(pid: Int, type: String, level: Int)] = []
        for (pid, list) in all {
            for a in list { held.append((pid.intValue, a["AssertType"] as? String ?? "", (a["AssertLevel"] as? NSNumber)?.intValue ?? 0)) }
        }
        return FullScreenRules.othersKeepDisplayAwake(held, own: Int(ProcessInfo.processInfo.processIdentifier))
    }
}
