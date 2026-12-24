import AppKit
import Combine
import Carbon.HIToolbox

// Shortcuts that work while another app is in front. Carbon's hot keys need no accessibility permission. None are set until the person records one.

enum HotkeyAction: String, CaseIterable, Identifiable, Codable {
    case playPause, next, previous, volumeUp, volumeDown, like, show
    var id: String { rawValue }
    var title: String {
        switch self {
        case .playPause: "Play or pause"
        case .next: "Next song"
        case .previous: "Previous song"
        case .volumeUp: "Volume up"
        case .volumeDown: "Volume down"
        case .like: "Like this song"
        case .show: "Show Aureon"
        }
    }
    /// The number the system hands back when the keys are pressed.
    var number: UInt32 { UInt32((Self.allCases.firstIndex(of: self) ?? 0) + 1) }
}

/// A key and its modifiers, in Carbon's numbers.
struct Hotkey: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var key: String

    static let allModifiers = UInt32(cmdKey | shiftKey | optionKey | controlKey)

    /// F1 … F20, which may be used alone.
    static let functionKeys: [UInt32: String] = [122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
                                                 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20"]
    static let namedKeys: [UInt32: String] = [49: "Space", 36: "Return", 48: "Tab", 76: "Enter", 123: "←", 124: "→", 125: "↓", 126: "↑",
                                              115: "Home", 119: "End", 116: "Page Up", 121: "Page Down"]

    /// A plain or shifted key would take typing away from every app, so ⌘, ⌥ or ⌃ is needed (function keys aside).
    var isUsable: Bool {
        if keyCode >= 128 || modifiers & ~Self.allModifiers != 0 || key.isEmpty || key.count > 12 { return false }
        if Self.functionKeys[keyCode] != nil { return true }
        return modifiers & UInt32(cmdKey | optionKey | controlKey) != 0
    }

    var label: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + key
    }

    func sameKeys(as other: Hotkey) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }

    /// The other action that already has these keys.
    static func owner(of key: Hotkey, besides action: HotkeyAction, in all: [HotkeyAction: Hotkey]) -> HotkeyAction? {
        HotkeyAction.allCases.first { $0 != action && all[$0]?.sameKeys(as: key) == true }
    }

    /// Saved shortcuts, leaving out anything that is not one.
    static func decode(_ data: Data?) -> [HotkeyAction: Hotkey] {
        guard let data, data.count < 10_000, let raw = try? JSONDecoder().decode([String: Hotkey].self, from: data) else { return [:] }
        var out: [HotkeyAction: Hotkey] = [:]
        for (name, key) in raw { if let a = HotkeyAction(rawValue: name), key.isUsable { out[a] = key } }
        return out
    }

    static func encode(_ keys: [HotkeyAction: Hotkey]) -> Data? {
        try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: keys.map { ($0.key.rawValue, $0.value) }))
    }
}

private let hotkeySignature: OSType = 0x4155_524E      // "AURN"

/// The system's callback. It carries no state: it reads which key it was and hands that to the main actor.
private func hotkeyPressed(_ next: EventHandlerCallRef?, _ event: EventRef?, _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard err == noErr, id.signature == hotkeySignature else { return OSStatus(eventNotHandledErr) }
    let number = id.id
    DispatchQueue.main.async { MainActor.assumeIsolated { GlobalHotkeys.shared.fire(number) } }
    return noErr
}

@MainActor
final class GlobalHotkeys: ObservableObject {
    static let shared = GlobalHotkeys()

    @Published private(set) var keys: [HotkeyAction: Hotkey] = [:]
    /// Shortcuts the system would not register.
    @Published private(set) var refused: Set<HotkeyAction> = []
    /// The action whose shortcut is being recorded.
    @Published private(set) var recording: HotkeyAction?
    @Published private(set) var message: String?

    private var references: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var monitor: Any?
    private var started = false
    private static let store = "aureon.hotkeys"

    private init() { keys = Hotkey.decode(UserDefaults.standard.data(forKey: Self.store)) }

    func start() {
        guard !started else { return }
        started = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotkeyPressed, 1, &spec, nil, &handler)
        register()
    }

    private func unregister() {
        for r in references { UnregisterEventHotKey(r) }
        references = []
    }

    private func register() {
        unregister()
        guard started, recording == nil else { return }
        var failed: Set<HotkeyAction> = []
        for action in HotkeyAction.allCases {
            guard let key = keys[action] else { continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: hotkeySignature, id: action.number)
            let err = RegisterEventHotKey(key.keyCode, key.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if err == noErr, let ref { references.append(ref) } else { failed.insert(action) }
        }
        refused = failed
    }

    private func save() {
        let env = ProcessInfo.processInfo.environment
        guard env["AUREON_SNAPSHOT"] == nil, env["AUREON_TESTING"] == nil else { return }
        UserDefaults.standard.set(Hotkey.encode(keys), forKey: Self.store)
    }

    func clear(_ action: HotkeyAction) {
        stopRecording()
        keys[action] = nil; refused.remove(action); message = nil
        save(); register()
    }

    /// The next key pressed in Aureon's window becomes the shortcut. Escape cancels, Delete clears.
    func record(_ action: HotkeyAction) {
        stopRecording()
        recording = action; message = nil
        unregister()                    // so that keys already in use can be pressed here
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let code = UInt32(e.keyCode), flags = e.modifierFlags, text = e.charactersIgnoringModifiers ?? ""
            MainActor.assumeIsolated { self?.take(code: code, flags: flags, text: text) }
            return nil
        }
    }

    func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording != nil else { return }
        recording = nil
        register()
    }

    private func take(code: UInt32, flags: NSEvent.ModifierFlags, text: String) {
        guard let action = recording else { return }
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if mods == 0, code == 53 { stopRecording(); return }
        if mods == 0, code == 51 || code == 117 { clear(action); return }
        let name = Hotkey.functionKeys[code] ?? Hotkey.namedKeys[code] ?? text.uppercased()
        let key = Hotkey(keyCode: code, modifiers: mods, key: name)
        guard key.isUsable else { message = "Hold ⌘, ⌥ or ⌃ with the key."; return }
        if let other = Hotkey.owner(of: key, besides: action, in: keys) { message = "\(key.label) is already used for \(other.title)."; return }
        keys[action] = key; message = nil
        save()
        stopRecording()
    }

    func fire(_ number: UInt32) {
        guard let action = HotkeyAction.allCases.first(where: { $0.number == number }) else { return }
        switch action {
        case .playPause: SystemActions.toggle()
        case .next: SystemActions.next()
        case .previous: SystemActions.previous()
        case .volumeUp: step(0.0625)
        case .volumeDown: step(-0.0625)
        case .like:
            if let m = AppDelegate.model, let item = m.current, !item.isStream { m.collections.toggleLike(path: item.path) }
        case .show:
            NSApp.activate(ignoringOtherApps: true)
            AppDelegate.model?.mini.openApp()
        }
    }

    /// Steps from the device's real level (it may have been changed outside Aureon); `setVolume` holds it within the volume limit.
    private func step(_ by: Float) {
        guard let m = AppDelegate.model, m.hasVolume else { return }
        let now = OutputDevice(id: m.deviceID == 0 ? nil : m.deviceID)?.readVolume() ?? m.volume
        m.setVolume(now + by)
    }
}
