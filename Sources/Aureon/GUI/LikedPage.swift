import SwiftUI

// Liked Songs as an index: titles set large, the time each was liked in the margin, and the playing song's row opened with its cover.

/// The measures and the margin of the index.
enum LikedIndex {
    struct Entry: Identifiable, Equatable {
        let track: TrackDTO
        let index: Int
        /// Set on the first song of a group.
        let date: String?
        var id: String { track.id }
    }

    static let smallRow: CGFloat = 54, largeRow: CGFloat = 164

    /// The height of a row: a few songs share the height of the page, a long list keeps to the small size. The open row counts for a little more than one.
    static func rowHeight(count: Int, available: CGFloat) -> CGFloat {
        guard count > 0 else { return smallRow }
        return max(smallRow, min(largeRow, (available / (CGFloat(count) + 0.4)).rounded(.down)))
    }
    /// 0 for the small rows, 1 for the largest.
    static func growth(_ row: CGFloat) -> CGFloat { (row - smallRow) / (largeRow - smallRow) }
    static func openHeight(_ row: CGFloat) -> CGFloat { max(104, row) }
    static func titleSize(_ row: CGFloat, open: Bool) -> CGFloat { let s = (24 + 26 * growth(row)).rounded(); return open ? max(32, s) : s }

    /// The last seven days by day, before that by month, and other years with the year.
    static func label(_ at: Double?, now: Date, calendar: Calendar = .current) -> String {
        guard let at else { return "No date" }
        let day = Date(timeIntervalSince1970: at)
        let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: now)).day ?? 0
        if ago < 7 { return text(day, "dMMMM", calendar) }
        if calendar.isDate(day, equalTo: now, toGranularity: .month) { return "Earlier in " + text(day, "MMMM", calendar) }
        return text(day, calendar.isDate(day, equalTo: now, toGranularity: .year) ? "MMMM" : "MMMMyyyy", calendar)
    }

    private static func text(_ d: Date, _ template: String, _ calendar: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = calendar.locale ?? .current
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: d)
    }

    static func entries(_ tracks: [TrackDTO], now: Date, calendar: Calendar = .current) -> [Entry] {
        var last: String?, lastDay: Date?
        return tracks.enumerated().map { i, t in
            // songs liked on the same day share the label, so it is worked out once for each day
            let day = t.likedAt.map { calendar.startOfDay(for: Date(timeIntervalSince1970: $0)) }
            if last != nil, day == lastDay { return Entry(track: t, index: i, date: nil) }
            lastDay = day
            let l = label(t.likedAt, now: now, calendar: calendar)
            defer { last = l }
            return Entry(track: t, index: i, date: l == last ? nil : l)
        }
    }

    /// The player redraws the page often: the entries are worked out again only when the songs or the day change.
    final class Cache: ObservableObject {
        private var tracks: [TrackDTO] = [], day = Date.distantPast, value: [Entry] = []
        func entries(_ t: [TrackDTO], now: Date = Date()) -> [Entry] {
            let d = Calendar.current.startOfDay(for: now)
            if d != day || t != tracks { tracks = t; day = d; value = LikedIndex.entries(t, now: now) }
            return value
        }
    }
}

struct LikedPage: View {
    @EnvironmentObject var m: PlayerModel
    var body: some View { LikedIndexPage(playing: m.isActive ? m.current?.path : nil) }
}

struct LikedIndexPage: View {
    /// The path of the song that plays: its row is open.
    let playing: String?
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var c: CollectionsModel
    @Environment(\.chromeInset) private var inset
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var cache = LikedIndex.Cache()
    @StateObject private var size = Box(CGSize(width: 1000, height: 700))
    @Namespace private var panel

    /// The title, the space around it and the foot of the page.
    private static let around: CGFloat = 168
    private static let margin: CGFloat = 176

    var body: some View {
        PageScaffold(title: "Liked Songs", subtitle: "\(c.likedTracks.count) song\(c.likedTracks.count == 1 ? "" : "s")", trailing: {
            if !c.likedTracks.isEmpty { actions }
        }) {
            if c.likedTracks.isEmpty {
                EmptyExplainer(icon: "heart", title: "No liked songs yet",
                               text: "Tap the heart next to any song, in the player or in a list, and it appears here. Liked songs are also favoured by Balanced Shuffle.")
            } else { index }
        }
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size.v = $0 }
        .onAppear { c.refresh() }
    }

    private var index: some View {
        let entries = cache.entries(c.likedTracks)
        let row = LikedIndex.rowHeight(count: entries.count, available: size.v.height - inset - Self.around)
        let wide = size.v.width >= 760
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { e in
                let open = e.track.path == playing
                VStack(alignment: .leading, spacing: 0) {
                    if e.date != nil, e.index > 0 {
                        // beside the open row, which has an edge of its own, the line keeps to the margin
                        let beside = entries[e.index - 1].track.path == playing || (wide && open)
                        Rule().frame(maxWidth: beside ? (wide ? Self.margin - 16 : 0) : .infinity, alignment: .leading)
                    }
                    if !wide, let d = e.date { date(d).padding(.top, 16).padding(.bottom, 6) }
                    HStack(alignment: .top, spacing: 0) {
                        if wide {
                            Group { if let d = e.date { date(d) } else { Color.clear.frame(height: 1) } }
                                .padding(.top, 18).frame(width: Self.margin, alignment: .leading)
                        }
                        LikedRow(track: e.track, row: row, open: open, panel: panel) { m.play(tracks: c.likedTracks, at: e.index) }
                            .overlay(alignment: .top) {
                                // no line against the open row, which has an edge of its own
                                if e.date == nil, !open, entries[e.index - 1].track.path != playing { Rule(strength: 0.6) }
                            }
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : Motion.carpet, value: playing)
        .animation(reduceMotion ? nil : Motion.glide, value: entries.map(\.id))
    }

    private func date(_ s: String) -> some View { Text(s).font(Typo.sans(14.5)).foregroundStyle(Brand.inkSecondary).lineLimit(1) }

    private var actions: some View {
        HStack(spacing: 8) {
            RuleButton(title: "Play", symbol: "play.fill", filled: true) { m.play(tracks: c.likedTracks, at: 0) }
            RuleButton(title: "Shuffle", symbol: "shuffle") { m.play(tracks: c.likedTracks.shuffled(), at: 0) }
        }
    }
}

/// One song of the index. A click anywhere on it plays it.
private struct LikedRow: View {
    let track: TrackDTO
    let row: CGFloat
    let open: Bool
    let panel: Namespace.ID
    let onPlay: () -> Void
    @EnvironmentObject var m: PlayerModel
    @StateObject private var hover = Box(false)

    var body: some View {
        let height = open ? LikedIndex.openHeight(row) : row, stacked = open || row >= 84
        HStack(spacing: 20) {
            if open {
                SearchArt(kind: .song, id: track.releaseID ?? "", name: track.releaseTitle ?? track.title, size: height - 32)
                    .transition(.opacity)
            }
            if stacked {
                VStack(alignment: .leading, spacing: 4) {
                    title
                    (Text(track.artistLine).foregroundColor(Brand.inkSecondary) + Text(album).foregroundColor(Brand.inkTertiary)).font(Typo.sans(15)).lineLimit(1)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    title.layoutPriority(1)
                    Text(track.artistLine).font(Typo.sans(14.5)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 14) {
                TrackButtons(path: track.path, track: track).opacity(hover.v ? 1 : 0).allowsHitTesting(hover.v)
                Text(fmtDuration(track.duration)).font(Typo.sans(14)).monospacedDigit().foregroundStyle(Brand.inkSecondary)
                Button { m.unlike(track) } label: {
                    Image(systemName: "heart.fill").font(Typo.sans(13)).foregroundStyle(Brand.accent).frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Remove from Liked Songs").accessibilityLabel("Remove from Liked Songs")
            }
            .fixedSize()
        }
        .padding(.leading, open ? 16 : 20).padding(.trailing, 16)
        .frame(height: height)
        .background {
            let shape = RoundedRectangle(cornerRadius: Metrics.radius(20), style: .continuous)
            if open { shape.fill(Brand.panel2).matchedGeometryEffect(id: "open", in: panel) }
            else { shape.fill(Brand.panel2.opacity(hover.v ? 0.55 : 0)) }
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(Motion.touch) { hover.v = h } }
        .onTapGesture(perform: onPlay)
        .contextMenu {
            Button("Play", action: onPlay)
            TrackMenu(tracks: [track], playlistID: nil)
        }
        .accessibilityElement(children: .contain).accessibilityLabel("\(track.title), \(track.artistLine)").accessibilityAction(named: "Play", onPlay)
    }

    private var title: some View {
        let s = LikedIndex.titleSize(row, open: open)
        return Text(track.title).font(Typo.serif(s, .medium)).tracking(-s * 0.02).foregroundStyle(open ? Brand.accentText : Brand.ink).lineLimit(1).minimumScaleFactor(0.6)
    }
    private var album: String { track.releaseTitle.map { track.artistLine.isEmpty ? $0 : ", " + $0 } ?? "" }
}
