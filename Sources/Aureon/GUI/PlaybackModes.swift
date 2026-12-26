import SwiftUI

/// What the shuffle list shows: every mode the engine supports, with the current one marked. Pure, so the list is testable.
enum ShuffleChoices {
    struct Row: Equatable, Identifiable { let mode: ShuffleMode; let title: String; let blurb: String; let isCurrent: Bool; var id: String { mode.rawValue } }
    static func rows(current: ShuffleMode) -> [Row] {
        ShuffleMode.allCases.map { Row(mode: $0, title: $0.title, blurb: $0.blurb, isCurrent: $0 == current) }
    }
    @MainActor static func select(_ mode: ShuffleMode, in m: PlayerModel) { m.shuffle = mode }
}

/// Shuffle: off, normal or smart. A click opens a short list of the real modes, each with what it does and a mark on the current one; the icon lights
/// up when shuffle is on. (A drawn list rather than a system menu: the menu's rows took the theme's text colour and could come up blank.)
struct ShuffleButton: View {
    @EnvironmentObject var m: PlayerModel
    var sizes = TransportMetrics.bar
    var tint: Color? = nil
    @StateObject private var open = Box(false)

    var body: some View {
        Button { open.v.toggle() } label: {
            Image(systemName: m.shuffle.icon)
        }
        .buttonStyle(PlayerIconStyle(sizes: sizes, on: m.shuffle != .off, ink: tint))
        .overlay(alignment: .bottom) { if m.shuffle != .off { ModeDot(sizes: sizes) } }
        .help(m.shuffle == .off ? "Shuffle is off" : "Shuffle: \(m.shuffle.title) is on")
        .accessibilityLabel("Shuffle: \(m.shuffle.title)").layoutProbe("shuffle")
        .windowPopover(isPresented: Binding(get: { open.v }, set: { open.v = $0 }), edge: .top) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Shuffle").microLabel().foregroundStyle(Brand.inkTertiary).padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 8)
                ForEach(ShuffleChoices.rows(current: m.shuffle)) { row in
                    ShuffleRow(row: row) { ShuffleChoices.select(row.mode, in: m); open.v = false }
                }
                Color.clear.frame(height: 8)
            }
            .frame(width: 280).glassPopover().foregroundStyle(Brand.ink)
        }
    }
}

struct ShuffleRow: View {
    let row: ShuffleChoices.Row
    let choose: () -> Void
    @StateObject private var hover = Box(false)
    var body: some View {
        Button(action: choose) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "checkmark").font(Typo.sans(11, .medium)).foregroundStyle(Brand.accentText).opacity(row.isCurrent ? 1 : 0).frame(width: 14).padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.title).font(Typo.sans(13, row.isCurrent ? .medium : .regular)).foregroundStyle(Brand.ink)
                    Text(row.blurb).font(Typo.sans(11)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 8).contentShape(Rectangle())
            .background(Rectangle().fill(Brand.ink.opacity(hover.v ? 0.06 : 0)))
        }
        .buttonStyle(.plain).onHover { hover.v = $0 }
        .accessibilityLabel(row.title).accessibilityValue(row.isCurrent ? "selected" : "").accessibilityHint(row.blurb)
        .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
    }
}

/// The small dot under shuffle and repeat while they are on.
private struct ModeDot: View {
    let sizes: PlayerSizes
    @Environment(\.barInk) private var bar
    var body: some View { Circle().fill(bar?.accent ?? Brand.accent).frame(width: 4, height: 4).offset(y: -(sizes.hit - sizes.icon) / 4).allowsHitTesting(false) }
}

/// Repeat: off → all → one.
struct RepeatButton: View {
    @EnvironmentObject var m: PlayerModel
    var sizes = TransportMetrics.bar
    var tint: Color? = nil

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { m.repeatMode = RepeatMode(rawValue: (m.repeatMode.rawValue + 1) % 3) ?? .off }
        } label: {
            Image(systemName: m.repeatMode == .one ? "repeat.1" : "repeat")
        }
        .buttonStyle(PlayerIconStyle(sizes: sizes, on: m.repeatMode != .off, ink: tint))
        .overlay(alignment: .bottom) { if m.repeatMode != .off { ModeDot(sizes: sizes) } }
        .layoutProbe("repeat")
        .help(m.repeatMode == .off ? "Repeat: off" : (m.repeatMode == .all ? "Repeat the queue" : "Repeat this song"))
        .accessibilityLabel("Repeat \(m.repeatMode == .off ? "off" : m.repeatMode == .all ? "all" : "one")")
    }
}

/// Opens or closes the queue panel.
struct QueueButton: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View {
        let on = m.showQueue && !m.customising
        Button { m.toggleQueue() } label: { Image(systemName: "list.bullet") }
            .buttonStyle(PlayerIconStyle(on: on)).help(on ? "Hide the queue" : "Show the queue").accessibilityLabel("Queue")
            .layoutProbe("queue")
    }
}
