import SwiftUI
import AppKit

// Best version finder: songs and albums owned more than once, what each copy measures, and which looks best. Nothing is removed here.

@MainActor
final class VersionsModel: ObservableObject {
    static let shared = VersionsModel()
    /// Songs measured per copy.
    nonisolated static let songsPerCopy = 5
    @Published private(set) var groups: [DuplicateGroup] = []
    @Published private(set) var loading = false
    @Published private(set) var selected: String?
    @Published private(set) var copies: [VersionCopy] = []
    @Published private(set) var measuring = false

    /// Reads the library and groups the copies; `focus` opens the group that holds that file.
    func load(store: LibraryStore, focus: String?) {
        guard !loading else { return }
        loading = true
        Task {
            let found = await Task.detached(priority: .utility) { DuplicateFinder.all(HiResModel.allTracks(store)) }.value
            groups = found
            loading = false
            if let focus, let g = found.first(where: { VersionFinder.copies(of: $0).contains { $0.contains { $0.path == focus } } }) { select(g) }
            else if let s = selected, !found.contains(where: { $0.id == s }) { selected = nil; copies = [] }
        }
    }

    func select(_ g: DuplicateGroup) {
        selected = g.id; copies = []; measuring = true
        Task {
            let measured = await Task.detached(priority: .utility) { Self.measure(g) }.value
            guard selected == g.id else { return }
            copies = measured
            measuring = false
        }
    }

    nonisolated static func measure(_ g: DuplicateGroup) -> [VersionCopy] {
        let all = VersionFinder.copies(of: g)
        let shared = VersionFinder.comparable(all)
        return zip(g.items, zip(all, shared)).map { item, pair -> VersionCopy in
            var sample = Array(pair.1.sorted { DuplicateFinder.normalizedTitle($0.title) < DuplicateFinder.normalizedTitle($1.title) }.prefix(songsPerCopy))
            for i in sample.indices where sample[i].dr == nil && !RemoteMedia.isRemote(sample[i].path) {
                if let r = LoudnessCache.shared.analysis(path: sample[i].path) {
                    sample[i].dr = r.dynamicRange; sample[i].lufs = r.integratedLUFS; sample[i].truePeakDB = r.truePeakDB
                }
            }
            let report = sample.first.flatMap { RemoteMedia.isRemote($0.path) ? nil : HiResCache.shared.analysis(path: $0.path) }
            let tracks = pair.0.sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0) }
            return VersionCopy(item: item, tracks: tracks, figures: VersionFinder.figures(tracks: sample, report: report))
        }
    }
}

struct VersionsPage: View {
    var focus: String? = nil
    @EnvironmentObject var m: PlayerModel
    @ObservedObject private var model = VersionsModel.shared

    init(focus: String? = nil) { self.focus = focus }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Best version").font(Typo.serif(34, .medium))
                Note(text: "Songs and albums you have more than once. A higher dynamic range is a guide, not proof of a better master. Copies play as they are, without level matching.")
            }
            if model.loading { HStack(spacing: 8) { ProgressView().controlSize(.small); Note(text: "Looking through your library…") } }
            else if model.groups.isEmpty { EmptyExplainer(icon: "square.stack", title: "One copy of everything", text: "When a song or album exists more than once, its copies are compared here.") }
            LazyVStack(spacing: 10) { ForEach(model.groups) { g in groupCard(g) } }
        }
        .task { if let store = m.library.store { model.load(store: store, focus: focus) } }
    }

    private func groupCard(_ g: DuplicateGroup) -> some View {
        let open = model.selected == g.id
        return VStack(alignment: .leading, spacing: 12) {
            Button { model.select(g) } label: {
                HStack(spacing: 10) {
                    Image(systemName: g.kind == .album ? "square.stack" : "music.note").foregroundStyle(Brand.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(g.title).font(Typo.sans(13.5, .semibold)).lineLimit(1)
                        Text("\(g.artist) · \(g.items.count) copies").font(Typo.sans(11.5)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: open ? "chevron.down" : "chevron.right").foregroundStyle(Brand.inkSecondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open { detail() }
        }
        .padding(14).background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Brand.panel2))
    }

    @ViewBuilder private func detail() -> some View {
        if model.measuring { HStack(spacing: 8) { ProgressView().controlSize(.small); Note(text: "Measuring each copy…") } }
        else {
            let best = VersionFinder.best(model.copies.map(\.figures))
            Text(best.why).font(Typo.sans(14, .semibold)).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(model.copies.enumerated()), id: \.element.id) { i, c in copyRow(c, best: i == best.index) }
            Note(text: "Measured on up to \(VersionsModel.songsPerCopy) songs of each copy. The hi-res check reads one of them.")
        }
    }

    private func numbers(_ f: VersionFigures) -> String {
        var parts: [String] = []
        if let v = f.dr { parts.append("DR \(Int(v.rounded()))") }
        if let v = f.lufs { parts.append(String(format: "%.1f LUFS", v)) }
        if let v = f.truePeakDB { parts.append(String(format: "%.1f dBTP", v)) }
        if f.sampleRate > 0 { parts.append("\(f.bitDepth)-bit / \(formatRate(f.sampleRate))") }
        switch f.verdict {
        case .genuine?: parts.append(f.padded ? "likely 16-bit inside" : "spectrum looks right")
        case .upsampled?: parts.append("likely upsampled")
        case .lossy?: parts.append("likely from a lossy file")
        case .unclear?, nil: parts.append("hi-res check: cannot tell")
        }
        return parts.joined(separator: " · ")
    }

    private func copyRow(_ c: VersionCopy, best: Bool) -> some View {
        HStack(spacing: 12) {
            Button { m.play(tracks: c.tracks, at: 0) } label: { Image(systemName: "play.fill") }.buttonStyle(IconButtonStyle()).help("Play this copy")
            VStack(alignment: .leading, spacing: 2) {
                Text(c.figures.label + (best ? " · looks best" : "")).font(Typo.sans(13, .semibold)).foregroundStyle(best ? Brand.accentText : Brand.ink)
                Text(numbers(c.figures)).font(Typo.sans(11.5)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
                Text(c.item.track.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(Typo.mono(10)).foregroundStyle(Brand.inkTertiary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if !RemoteMedia.isRemote(c.item.track.path) {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: c.item.track.path)]) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.plain).help("Show in Finder")
            }
        }
    }
}
