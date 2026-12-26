import SwiftUI

/// Lays the screen over the main window; it waits while the setup, karaoke or the full screen look has the window.
struct WhatsNewScreen: ViewModifier {
    @ObservedObject var news: WhatsNewModel
    let m: PlayerModel
    @ObservedObject private var setup = SetupModel.shared
    @ObservedObject private var nav = AddonNav.shared
    @ObservedObject private var fullScreen = FullScreenController.shared

    func body(content: Content) -> some View {
        let shown = news.up && !setup.shown && !nav.fills && !fullScreen.isOpen
        content
            .disabled(shown)
            .accessibilityHidden(shown)
            .overlay {
                if shown { WhatsNewView(news: news).environmentObject(m) }
            }
            .onAppear { news.presentIfDue() }
    }
}

private struct WhatsNewView: View {
    @ObservedObject var news: WhatsNewModel
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        HStack(spacing: 0) {
            side
            pane
        }
        // the colours and type are read as views are made
        .id(m.theme.id + "|\(m.lookRevision)")
        .background(Brand.window)
        .foregroundStyle(Brand.ink)
        .tracking(Typo.bodyTracking)
        .ignoresSafeArea(.container, edges: .top)
        .background(escape)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onAppear { news.seen() }
    }

    private var side: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("What's\nnew").font(Typo.title(56)).accessibilityAddTraits(.isHeader)
            WhatsNewCovers(library: m.library)
        }
        .padding(.horizontal, 40)
        .frame(width: 340, alignment: .leading)
        .frame(maxHeight: .infinity)
        .background(Brand.sidebar)
    }

    private var pane: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(news.items, id: \.name) { WhatsNewRow(item: $0) }
            Button { news.close() } label: { Text("Continue").frame(width: 160) }
                .buttonStyle(.solid).keyboardShortcut(.defaultAction)
                .padding(.top, 24)
            Button { news.openAllChanges() } label: { Text("All changes").underline().contentShape(Rectangle()) }
                .buttonStyle(.plain).font(Typo.sans(12, .medium)).foregroundStyle(Brand.inkSecondary)
                .padding(.top, 16)
        }
        .frame(maxWidth: 480, alignment: .leading)
        .padding(.horizontal, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var escape: some View {
        Button("Close") { news.close() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
    }
}

private struct WhatsNewRow: View {
    let item: WhatsNewItem

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: item.symbol).font(Typo.sans(16, .medium)).foregroundStyle(Brand.onAccent)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: Metrics.radius(10), style: .continuous).fill(Brand.accent))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(Typo.sans(14.5, .medium))
                Text(item.line).font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 13)
        .overlay(alignment: .bottom) { Rectangle().fill(Brand.rule).frame(height: Metrics.hairline) }
        .accessibilityElement(children: .combine)
    }
}

/// Six of the newest records in the library; a plain note tile where there is none.
private struct WhatsNewCovers: View {
    let library: LibraryModel
    @EnvironmentObject var m: PlayerModel
    @StateObject private var found = Box([CGImage]())

    var body: some View {
        VStack(spacing: 8) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { tile(row * 3 + $0) }
                }
            }
        }
        .accessibilityHidden(true)
        .task { await load() }
    }

    private func tile(_ i: Int) -> some View {
        ZStack {
            Brand.ink.opacity(0.08)
            if i < found.v.count {
                Image(decorative: found.v[i], scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").font(Typo.sans(22)).foregroundStyle(Brand.inkTertiary)
            }
        }
        .frame(width: 80, height: 80)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.radius(6), style: .continuous))
    }

    @MainActor private func load() async {
        guard found.v.isEmpty, let store = library.store else { return }
        for release in await WallImage.releases(store) {
            if Task.isCancelled || found.v.count == 6 { return }
            if let image = await WallImage.own(release, store: store, fetcher: m.artFetcher) { found.v.append(image) }
        }
    }
}
