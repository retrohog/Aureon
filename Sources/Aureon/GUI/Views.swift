import SwiftUI
import AppKit

// MARK: - Shared components

/// View-local state without the @State macro (its compiler plugin ships only with full Xcode).
final class Box<T>: ObservableObject { @Published var v: T; init(_ v: T) { self.v = v } }

/// A section of a page: a hairline above, a serif heading with its explanation beneath, then the controls. No fill, no frame: the rule is the
/// only structure, and the space around it does the rest.
struct Card<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(Typo.serif(22, .medium)).tracking(-0.2)
                if let subtitle, !subtitle.isEmpty { Text(subtitle).font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true) }
            }
            VStack(alignment: .leading, spacing: 14) { content }.font(Typo.sans(13))
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Brand.panel2))
    }
}

/// A small status tag: tracked capitals in a hairline frame, tinted by `color`.
struct Badge: View {
    let text: String; let color: Color
    var body: some View {
        Text(text).font(Typo.sans(11, .medium)).padding(.horizontal, 9).frame(height: Metrics.tagHeight)
            .background(RoundedRectangle(cornerRadius: Metrics.tagRadius, style: .continuous).fill(color.opacity(0.14))).foregroundStyle(color)
    }
}

struct Note: View {
    let text: String; var color: Color = .secondary
    var body: some View { Text(text).font(Typo.sans(12.5)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true).lineSpacing(1.5) }
}

func formatRate(_ hz: Double) -> String { hz.truncatingRemainder(dividingBy: 1000) == 0 ? "\(Int(hz / 1000)) kHz" : String(format: "%.1f kHz", hz / 1000) }

func formatBytes(_ b: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .memory) }

struct OutputCard: View {
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        Card(title: "Output") {
            VStack(spacing: 0) {
                SoundRow { Text("Device"); Spacer(minLength: 12); deviceMenu }
                SoundRow { Toggle("Follow each track's sample rate", isOn: $m.followRate) }
                SoundRow { Toggle("Exclusive access", isOn: $m.exclusive).help("Takes the device for Aureon alone (hog mode)") }
                SoundRow(ruled: m.hasVolume) { Toggle("Invert polarity", isOn: $m.settings.polarityInverted).help("Not bit-transparent") }
                volume
            }
            if !m.status.errors.isEmpty {
                ForEach(m.status.errors, id: \.self) { Note(text: $0, color: .red) }
            }
        }
    }

    private var deviceMenu: some View {
        Menu {
            ForEach(m.devices) { d in Button(d.name) { m.chooseOutput(d.id) } }
        } label: {
            HStack(spacing: 8) {
                Text(m.selectedDevice?.name ?? "No output").lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down").font(Typo.sans(9, .medium)).opacity(0.6)
            }
            .padding(.horizontal, 14).frame(width: 240, height: 36)
            .background(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).fill(Brand.ink.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Device").accessibilityValue(m.selectedDevice?.name ?? "none")
    }

    @ViewBuilder private var volume: some View {
        if m.hasVolume {
            SoundRow(ruled: false) {
                VolumeControl(width: nil, readout: false)
                Text("\(Int((Double(m.volume) * 100).rounded()))%").font(Typo.mono(13, .regular)).frame(width: 44, alignment: .trailing)
                    .foregroundStyle(m.volume > 0.85 ? Brand.caution : Brand.ink)
            }
            if m.volume > 0.85 { Note(text: "High device volume: check your amplifier before playing.", color: Brand.caution) }
        } else {
            Note(text: "This device does not report a volume Aureon can read or set. Use your DAC, amplifier or the system volume: samples are never scaled here.")
                .padding(.top, 12)
        }
    }
}

/// One line of the Sound cards: the same height everywhere, a hairline under it, the control at the right edge.
struct SoundRow<Content: View>: View {
    var ruled = true
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 12) { content }
            .frame(maxWidth: .infinity, minHeight: 48)
            .overlay(alignment: .bottom) { if ruled { Rule() } }
    }
}


/// A row of buttons of which one is chosen, as a hairline-framed strip. The chosen one is set in the ink with a champagne line under it; the rest are
/// quiet. Made of plain buttons rather than the system's segmented control, which did not react to clicks inside this window.
struct SegmentedChoice<T: Hashable>: View {
    @Binding var selection: T
    let items: [T]
    let label: (T) -> String
    var icon: ((T) -> String)? = nil
    /// Keep every label on one line (shrinking it a little if it must): for narrow controls.
    var singleLine = false
    /// Choices that are shown but cannot be picked.
    var isDisabled: (T) -> Bool = { _ in false }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.self) { it in
                let on = it == selection
                Button { selection = it } label: {
                    HStack(spacing: 4) {
                        if let icon { Image(systemName: icon(it)).font(Typo.sans(12, .regular)) }
                        Text(label(it)).font(Typo.sans(13, on ? .medium : .regular)).lineLimit(singleLine ? 1 : 2).minimumScaleFactor(singleLine ? 0.7 : 1).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 30).padding(.horizontal, 12)
                    .foregroundStyle(on ? Brand.panel : Brand.inkSecondary)
                    .background(Capsule().fill(on ? Brand.ink : Color.clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled(it)).opacity(isDisabled(it) ? 0.4 : 1)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Brand.panel2))
        .animation(Motion.touch, value: selection)
    }
}

/// The one switcher between the sections of a page: a single rounded strip with the choices inside, the chosen one on a raised plate. It is as wide as
/// its words and scrolls sideways when there is not room for them.
struct PillSwitcher<T: Hashable>: View {
    let items: [T]
    @Binding var selection: T
    let label: (T) -> String
    var icon: ((T) -> String)? = nil
    /// Said before each choice by VoiceOver ("Sound Output").
    var prefix = ""

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row.background(shape.fill(Brand.panel2))
            ScrollView(.horizontal, showsIndicators: false) { row }.background(shape.fill(Brand.panel2)).clipShape(shape)
        }
    }

    private var row: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.self) { choice($0) }
        }
        .padding(3).frame(height: 36).fixedSize()
    }

    private func choice(_ item: T) -> some View {
        let on = item == selection
        return Button { selection = item } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon(item)).font(Typo.sans(12, .regular)) }
                Text(label(item)).font(Typo.sans(13, on ? .medium : .regular)).lineLimit(1)
            }
            .padding(.horizontal, 14).frame(height: 30)
            .foregroundStyle(on ? Brand.ink : Brand.inkSecondary)
            .background(RoundedRectangle(cornerRadius: Metrics.radius(8), style: .continuous).fill(Brand.ink.opacity(on ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(prefix.isEmpty ? label(item) : "\(prefix) \(label(item))")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
