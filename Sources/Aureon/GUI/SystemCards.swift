import SwiftUI

// Settings cards for the global shortcuts and the update check.

struct SystemSettingsCards: View {
    var body: some View {
        VStack(spacing: 16) {
            HotkeysCard()
            UpdatesCard()
        }
    }
}

struct HotkeysCard: View {
    @ObservedObject var hotkeys = GlobalHotkeys.shared

    var body: some View {
        Card(title: "Global shortcuts", subtitle: "Work while another app is in front. None are set until you record one") {
            ForEach(HotkeyAction.allCases) { row($0) }
            if let msg = hotkeys.message { Note(text: msg, color: Brand.caution) }
            Note(text: "Press Record, then the keys. Escape cancels and Delete clears. Volume stays within your volume limit.", color: Brand.inkSecondary)
        }
        .onDisappear { hotkeys.stopRecording() }
    }

    private func row(_ action: HotkeyAction) -> some View {
        let key = hotkeys.keys[action]
        let recording = hotkeys.recording == action
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(action.title).frame(width: 130, alignment: .leading)
                Text(recording ? "Press keys…" : (key?.label ?? "Not set"))
                    .foregroundStyle(key == nil || recording ? Brand.inkSecondary : Brand.ink)
                Spacer(minLength: 8)
                Button(recording ? "Cancel" : "Record") { if recording { hotkeys.stopRecording() } else { hotkeys.record(action) } }
                    .accessibilityLabel(recording ? "Cancel recording" : "Record a shortcut for \(action.title)")
                Button("Clear") { hotkeys.clear(action) }.disabled(key == nil).accessibilityLabel("Clear the shortcut for \(action.title)")
            }
            if hotkeys.refused.contains(action) { Note(text: "macOS would not register this one. Another app may be using it.", color: Brand.caution) }
        }
        .buttonStyle(.rule)
    }
}

struct UpdatesCard: View {
    @ObservedObject var updates = UpdateChecker.shared

    var body: some View {
        Card(title: "Updates", subtitle: "Asks GitHub for the latest release when Aureon opens, and once a day while it stays open. Nothing is downloaded or installed") {
            Toggle("Check for new versions", isOn: $updates.enabled)
            HStack(spacing: 8) {
                Button("Check now") { updates.check() }.disabled(updates.checking)
                if let v = updates.current { Text("This is version \(v)").foregroundStyle(Brand.inkSecondary) }
            }
            .buttonStyle(.rule)
            if let release = updates.newer {
                found(release)
            } else if let msg = updates.message {
                Note(text: msg, color: Brand.inkSecondary)
            }
        }
    }

    private func found(_ release: ReleaseInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text("Version \(release.version) is available").font(Typo.sans(14, .medium))
            if !release.notes.isEmpty {
                ScrollView { Text(verbatim: release.notes).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 180)
            }
            Button("Open the release page") { updates.openReleasePage() }.buttonStyle(.solid)
        }
    }
}
