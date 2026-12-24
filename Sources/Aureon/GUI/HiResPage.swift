import SwiftUI
import AppKit

// "Is it really hi-res?", and the sheet that hosts this page, the best version finder and the listening report.

/// The three pages that open over the window.
enum InsightPage: Identifiable {
    case hiRes(String?), versions(String?), report
    var id: String {
        switch self { case .hiRes(let p): "hires|" + (p ?? ""); case .versions(let p): "versions|" + (p ?? ""); case .report: "report" }
    }
}

@MainActor
final class InsightNav: ObservableObject {
    static let shared = InsightNav()
    @Published var page: InsightPage?
}

/// Put once in the window; presents whichever page was asked for.
struct InsightSheetHost: View {
    @ObservedObject var nav = InsightNav.shared
    @EnvironmentObject var m: PlayerModel
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .sheet(item: $nav.page) { page in window(page).environmentObject(m) }
    }

    private func window(_ page: InsightPage) -> some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button { nav.page = nil } label: { Image(systemName: "xmark") }.buttonStyle(IconButtonStyle()).help("Close")
            }.padding(.horizontal, 16).padding(.top, 12)
            ScrollView { content(page).padding(.horizontal, 28).padding(.bottom, 24).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .frame(width: 900, height: 660)
        .foregroundStyle(Brand.ink)
        .background(Brand.canvas)
    }

    @ViewBuilder private func content(_ page: InsightPage) -> some View {
        switch page {
        case .hiRes(let path): HiResPage(path: path)
        case .versions(let path): VersionsPage(focus: path)
        case .report: ReportPage()
        }
    }
}

struct HiResSuspect: Identifiable {
    var id: String
    var title: String
    var artist: String
    var reason: String
    var path: String
}

/// The state of the single-file check and of the library check. It outlives the page, so a long check carries on when the page is closed.
@MainActor
final class HiResModel: ObservableObject {
    static let shared = HiResModel()
    @Published private(set) var path: String?
    @Published private(set) var report: HiResReport?
    @Published private(set) var busy = false
    @Published private(set) var scanning = false
    @Published private(set) var waiting = false
    @Published private(set) var scanned = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var suspects: [HiResSuspect] = []
    private var scanTask: Task<Void, Never>?

    func check(path p: String) {
        path = p
        report = HiResCache.shared.cached(path: p)
        guard report == nil, !RemoteMedia.isRemote(p) else { busy = false; return }
        busy = true
        Task {
            let r = await Task.detached(priority: .utility) { HiResCache.shared.analysis(path: p) }.value
            guard path == p else { return }
            report = r
            busy = false
        }
    }

    /// Checks the albums that claim more than CD quality. Reading waits while music is playing.
    func scan(store: LibraryStore, isPlaying: @escaping @MainActor () -> Bool) {
        guard !scanning else { return }
        scanning = true; scanned = false; done = 0; total = 0; suspects = []
        scanTask = Task {
            let albums = await Task.detached(priority: .utility) { HiResScan.candidates(Self.allTracks(store)) }.value
            total = albums.count
            for album in albums {
                var reports: [HiResReport] = [], paths: [String] = []
                for p in album.paths {
                    var r = HiResCache.shared.cached(path: p)
                    if r == nil {
                        while !Task.isCancelled && isPlaying() { waiting = true; try? await Task.sleep(nanoseconds: 2_000_000_000) }
                        waiting = false
                        if Task.isCancelled { return }
                        r = await Task.detached(priority: .utility) { HiResCache.shared.analysis(path: p) }.value
                    }
                    if Task.isCancelled { return }
                    if let r { reports.append(r); paths.append(p) }
                }
                if let reason = HiResScan.flag(reports) {
                    let shown = zip(reports, paths).first { $0.0.verdict.suspicious || $0.0.paddedBits }?.1 ?? paths[0]
                    suspects.append(HiResSuspect(id: album.id, title: album.title, artist: album.artist, reason: reason, path: shown))
                }
                done += 1
            }
            scanning = false; scanned = true
        }
    }

    func stop() { scanTask?.cancel(); scanTask = nil; scanning = false; waiting = false }

    nonisolated static func allTracks(_ store: LibraryStore) -> [TrackDTO] {
        var all: [TrackDTO] = [], offset = 0
        while true { let page = store.allTracks(offset: offset, limit: 2000); all += page; if page.count < 2000 { break }; offset += 2000 }
        return all
    }
}

/// Level against frequency, with the place where the sound stops marked.
struct SpectrumChart: View {
    let report: HiResReport

    var body: some View {
        Canvas { context, size in draw(&context, size) }
            .frame(height: 320)
            .accessibilityElement().accessibilityLabel("Loudness of each frequency in the file").accessibilityValue(report.chartNote)
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let nyquist = report.sampleRate / 2
        guard nyquist > 0, !report.bands.isEmpty else { return }
        let left: CGFloat = 8, right = size.width - 8, base = size.height - 28
        let width = right - left, height = base - 8
        let top = Double(report.bands.max() ?? 0) + 6
        let step = nyquist > 30_000 ? 10_000.0 : 5_000.0
        var tick = 0.0
        while tick <= nyquist {
            let x = left + width * CGFloat(tick / nyquist)
            var line = Path(); line.move(to: CGPoint(x: x, y: 8)); line.addLine(to: CGPoint(x: x, y: base))
            context.stroke(line, with: .color(Brand.rule), lineWidth: 1)
            context.draw(Text("\(Int(tick / 1000)) kHz").font(Typo.sans(11)).foregroundColor(Brand.inkSecondary), at: CGPoint(x: x, y: base + 6), anchor: tick == 0 ? .topLeading : .top)
            tick += step
        }
        var shape = Path(); shape.move(to: CGPoint(x: left, y: base))
        for (i, level) in report.bands.enumerated() {
            let hz = (Double(i) + 0.5) * SpectrumAccumulator.bandHz
            let part = max(0, min(1, (Double(level) - (top - 100)) / 100))
            shape.addLine(to: CGPoint(x: left + width * CGFloat(hz / nyquist), y: base - height * CGFloat(part)))
        }
        shape.addLine(to: CGPoint(x: right, y: base)); shape.closeSubpath()
        context.fill(shape, with: .color((report.verdict.suspicious ? Brand.caution : Brand.accent).opacity(0.85)))
        if let cut = report.cutoffHz, cut <= nyquist { mark(&context, x: left + width * CGFloat(cut / nyquist), base: base, width: size.width) }
    }

    private func mark(_ context: inout GraphicsContext, x: CGFloat, base: CGFloat, width: CGFloat) {
        var line = Path(); line.move(to: CGPoint(x: x, y: 8)); line.addLine(to: CGPoint(x: x, y: base))
        context.stroke(line, with: .color(Brand.ink), style: StrokeStyle(lineWidth: 2, dash: [6, 6]))
        let onLeft = x > width / 2
        context.draw(Text(report.chartNote).font(Typo.sans(13, .semibold)).foregroundColor(Brand.ink), at: CGPoint(x: onLeft ? x - 10 : x + 10, y: 20), anchor: onLeft ? .trailing : .leading)
    }
}

struct HiResPage: View {
    var path: String? = nil
    @EnvironmentObject var m: PlayerModel
    @ObservedObject private var model = HiResModel.shared
    @StateObject private var showList = Box(false)

    init(path: String? = nil) { self.path = path }

    private var target: String? { path ?? m.focusItem?.path }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let p = target { fileSection(p) }
            else { EmptyExplainer(icon: "waveform.badge.magnifyingglass", title: "Is it really hi-res?", text: "Play or pick a song to check it, or check the whole library below.") }
            libraryCard
        }
        .task(id: target ?? "") { if let p = target { model.check(path: p) } }
    }

    @ViewBuilder private func fileSection(_ p: String) -> some View {
        let r = model.path == p ? model.report : nil
        header(p, r)
        if RemoteMedia.isRemote(p) { Note(text: "Only files on this Mac are checked.") }
        else if model.busy && model.path == p { HStack(spacing: 8) { ProgressView().controlSize(.small); Note(text: "Reading parts of the file…") } }
        else if let r, !r.bands.isEmpty {
            SpectrumChart(report: r).padding(20).background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Brand.panel2))
        } else if r == nil && model.path == p { Note(text: "This file could not be read.") }
    }

    private func header(_ p: String, _ r: HiResReport?) -> some View {
        HStack(alignment: .center, spacing: 20) {
            if let item = m.focusItem, item.path == p { CoverView(image: item.thumb, palette: .neutral, corner: 12).frame(width: 96, height: 96) }
            VStack(alignment: .leading, spacing: 6) {
                Text((p as NSString).lastPathComponent).font(Typo.sans(12)).foregroundStyle(Brand.inkSecondary).lineLimit(1).truncationMode(.middle)
                Text(r?.headline ?? "Is it really hi-res?").font(Typo.serif(34, .medium))
                if let r { Text(r.sentence).font(Typo.sans(16)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            if let r, !r.bands.isEmpty {
                let ink = r.verdict.suspicious ? Brand.caution : Brand.accentText
                Text(r.stamp).font(Typo.mono(14, .semibold)).foregroundStyle(ink).padding(.horizontal, 12).padding(.vertical, 8)
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(ink, lineWidth: 1.5))
            }
        }
    }

    private var libraryTitle: String {
        if model.scanning { return "Checking your library: \(model.done) of \(model.total)" }
        if !model.scanned { return "Your library" }
        let n = model.suspects.count
        return n == 0 ? "Your library: none of \(model.total) hi-res albums look doubtful" : "Your library: \(n) of \(model.total) hi-res albums look doubtful"
    }

    private var libraryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(libraryTitle).font(Typo.sans(16, .semibold))
                    Note(text: model.waiting ? "Waiting for the music to stop." : "Checked in the background, never during playback, up to three songs from each album. Old or quiet recordings can have little up there too, so Aureon says “likely” and never deletes anything.")
                }
                Spacer(minLength: 0)
                scanButtons
            }
            if showList.v { ForEach(model.suspects) { s in suspectRow(s) } }
        }
        .padding(20).background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Brand.panel2))
    }

    @ViewBuilder private var scanButtons: some View {
        if model.scanning { RuleButton(title: "Stop", symbol: "stop") { model.stop() } }
        else {
            if !model.suspects.isEmpty {
                let n = model.suspects.count
                RuleButton(title: showList.v ? "Hide" : "Show the \(n) album\(n == 1 ? "" : "s")", filled: true) { showList.v.toggle() }
            }
            RuleButton(title: model.scanned ? "Check again" : "Check my library", filled: model.suspects.isEmpty) { startScan() }
        }
    }

    private func startScan() {
        guard let store = m.library.store else { return }
        let player = m
        model.scan(store: store) { [weak player] in player?.status.state == .playing || player?.status.state == .loading }
    }

    private func suspectRow(_ s: HiResSuspect) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).font(Typo.sans(13.5, .semibold)).lineLimit(1)
                Text(s.artist + " · " + s.reason).font(Typo.sans(11.5)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("See why") { InsightNav.shared.page = .hiRes(s.path) }.buttonStyle(.link)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s.path)]) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.plain).help("Show in Finder")
        }
    }
}

/// A line for the quality panel: the verdict when the file has been checked, and the way to the full page.
struct HiResLine: View {
    let path: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let r = HiResCache.shared.cached(path: path) { Text(r.headline + ". " + r.sentence).font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true) }
            Button("Is it really hi-res?") { NPDetailModel.shared.set(nil); InsightNav.shared.page = .hiRes(path) }.buttonStyle(.link).font(Typo.sans(12.5))
        }
    }
}
