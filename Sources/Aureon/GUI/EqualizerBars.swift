import SwiftUI
import AppKit
import QuartzCore

/// Three bars that bounce while the track plays and settle when paused. Core Animation moves them: redrawing them from SwiftUI laid out the whole
/// window thirty times a second.
struct EqualizerBars: NSViewRepresentable {
    let active: Bool
    let color: Color

    func makeNSView(context: Context) -> EqualizerBarsView { EqualizerBarsView(frame: .zero) }
    func updateNSView(_ v: EqualizerBarsView, context: Context) { v.show(active: active, color: NSColor(color).cgColor) }
}

final class EqualizerBarsView: NSView {
    private static let rest: CGFloat = 0.25
    /// Snapshots and tests need the same picture every time.
    private static let still = HWPanel.snapshot || ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil

    private let bars = (0..<3).map { _ in CALayer() }
    private var active = false
    private var seen: NSObjectProtocol?
    private var motion: NSObjectProtocol?
    private var laidOut = CGSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for b in bars { b.anchorPoint = .zero; layer?.addSublayer(b) }
    }
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func show(active: Bool, color: CGColor) {
        self.active = active
        quietly { for b in bars { b.backgroundColor = color } }
        apply()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard newSize != laidOut else { return }
        laidOut = newSize
        // the keyframes are heights in points, so a new size needs new ones
        for b in bars { b.removeAllAnimations() }
        apply()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let seen { NotificationCenter.default.removeObserver(seen) }
        if let motion { NSWorkspace.shared.notificationCenter.removeObserver(motion) }
        seen = nil; motion = nil
        guard let window else { return }
        seen = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.apply() } }
        motion = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.apply() } }
        apply()
    }

    private func apply() {
        let size = bounds.size, w = size.width / 5
        let move = active && !Self.still && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && window?.occlusionState.contains(.visible) == true
        quietly {
            for (i, b) in bars.enumerated() {
                b.frame = CGRect(x: CGFloat(i) * w * 2, y: 0, width: w, height: size.height * Self.rest)
                b.cornerRadius = min(Metrics.radius(1.5), w / 2)
            }
        }
        for (i, b) in bars.enumerated() {
            if !move || size.height <= 0 { b.removeAllAnimations() }
            else if b.animation(forKey: "level") == nil {
                // one hump of 0.35 + 0.65 |sin|, which then repeats
                let a = CAKeyframeAnimation(keyPath: "bounds.size.height")
                a.values = (0...24).map { size.height * CGFloat(0.35 + 0.65 * abs(sin(Double($0) / 24 * .pi + Double(i)))) }
                a.duration = .pi / (2.3 + Double(i) * 0.9)
                a.repeatCount = .infinity
                b.add(a, forKey: "level")
            }
        }
    }

    private func quietly(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
