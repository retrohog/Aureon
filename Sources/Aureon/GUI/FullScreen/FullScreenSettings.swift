import SwiftUI

// Settings → Full screen: the looks as small live pictures, and when they come up.

struct FullScreenSettings: View {
    @EnvironmentObject var m: PlayerModel
    @AppStorage(FullScreenPrefs.lookKey) private var lookID = FullScreenLook.lights.rawValue
    @AppStorage(FullScreenPrefs.idleKey) private var idle = 0
    @AppStorage(FullScreenPrefs.nameKey) private var showName = true
    @AppStorage(FullScreenPrefs.lyricsSizeKey) private var lyricsSize = FullScreenWords.Size.large.rawValue
    @ObservedObject private var screen = FullScreenController.shared
    @StateObject private var shown = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(FullScreenLook.allCases) { tile($0) }
            }
            if FullScreenPrefs.look(lookID) == .words {
                HStack(spacing: 12) {
                    Text("Text size").font(Typo.sans(14, .medium))
                    Spacer(minLength: 8)
                    SegmentedChoice(selection: $lyricsSize, items: FullScreenWords.Size.allCases.map(\.rawValue), label: { FullScreenPrefs.lyricsSize($0).title }, singleLine: true)
                        .frame(maxWidth: 300).accessibilityElement(children: .contain).accessibilityLabel("Text size")
                }
            }
            Rule()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Start by itself").font(Typo.sans(14, .medium))
                    Text("while music plays").font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary)
                }
                Spacer(minLength: 8)
                SegmentedChoice(selection: $idle, items: FullScreenPrefs.idleChoices, label: { $0 == 0 ? "Off" : "\($0) minutes" }, singleLine: true)
                    .frame(maxWidth: 420).accessibilityElement(children: .contain).accessibilityLabel("Start by itself")
            }
            Rule()
            row("Show song name", $showName)
            Button("Open full screen") { FullScreenController.shared.open() }.buttonStyle(.solid)
        }
        .onAppear { shown.v = true; m.fullScreenPreview = true }
        .onDisappear { shown.v = false; m.fullScreenPreview = false }
    }

    private func tile(_ l: FullScreenLook) -> some View {
        let on = FullScreenPrefs.look(lookID) == l
        return Button { lookID = l.rawValue } label: {
            VStack(alignment: .leading, spacing: 8) {
                Color.black
                    .aspectRatio(16 / 10, contentMode: .fit)
                    // nothing runs while the full screen covers this page
                    .overlay { if shown.v && !screen.isOpen { FullScreenStage(look: l, preview: true).allowsHitTesting(false) } }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                Text(l.title).font(Typo.sans(14.5, .medium)).padding(.horizontal, 4)
            }
            .padding(5)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(on ? Brand.accent : Color.clear, lineWidth: 3))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(l.title).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func row(_ title: String, _ value: Binding<Bool>) -> some View {
        HStack(spacing: 16) {
            Text(title).font(Typo.sans(14, .medium))
            Spacer(minLength: 8)
            Toggle("", isOn: value).accessibilityLabel(title).fixedSize()
        }
    }
}

/// The button beside the song on Now Playing and in the player bar.
struct FullScreenButton: View {
    var sizes = TransportMetrics.bar
    var body: some View {
        Button { FullScreenController.shared.open() } label: { Image(systemName: "play.display") }
            .buttonStyle(PlayerIconStyle(sizes: sizes)).help("Full screen").accessibilityLabel("Full screen")
    }
}
