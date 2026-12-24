import SwiftUI

// The sleep timer's moon button on Now Playing, its card, and the dark layer over the window while it runs.

struct SleepTimerButton: View {
    var sizes = TransportMetrics.bar
    @ObservedObject var timer = SleepTimer.shared
    @StateObject private var open = Box(false)

    var body: some View {
        Button { open.v.toggle() } label: { Image(systemName: timer.isOn ? "moon.fill" : "moon") }
            .buttonStyle(PlayerIconStyle(sizes: sizes, on: timer.isOn || open.v))
            .help("Sleep timer").accessibilityLabel("Sleep timer").accessibilityValue(timer.isOn ? "on" : "off").layoutProbe("sleep")
            .windowPopover(isPresented: Binding(get: { open.v }, set: { open.v = $0 }), edge: .top) { SleepTimerCard() }
    }
}

/// A dark layer inside Aureon's window while the timer runs; clicks go through it. The display's own brightness is not touched.
struct SleepDimOverlay: View {
    @ObservedObject var timer = SleepTimer.shared

    var body: some View {
        Color.black.opacity(timer.isOn && timer.dim ? 0.55 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(.easeInOut(duration: 0.8), value: timer.isOn && timer.dim)
    }
}

struct SleepTimerCard: View {
    @EnvironmentObject var m: PlayerModel
    @ObservedObject var timer = SleepTimer.shared

    private static let choices: [(name: String, choice: SleepChoice)] = [
        ("15 min", .minutes(15)), ("30 min", .minutes(30)), ("45 min", .minutes(45)),
        ("1 hour", .minutes(60)), ("End of song", .endOfSong), ("End of album", .endOfAlbum)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            grid
            switches
            actions
        }
        .padding(18).frame(width: 340).foregroundStyle(Brand.ink).background(Brand.panel2)
    }

    private var head: String {
        guard let choice = timer.choice else { return "Sleep timer is off" }
        switch choice {
        case .minutes: return "Stops at " + (timer.deadline?.formatted(date: .omitted, time: .shortened) ?? "")
        case .endOfSong: return "Stops after this song"
        case .endOfAlbum: return "Stops after this album"
        }
    }

    private var sub: String {
        if !timer.isOn { return "Pick a time and the music pauses by itself. Your place is kept." }
        if !timer.fade { return "Playback pauses then. Your place is kept." }
        if !timer.canFade(m) { return "This output has no volume Aureon can set, so it pauses without fading." }
        return "The volume fades over the last 30 seconds, then playback pauses."
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(head).font(Typo.sans(20, .medium))
            Text(sub).font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(Self.choices.indices, id: \.self) { i in pick(Self.choices[i].name, Self.choices[i].choice) }
        }
    }

    /// "End of song" and "End of album" need a song with an end that is playing or paused.
    private func allowed(_ choice: SleepChoice) -> Bool {
        if case .minutes = choice { return true }
        guard m.isActive, let item = m.current else { return false }
        return !item.isStream
    }

    private func pick(_ name: String, _ choice: SleepChoice) -> some View {
        let on = timer.choice == choice
        let usable = allowed(choice)
        return Button { timer.start(choice, m) } label: {
            Text(name).font(Typo.sans(13, .medium)).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(on ? Brand.onAccent : Brand.ink)
                .background(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).fill(on ? Brand.accent : Brand.ink.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!usable).opacity(usable ? 1 : 0.4)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var switches: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Fade out over the last 30 seconds", isOn: Binding(get: { timer.fade }, set: { timer.setFade($0, m) }))
            Divider()
            Toggle("Dim Aureon while it runs", isOn: Binding(get: { timer.dim }, set: { timer.dim = $0 }))
            Divider()
            Toggle("Then put the Mac to sleep", isOn: Binding(get: { timer.sleepMac }, set: { timer.sleepMac = $0 }))
        }
        .font(Typo.sans(13)).toggleStyle(.rule)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button("Add 10 minutes") { timer.addTenMinutes(m) }.disabled(timer.isOn && timer.deadline == nil)
            Button("Turn off") { timer.cancel(m) }.disabled(!timer.isOn)
        }
        .buttonStyle(.rule)
    }
}
