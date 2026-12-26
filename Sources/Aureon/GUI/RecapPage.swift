import SwiftUI
import AppKit
import UniformTypeIdentifiers

// The year as one cable that rises in the busiest months, with the stories under it. Dark in every theme, like the picture it saves.

private enum RecapInk {
    static let ground = Theme.rgb(0x17171C), cream = Theme.rgb(0xF6F2EA), soft = Theme.rgb(0xB9B4A9), month = Theme.rgb(0xA9A498)
    static let dark = Theme.rgb(0x1B1B22), screen = Theme.rgb(0x0C0C10), shell = Theme.rgb(0xD8D3C7)
    static let cards: [(fill: Color, ink: Color)] = [(CableMark.orange.color, dark), (Theme.rgb(0x2E6F8E), cream), (CableMark.gold.color, dark)]
}

/// Where the cable runs for twelve values in a box: it enters at the left edge and ends in the plug beside the DAC.
struct RecapCable {
    var points: [CGPoint]           // one per month
    var lit: CGPath                 // up to and including `through`
    var dim: CGPath                 // the months still to come, flat
    var base: CGFloat, plugY: CGFloat, plugStart: CGFloat, plugEnd: CGFloat, dacLeft: CGFloat, step: CGFloat

    static let headroom: CGFloat = 86, footroom: CGFloat = 70

    static func make(_ months: [Double], size: CGSize, dacWidth: CGFloat, through: Int = 11) -> RecapCable {
        let compact = size.width < 760
        let base = size.height - footroom, rise = base - headroom, plugY = base - rise * 0.3
        let dacLeft = size.width - (compact ? 14 : 24) - dacWidth
        let plugStart = dacLeft - (compact ? 46 : 64), lead: CGFloat = compact ? 28 : 42
        let first: CGFloat = compact ? 28 : 70, step = (plugStart - lead - first) / 11
        let points = (0..<12).map { i -> CGPoint in
            let v = i <= through && i < months.count ? min(1, max(0, months[i])) : 0.3
            return CGPoint(x: first + CGFloat(i) * step, y: base - CGFloat(v) * rise)
        }
        let last = min(11, max(0, through)), lit = CGMutablePath(), dim = CGMutablePath()
        func join(_ p: CGMutablePath, _ i: Int) {
            let a = points[i - 1], b = points[i], h = (b.x - a.x) / 2
            p.addCurve(to: b, control1: CGPoint(x: a.x + h, y: a.y), control2: CGPoint(x: b.x - h, y: b.y))
        }
        lit.move(to: CGPoint(x: -20, y: base + 20))
        lit.addCurve(to: points[0], control1: CGPoint(x: 20, y: base + 20), control2: CGPoint(x: points[0].x - 30, y: points[0].y))
        for i in 0..<last { join(lit, i + 1) }
        if last < 11 {
            dim.move(to: points[last])
            for i in (last + 1)...11 { join(dim, i) }
        }
        let tail = last < 11 ? dim : lit, end = points[11]
        tail.addCurve(to: CGPoint(x: plugStart, y: plugY), control1: CGPoint(x: end.x + lead * 0.85, y: end.y), control2: CGPoint(x: plugStart - lead * 1.15, y: plugY))
        return RecapCable(points: points, lit: lit, dim: dim, base: base, plugY: plugY, plugStart: plugStart, plugEnd: dacLeft, dacLeft: dacLeft, step: step)
    }

    /// The cable's height at `x`, so a cover can hang clear of the slope beside its month.
    func height(at x: CGFloat) -> CGFloat {
        guard let i = points.lastIndex(where: { $0.x <= x }), i < 11 else { return x < points[0].x ? points[0].y : points[11].y }
        let a = points[i], b = points[i + 1], u = (x - a.x) / (b.x - a.x)
        var lo: CGFloat = 0, hi: CGFloat = 1
        for _ in 0..<20 {
            let t = (lo + hi) / 2
            if 1.5 * t - 1.5 * t * t + t * t * t < u { lo = t } else { hi = t }
        }
        return a.y + (b.y - a.y) * lo * lo * (3 - 2 * lo)
    }
}

/// The cable, its months, the covers and the DAC.
private struct RecapHero: View {
    let months: [Double]
    let through: Int
    let covers: [YearRecap.Cover]
    let images: [String: NSImage]
    let number: String
    let unit: String
    let lines: [String]
    let width: CGFloat
    let drawn: Bool
    let animate: Bool

    private static let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private var compact: Bool { width < 760 }
    private var scale: CGFloat { CGFloat(Look.current.textScale) }
    private var height: CGFloat { RecapCable.headroom + (compact ? 130 : 175) + RecapCable.footroom }
    private var fade: Animation? { animate ? Motion.page.delay(1) : nil }

    var body: some View {
        let dacWidth = (compact ? 118 : 158) * scale
        let c = RecapCable.make(months, size: CGSize(width: width, height: height), dacWidth: dacWidth, through: through)
        ZStack(alignment: .topLeading) {
            guides(c)
            line(c)
            plug(c)
            ForEach(covers, id: \.month) { cover($0, c) }
            dac.frame(width: dacWidth).position(x: c.dacLeft + dacWidth / 2, y: c.plugY)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var spoken: String {
        let busiest = months.indices.max { months[$0] < months[$1] }.map { months[$0] > 0 ? "Busiest month \(Self.names[$0]). " : "" } ?? ""
        return busiest + ([number + " " + unit] + lines).joined(separator: ", ")
    }

    private func guides(_ c: RecapCable) -> some View {
        ForEach(0..<12, id: \.self) { i in
            let p = c.points[i], to = i <= through
            Path { x in
                if to { x.move(to: CGPoint(x: p.x, y: p.y + 8)); x.addLine(to: CGPoint(x: p.x, y: c.base + 40)) }
            }
            .stroke(Color.white.opacity(0.11), lineWidth: 2)
            Text(c.step < 32 * scale ? String(Self.names[i].prefix(1)) : Self.names[i])
                .font(Typo.sans(13, .semibold)).foregroundStyle(RecapInk.month.opacity(to ? 1 : 0.45))
                .fixedSize().position(x: p.x, y: c.base + 56)
        }
    }

    private func line(_ c: RecapCable) -> some View {
        let w: CGFloat = compact ? 11 : 15
        let style = StrokeStyle(lineWidth: w, lineJoin: .round)
        let run = Path(c.lit).trim(from: 0, to: drawn ? 1 : 0)
        return ZStack(alignment: .topLeading) {
            Path(c.dim).stroke(RecapInk.cream.opacity(0.28), style: style).opacity(drawn ? 1 : 0).animation(fade, value: drawn)
            run.stroke(RecapInk.cream, style: style)
            run.stroke(Color.black.opacity(0.14), lineWidth: 3).offset(x: -3, y: -4)
        }
        .animation(animate ? .easeInOut(duration: 1) : nil, value: drawn)
    }

    private func plug(_ c: RecapCable) -> some View {
        // the splash's plug runs from -14 to 126 in its own units
        let k = (c.plugEnd - c.plugStart) / 140
        let t = CGAffineTransform(translationX: c.plugStart + 14 * k, y: c.plugY).scaledBy(x: k, y: k)
        return ZStack(alignment: .topLeading) {
            Path(CableMark.pin).applying(t).fill(CableMark.gold.color)
            Path(CableMark.grip).applying(t).fill(CableMark.orange.color)
            Path(roundedRect: CGRect(x: -4, y: -23, width: 38, height: 9), cornerRadius: 4).applying(t).fill(Color.white.opacity(0.45))
        }
        .opacity(drawn ? 1 : 0).animation(fade, value: drawn)
    }

    private func cover(_ cover: YearRecap.Cover, _ c: RecapCable) -> some View {
        let p = c.points[min(11, max(0, cover.month))]
        let side = min(64, max(28, c.step * 2 - 8))
        let top = min(p.y, c.height(at: p.x - side / 2), c.height(at: p.x + side / 2))
        return CoverView(image: images[cover.path], palette: .neutral, corner: 10)
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.5), radius: 12, y: 8)
            .position(x: p.x, y: top - 14 - side / 2)
            .opacity(drawn ? 1 : 0).animation(fade, value: drawn)
    }

    private var dac: some View {
        VStack(spacing: 10) {
            VStack(spacing: 2) {
                Text(number).font(Typo.serif(compact ? 34 : 44, .bold)).foregroundStyle(CableMark.orange.color).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                Text(unit).font(Typo.sans(12, .semibold)).foregroundStyle(RecapInk.cream)
            }
            .padding(6).frame(maxWidth: .infinity, minHeight: compact ? 72 : 88)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(RecapInk.screen))
            .opacity(drawn ? 1 : 0).animation(fade, value: drawn)
            if !lines.isEmpty {
                VStack(spacing: 2) { ForEach(lines, id: \.self) { Text($0).lineLimit(1).minimumScaleFactor(0.7) } }
                    .font(Typo.sans(13, .bold)).foregroundStyle(RecapInk.dark)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(LinearGradient(colors: [.white, RecapInk.shell], startPoint: .top, endPoint: .bottom)))
    }
}

private struct RecapStoryCard: View {
    let card: YearRecap.Card
    let image: NSImage?
    let tone: Int

    var body: some View {
        let c = RecapInk.cards[tone % 3]
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text(card.headline).font(Typo.serif(22, .bold)).fixedSize(horizontal: false, vertical: true)
                Text(card.text).font(Typo.sans(14.5)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            side(c.ink).padding(.top, 14)
        }
        .foregroundStyle(c.ink)
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 166, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(c.fill))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func side(_ ink: Color) -> some View {
        if let chart = card.chart {
            switch chart.kind {
            case .hours: ring(chart.values, ink)
            case .week, .months: bars(chart.values, ink)
            case .list: list(chart, ink)
            }
        } else if card.path != nil {
            CoverView(image: image, palette: .neutral, corner: 10).frame(width: 100, height: 100)
        }
    }

    private func ring(_ values: [Double], _ ink: Color) -> some View {
        let most = max(values.max() ?? 0, 1e-9)
        return ZStack {
            ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                let a = Double(i) / 24 * 2 * Double.pi, far = 24 + 25 * v / most
                Path { p in
                    p.move(to: CGPoint(x: 52 + 22 * sin(a), y: 52 - 22 * cos(a)))
                    p.addLine(to: CGPoint(x: 52 + far * sin(a), y: 52 - far * cos(a)))
                }
                .stroke(ink.opacity(v >= most ? 1 : 0.55), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
            }
        }
        .frame(width: 104, height: 104)
        .accessibilityHidden(true)
    }

    private func bars(_ values: [Double], _ ink: Color) -> some View {
        let most = max(values.max() ?? 0, 1e-9)
        return HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, v in
                Capsule().fill(ink.opacity(v >= most ? 1 : 0.55)).frame(width: values.count > 7 ? 5 : 10, height: max(4, 76 * CGFloat(v / most)))
            }
        }
        .frame(width: 104, height: 90, alignment: .bottom)
        .accessibilityHidden(true)
    }

    private func list(_ chart: YearRecap.Chart, _ ink: Color) -> some View {
        let most = max(chart.values.max() ?? 0, 1e-9)
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(chart.labels.enumerated()), id: \.offset) { i, label in
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(Typo.sans(11, .semibold)).fixedSize(horizontal: false, vertical: true)
                    Capsule().fill(ink.opacity(0.55)).frame(width: i < chart.values.count ? max(4, 100 * CGFloat(chart.values[i] / most)) : 24, height: 4)
                }
            }
        }
        .frame(width: 104, alignment: .leading)
    }
}

/// What one year shows, with its covers already read: the saved picture cannot wait for them.
private struct RecapShown {
    var year: Int
    var recap: YearRecap?
    var count: Int
    var images: [String: NSImage]
}

private func recapCalendar() -> Calendar { Calendar(identifier: .gregorian) }

@MainActor
private final class RecapModel: ObservableObject {
    @Published private(set) var years: [Int] = []
    @Published private(set) var year = RecapCard.season(on: Date(), calendar: recapCalendar()) ?? recapCalendar().component(.year, from: Date())
    @Published private(set) var shown: RecapShown?
    private var entries: [PlayLogEntry] = []
    private var tracks: [String: TrackDTO] = [:]
    private var store: LibraryStore?
    private var fetcher: ArtworkFetcher?

    func load(store: LibraryStore?, fetcher: ArtworkFetcher?) {
        self.store = store; self.fetcher = fetcher
        Task {
            let data = await Task.detached(priority: .userInitiated) { () -> ([PlayLogEntry], [String: TrackDTO], [Int]) in
                let e = PlayLog.shared.entries()
                let years = ListeningReport.years(e, calendar: recapCalendar())
                return (e, store?.tracks(paths: Array(Set(e.map(\.path)))) ?? [:], years)
            }.value
            entries = data.0; tracks = data.1
            years = Set(data.2 + [recapCalendar().component(.year, from: Date())]).sorted(by: >)
            if !years.contains(year), let latest = years.first { year = latest }
            build()
        }
    }

    func choose(_ y: Int) {
        guard y != year else { return }
        year = y; shown = nil
        build()
    }

    private func build() {
        let year = year, entries = entries, tracks = tracks, store = store, fetcher = fetcher
        Task {
            let made = await Task.detached(priority: .userInitiated) { () async -> RecapShown in
                let cal = recapCalendar()
                let recap = YearRecap.make(entries, year: year, tracks: tracks, calendar: cal)
                var images: [String: NSImage] = [:]
                if let r = recap {
                    for path in Set(r.cable.covers.map(\.path) + (r.cards + [r.closing]).compactMap(\.path)) {
                        images[path] = await RecapModel.picture(path, track: tracks[path], store: store, fetcher: fetcher)
                    }
                }
                let count = recap?.plays ?? entries.filter { cal.component(.year, from: Date(timeIntervalSince1970: $0.date)) == year }.count
                return RecapShown(year: year, recap: recap, count: count, images: images)
            }.value
            if year == self.year { shown = made }
        }
    }

    nonisolated private static func picture(_ path: String, track: TrackDTO?, store: LibraryStore?, fetcher: ArtworkFetcher?) async -> NSImage? {
        if let store, let id = track?.releaseID, let release = store.release(id: id),
           let image = await AlbumArt.cover(for: release, store: store, fetcher: fetcher, online: false, cache: .shared).image { return image }
        guard let data = await MetadataEngine.artwork(path: path), let cg = ImageTools.cgImage(data, maxPixel: 384) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

@MainActor private func recapHero(_ s: RecapShown, width: CGFloat, drawn: Bool, animate: Bool) -> RecapHero {
    let now = recapCalendar().dateComponents([.year, .month], from: Date())
    let through = s.year == now.year ? (now.month ?? 12) - 1 : 11
    guard let r = s.recap else {
        return RecapHero(months: Array(repeating: 0.3, count: 12), through: through, covers: [], images: [:], number: String(s.count),
                         unit: s.count == 1 ? "song" : "songs", lines: [], width: width, drawn: drawn, animate: animate)
    }
    let hours = Int((r.seconds / 3600).rounded())
    return RecapHero(months: r.cable.months, through: through, covers: r.cable.covers, images: s.images, number: hours.formatted(),
                     unit: hours == 1 ? "hour" : "hours", lines: ["\(r.plays.formatted()) plays", "\(r.artists.formatted()) artist\(r.artists == 1 ? "" : "s")"],
                     width: width, drawn: drawn, animate: animate)
}

private struct RecapDrawIn: View {
    let shown: RecapShown
    let width: CGFloat
    @State var drawn = false
    @Environment(\.accessibilityReduceMotion) var reduce

    var body: some View {
        recapHero(shown, width: width, drawn: drawn || reduce, animate: !reduce)
            .onAppear { DispatchQueue.main.async { drawn = true } }
    }
}

private struct RecapHeading: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(Typo.serif(44, .bold)).tracking(-1).foregroundStyle(RecapInk.cream)
            Text(subtitle).font(Typo.sans(14.5)).foregroundStyle(RecapInk.soft)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor private func recapHeading(_ s: RecapShown) -> RecapHeading {
    guard let r = s.recap else {
        return RecapHeading(title: "Your \(s.year)", subtitle: "The recap needs \(YearRecap.minimumPlays) songs played in \(s.year). So far there \(s.count == 1 ? "is" : "are") \(s.count).")
    }
    return RecapHeading(title: r.cable.name, subtitle: "Your \(s.year). The cable rises in the months you listened most.")
}

/// The picture that is saved: the name, the cable and the three strongest stories.
private struct RecapPoster: View {
    let shown: RecapShown
    let recap: YearRecap

    var body: some View {
        let best = Array((recap.cards + [recap.closing]).sorted { $0.surprise > $1.surprise }.prefix(3))
        VStack(spacing: 28) {
            recapHeading(shown).padding(.horizontal, 40)
            recapHero(shown, width: 900, drawn: true, animate: false)
            VStack(spacing: 14) {
                ForEach(Array(best.enumerated()), id: \.element.id) { i, card in
                    RecapStoryCard(card: card, image: card.path.flatMap { shown.images[$0] }, tone: i).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 40)
        }
        .padding(.vertical, 40)
        .frame(width: 900)
        .background(RecapInk.ground)
    }
}

struct RecapPage: View {
    @EnvironmentObject var m: PlayerModel
    @StateObject private var model = RecapModel()
    @StateObject private var message = Box<String?>(nil)

    var body: some View {
        GeometryReader { g in
            ScrollView { content(g.size.width) }
        }
        .background(RecapInk.ground)
        .task { model.load(store: m.library.store, fetcher: m.albumArt.fetcher) }
    }

    private func content(_ width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            header(narrow: width < 780 * CGFloat(Look.current.textScale)).padding(.horizontal, width < 760 ? 24 : 40).padding(.top, 28)
            if let t = message.v { Text(t).font(Typo.sans(12.5)).foregroundStyle(RecapInk.soft).padding(.horizontal, width < 760 ? 24 : 40) }
            if let s = model.shown {
                RecapDrawIn(shown: s, width: width).id(s.year)
                if let r = s.recap { cards(r, s.images, width: width - 48).padding(.horizontal, 24).padding(.bottom, 24) }
            } else {
                ProgressView().controlSize(.small).environment(\.colorScheme, .dark).frame(maxWidth: .infinity).padding(40)
            }
        }
        .frame(width: width, alignment: .leading)
    }

    @ViewBuilder private func header(narrow: Bool) -> some View {
        if narrow {
            VStack(alignment: .leading, spacing: 14) {
                HStack { Spacer(minLength: 0); controls }
                heading
            }
        } else {
            HStack(alignment: .top, spacing: 16) { heading; controls }
        }
    }

    @ViewBuilder private var heading: some View {
        if let s = model.shown { recapHeading(s) }
        else { RecapHeading(title: "Your \(model.year)", subtitle: "Reading what you played.") }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            yearMenu
            if model.shown?.recap != nil { saveButton }
            Button { AddonNav.shared.page = nil } label: { Image(systemName: "xmark").foregroundStyle(RecapInk.cream) }
                .buttonStyle(IconButtonStyle()).help("Close").accessibilityLabel("Close the recap")
        }
        .fixedSize()
    }

    private var yearMenu: some View {
        Menu {
            ForEach(model.years, id: \.self) { y in Button(String(y)) { message.v = nil; model.choose(y) } }
        } label: {
            Text(String(model.year)).font(Typo.sans(14.5, .bold)).foregroundStyle(RecapInk.cream)
                .padding(.horizontal, 20).frame(minHeight: 42)
                .background(Capsule().fill(Color.white.opacity(0.11)))
                .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Choose the year").accessibilityLabel("Year \(String(model.year))")
    }

    private var saveButton: some View {
        Button { save() } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle")
                Text("Save as picture")
            }
            .font(Typo.sans(14.5, .bold)).foregroundStyle(RecapInk.dark)
            .padding(.horizontal, 18).frame(minHeight: 42)
            .background(Capsule().fill(RecapInk.cream))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).help("Save the year as a picture").accessibilityLabel("Save as picture")
    }

    private func cards(_ r: YearRecap, _ images: [String: NSImage], width: CGFloat) -> some View {
        let all = r.cards + [r.closing], scale = CGFloat(Look.current.textScale)
        let columns = width >= 900 * scale ? 3 : (width >= 600 * scale ? 2 : 1)
        return VStack(spacing: 14) {
            ForEach(Array(stride(from: 0, to: all.count, by: columns)), id: \.self) { start in
                HStack(alignment: .top, spacing: 14) {
                    ForEach(start..<start + columns, id: \.self) { i in
                        if i < all.count { RecapStoryCard(card: all[i], image: all[i].path.flatMap { images[$0] }, tone: i) }
                        else { Color.clear.frame(maxWidth: .infinity).frame(height: 1) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .id(columns)
    }

    @MainActor private func save() {
        guard let s = model.shown, let r = s.recap else { return }
        let renderer = ImageRenderer(content: RecapPoster(shown: s, recap: r))
        renderer.scale = 2
        guard let image = renderer.cgImage, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { message.v = "The picture could not be made."; return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Aureon \(s.year).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try png.write(to: url, options: .atomic); message.v = "Saved." }
        catch { message.v = "Could not save: \(error.localizedDescription)" }
    }
}
