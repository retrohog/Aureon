import SwiftUI
import AppKit
import UniformTypeIdentifiers

// The listening report: what was played, from the log on this Mac. It can be saved as a picture; nothing is sent anywhere.

@MainActor
final class ReportModel: ObservableObject {
    @Published private(set) var years: [Int] = []
    @Published var year = Calendar.current.component(.year, from: Date()) { didSet { if year != oldValue { build() } } }
    @Published private(set) var report = ListeningReport()
    @Published private(set) var loaded = false
    private var entries: [PlayLogEntry] = []
    private var tracks: [String: TrackDTO] = [:]

    func load(store: LibraryStore?) {
        Task {
            let data = await Task.detached(priority: .userInitiated) { () -> ([PlayLogEntry], [String: TrackDTO]) in
                let e = PlayLog.shared.entries()
                return (e, store?.tracks(paths: Array(Set(e.map(\.path)))) ?? [:])
            }.value
            entries = data.0; tracks = data.1
            let current = Calendar.current.component(.year, from: Date())
            years = Array(Set(ListeningReport.years(entries) + [current])).sorted(by: >)
            loaded = true
            build()
        }
    }

    private func build() { report = ListeningReport.make(entries, year: year, tracks: tracks) }
}

/// The report itself, drawn both on screen and into the saved picture.
struct ReportCard: View {
    let report: ListeningReport
    let year: Int

    private var sinceText: String {
        guard let d = report.since else { return "Counting starts with the next song you play." }
        return "Counted on this Mac from \(d.formatted(.dateTime.day().month(.wide).year()))."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Listening in \(String(year))").font(Typo.serif(34, .medium))
                Text(sinceText).font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary)
            }
            HStack(spacing: 40) {
                figure(String(format: "%.1f", report.seconds / 3600), "hours")
                figure(String(report.plays), "plays")
                if let h = report.busiestHour { figure(String(format: "%02d:00", h), "busiest hour") }
            }
            HStack(alignment: .top, spacing: 24) {
                list("Artists", report.artists)
                list("Albums", report.albums)
                list("Songs", report.songs)
            }
            HStack(alignment: .top, spacing: 24) {
                shares("Format", report.formats)
                shares("Resolution", report.resolutions)
                hourChart
            }
        }
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Typo.serif(28, .medium)).monospacedDigit()
            Text(label).font(Typo.sans(12)).foregroundStyle(Brand.inkSecondary)
        }
    }

    private func list(_ title: String, _ rows: [ListeningReport.Top]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Typo.sans(14, .semibold))
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(String(i + 1)).font(Typo.mono(11)).foregroundStyle(Brand.inkTertiary).frame(width: 16, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.name).font(Typo.sans(12.5)).lineLimit(1)
                        Text((r.detail.isEmpty ? "" : r.detail + " · ") + "\(r.plays) play\(r.plays == 1 ? "" : "s")").font(Typo.sans(10.5)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shares(_ title: String, _ rows: [ListeningReport.Share]) -> some View {
        let total = max(1, rows.reduce(0) { $0 + $1.seconds })
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Typo.sans(14, .semibold))
            ForEach(rows.prefix(6)) { r in
                let part = r.seconds / total
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.name + " " + String(Int((part * 100).rounded())) + "%").font(Typo.sans(11.5))
                    Capsule().fill(Brand.accent).frame(width: max(2, 180 * CGFloat(part)), height: 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hourChart: some View {
        let most = max(1, report.hours.max() ?? 1)
        return VStack(alignment: .leading, spacing: 8) {
            Text("By hour").font(Typo.sans(14, .semibold))
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<24, id: \.self) { h in
                    RoundedRectangle(cornerRadius: 1).fill(Brand.accent).frame(width: 8, height: max(2, 60 * CGFloat(report.hours[h] / most)))
                }
            }.frame(height: 60, alignment: .bottom)
            HStack { Text("00"); Spacer(); Text("12"); Spacer(); Text("23") }.font(Typo.mono(10)).foregroundStyle(Brand.inkTertiary).frame(width: 238)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ReportPage: View {
    @EnvironmentObject var m: PlayerModel
    @StateObject private var model = ReportModel()
    @StateObject private var message = Box<String?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            controls
            if let t = message.v { Note(text: t) }
            if !model.loaded { ProgressView().controlSize(.small) }
            else {
                ReportCard(report: model.report, year: model.year)
                if model.report.plays == 0 { Note(text: "Nothing is logged for \(String(model.year)) yet.") }
                Note(text: "Everything stays on this Mac. Songs heard for less than ten seconds, radio and the DJ decks are not counted.")
            }
        }
        .task { model.load(store: m.library.store) }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if model.years.count > 1 {
                SegmentedChoice(selection: $model.year, items: Array(model.years.prefix(5))) { String($0) }.frame(maxWidth: 360)
            }
            Spacer(minLength: 0)
            RuleButton(title: "Your year", symbol: "calendar") { AddonNav.shared.open(.recap, m) }
            RuleButton(title: "Save as picture…", symbol: "square.and.arrow.down") { export() }.disabled(model.report.plays == 0)
        }
    }

    @MainActor private func export() {
        let card = ReportCard(report: model.report, year: model.year).padding(36).frame(width: 960).foregroundStyle(Brand.ink).background(Brand.canvas)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2
        guard let image = renderer.cgImage, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { message.v = "The picture could not be made."; return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Aureon listening \(model.year).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try png.write(to: url, options: .atomic); message.v = "Saved." }
        catch { message.v = "Could not save: \(error.localizedDescription)" }
    }
}
