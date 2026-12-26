import SwiftUI
import Combine

// Karaoke, the year's recap and playlist import: pages laid over the main panel. Going anywhere else puts them away.

enum AddonPage: String { case karaoke, recap, playlistImport }

@MainActor final class AddonNav: ObservableObject {
    static let shared = AddonNav()
    @Published var page: AddonPage? {
        didSet {
            if page != .karaoke, fills { fills = false }
            if oldValue == .karaoke, page != .karaoke { KaraokeBackup.shared.stop(); model?.vocalLevel = 1 }          // no other page can bring the singer back
            if page == nil, importFile != nil { importFile = nil }
        }
    }
    @Published var fills = false            // karaoke over the whole window
    @Published var importFile: URL?         // a file to read as soon as the import page opens

    private weak var model: PlayerModel?
    private var watching: Set<AnyCancellable> = []

    func open(_ new: AddonPage, _ m: PlayerModel? = nil) {
        if let m { watch(m) }
        if model?.djMode == true { model?.djMode = false }
        page = new
    }

    /// Escape: out of the full window first, then out of the page.
    func escape() { if fills { fills = false } else { page = nil } }

    /// Every way of going somewhere. The tab counts even when it is chosen again; the rest only when they change.
    func watch(_ m: PlayerModel) {
        guard model !== m else { return }
        model = m; watching = []
        m.$tab.dropFirst().sink { [weak self] _ in self?.leave() }.store(in: &watching)
        leaveOnChange(m.$djMode)
        leaveOnChange(m.$settingsSection)
        leaveOnChange(m.$settingsPage)
        leaveOnChange(m.$searchText)
        leaveOnChange(m.library.$selectedID)
        leaveOnChange(m.collections.$selected)
        leaveOnChange(m.radio.$navKey)
        leaveOnChange(m.podcasts.$navKey)
        leaveOnChange(SmartPlaylistStore.shared.$openID)
    }

    private func leaveOnChange<P: Publisher>(_ p: P) where P.Output: Equatable, P.Failure == Never {
        p.removeDuplicates().dropFirst().sink { [weak self] _ in self?.leave() }.store(in: &watching)
    }

    private func leave() { if page != nil { page = nil } }
}

/// Where a page goes: the main panel, or on Now Playing the window below the top bar.
struct AddonAreaKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// What a page lies over takes no keys and has no VoiceOver focus. It observes on its own, so the shell is not rebuilt.
struct AddonCovered: ViewModifier {
    /// For the whole window, which is only covered while a page fills it.
    private let whole: Bool
    @ObservedObject private var nav = AddonNav.shared

    init(whole: Bool = false) { self.whole = whole }

    func body(content: Content) -> some View {
        let covered = nav.page != nil && (!whole || nav.fills)
        content.disabled(covered).accessibilityHidden(covered)
    }
}

struct AddonHost: View {
    let area: Anchor<CGRect>?
    @EnvironmentObject var m: PlayerModel
    @ObservedObject private var nav = AddonNav.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(area: Anchor<CGRect>?) { self.area = area }

    var body: some View {
        GeometryReader { g in
            if let page = nav.page, let r = rect(g) {
                framed(page, r).transition(.pageSwap)
            }
        }
        .animation(reduceMotion ? nil : Motion.page, value: nav.page)
        .onAppear { nav.watch(m) }
    }

    private func rect(_ g: GeometryProxy) -> CGRect? {
        if nav.fills { return CGRect(origin: .zero, size: g.size) }
        return area.map { g[$0] }
    }

    private func framed(_ page: AddonPage, _ r: CGRect) -> some View {
        let corner: CGFloat = nav.fills || m.tab == .player ? 0 : Metrics.panelRadius
        let free = !m.showPalette && m.quickPanel == nil && !m.popovers.isOpen
        return content(page)
            .frame(width: r.width, height: r.height)
            .background(Brand.canvas)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .contentShape(Rectangle())
            .onKeyMonitor(.escape, active: free, repeats: false) { nav.escape(); return .handled }
            .position(x: r.midX, y: r.midY)
    }

    @ViewBuilder private func content(_ page: AddonPage) -> some View {
        switch page {
        case .karaoke: KaraokePage()
        case .recap: RecapPage()
        case .playlistImport: PlaylistImportPage()
        }
    }
}

/// Karaoke, beside the lyrics button of Now Playing.
struct KaraokeButton: View {
    @EnvironmentObject var m: PlayerModel
    let sizes: PlayerSizes

    var body: some View {
        let isSong = m.focusItem.map { !$0.isStream } ?? false
        Button { AddonNav.shared.open(.karaoke, m) } label: { Image(systemName: "music.mic") }
            .buttonStyle(PlayerIconStyle(sizes: sizes)).disabled(!isSong)
            .help(isSong ? "Karaoke" : "Karaoke: play a song first").accessibilityLabel("Karaoke")
    }
}

/// When Home offers the year: December and January, and only with enough plays to tell.
enum RecapCard {
    /// The year in season on `date`: this one in December, the one just gone in January.
    static func season(on date: Date, calendar: Calendar = .current) -> Int? {
        let c = calendar.dateComponents([.year, .month], from: date)
        guard let year = c.year, let month = c.month else { return nil }
        return month == 12 ? year : (month == 1 ? year - 1 : nil)
    }

    static func year(on date: Date, plays: Int, calendar: Calendar = .current) -> Int? {
        plays >= YearRecap.minimumPlays ? season(on: date, calendar: calendar) : nil
    }

    /// Reads the play log: not for the main thread.
    static func current(now: Date = Date(), calendar: Calendar = .current) -> Int? {
        guard let season = season(on: now, calendar: calendar) else { return nil }
        let plays = PlayLog.shared.entries().filter { calendar.component(.year, from: Date(timeIntervalSince1970: $0.date)) == season }.count
        return year(on: now, plays: plays, calendar: calendar)
    }
}

struct RecapHomeCard: View {
    @MainActor private static var found: Int?          // worked out once a launch
    @MainActor private static var looked = false
    @StateObject private var year = Box<Int?>(nil)

    var body: some View {
        ZStack {
            Color.clear.frame(height: 0)
            if let y = year.v { card(y) }
        }
        .task { await look() }
    }

    private func card(_ y: Int) -> some View {
        Button { AddonNav.shared.open(.recap) } label: {
            HStack(spacing: 12) {
                Image(systemName: "calendar").font(Typo.sans(18)).foregroundStyle(Brand.accentText)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your \(String(y))").font(Typo.sans(15, .medium))
                    Text("See the year you listened to.").font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(Typo.sans(12)).foregroundStyle(Brand.inkSecondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Brand.panel2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.top, 18)
        .help("Open your year in music").accessibilityLabel("Your \(String(y)) in music")
    }

    @MainActor private func look() async {
        if !Self.looked {
            Self.found = await Task.detached(priority: .utility) { RecapCard.current() }.value
            Self.looked = true
        }
        year.v = Self.found
    }
}
