import SwiftUI
import AppKit

/// Makes the window look like part of the app instead of a title bar: no title, content under the bar, and the three window buttons moved into
/// the top bar (centred in a 56-point band, matching `PulseTopBar`).
struct WindowChrome: NSViewRepresentable {
    static let band: CGFloat = Metrics.topBarHeight

    func makeNSView(context: Context) -> NSView { ChromeView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class ChromeView: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver); observers = []
            guard let w = window else { return }
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.styleMask.insert(.fullSizeContentView)
            // Not movable by its background: SwiftUI wraps every AppKit control (sliders, pop-up menus, check boxes) in a container that counts as
            // background, so with this on, pressing on any of them started dragging the window instead of reaching the control. The title bar still drags.
            w.isMovableByWindowBackground = false
            layoutButtons()
            keepOnClose(w)
            for n in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didExitFullScreenNotification, NSWindow.didChangeScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.layoutButtons(); if n == NSWindow.didBecomeKeyNotification, let w = self?.window { self?.keepOnClose(w) } }
                })
            }
            DispatchQueue.main.async { [weak self] in self?.layoutButtons(); if let w = self?.window { self?.keepOnClose(w) } }
        }

        private func keepOnClose(_ w: NSWindow) {
            let env = ProcessInfo.processInfo.environment
            if env["AUREON_SNAPSHOT"] == nil, env["AUREON_TESTING"] == nil { CloseHides.shared.attach(w) }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        func layoutButtons() {
            guard let w = window, let close = w.standardWindowButton(.closeButton), let bar = close.superview, let container = bar.superview else { return }
            let band = WindowChrome.band
            // grow the title bar container to the band so the buttons can sit in its middle
            if abs(container.frame.height - band) > 0.5, let frame = container.superview {
                container.frame = NSRect(x: 0, y: frame.bounds.height - band, width: frame.bounds.width, height: band)
                bar.frame = container.bounds
            }
            var x: CGFloat = 20
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                guard let b = w.standardWindowButton(type) else { continue }
                b.setFrameOrigin(NSPoint(x: x, y: (bar.frame.height - b.frame.height) / 2))
                x += b.frame.width + 8
            }
        }
    }
}

/// The empty parts of the top bar act as a title bar: drag to move the window, double-click to fill the screen and again to go back.
struct TopBarHandle: NSViewRepresentable {
    enum DoubleClick { case fill, minimize, nothing }

    /// System Settings, Desktop & Dock: what a double-click on a title bar does.
    static func doubleClick(_ setting: String?) -> DoubleClick {
        switch setting { case "Minimize": .minimize; case "None": .nothing; default: .fill }
    }

    func makeNSView(context: Context) -> NSView { HandleView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class HandleView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2 else { window?.performDrag(with: event); return }
            switch TopBarHandle.doubleClick(UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")) {
            case .fill: window?.zoom(nil)
            case .minimize: window?.miniaturize(nil)
            case .nothing: break
            }
        }
    }
}

/// Makes the red button and Cmd-W put the window away instead of closing it, so that it comes back as it was and nothing starts twice.
/// It stands in front of SwiftUI's own window delegate and passes everything else on to it.
@MainActor
final class CloseHides: NSObject, NSWindowDelegate {
    static let shared = CloseHides()
    nonisolated(unsafe) private weak var original: NSWindowDelegate?
    private weak var window: NSWindow?
    private(set) var isAway = false
    private var leaving: NSObjectProtocol?

    func attach(_ w: NSWindow) {
        window = w
        isAway = false
        guard w.delegate !== self else { return }
        original = w.delegate
        w.delegate = self
    }

    nonisolated override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || original?.responds(to: selector) == true }
    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? { original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector) }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect { newFrame }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        putAway(sender)
        return false
    }

    private func putAway(_ w: NSWindow) {
        // a full-screen window that is only ordered out leaves an empty space behind
        guard !w.styleMask.contains(.fullScreen) else {
            guard leaving == nil else { return }
            leaving = NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: w, queue: .main) { [weak self] n in
                MainActor.assumeIsolated {
                    guard let self, let w = n.object as? NSWindow else { return }
                    if let o = self.leaving { NotificationCenter.default.removeObserver(o); self.leaving = nil }
                    self.putAway(w)
                }
            }
            w.toggleFullScreen(nil)
            return
        }
        WindowMemoryController.shared.saveNow()
        isAway = true
        w.orderOut(nil)
    }

    /// Shows the window again if it was put away; false when there was nothing to bring back.
    @discardableResult
    func bringBack() -> Bool {
        guard isAway, let w = window, !w.isVisible else { return false }
        isAway = false
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }
}
