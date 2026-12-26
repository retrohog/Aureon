import SwiftUI

/// Where the plug may go and what the card says while a song is being separated. Plain values, so it can be tested.
struct KaraokePlug: Equatable {
    /// The level asked for while the song is held at Whole song.
    var wish: Double?
    /// "Not now" was chosen: live removal for the rest of this run.
    var declined = false
    /// The card was asked for with the small button.
    var asked = false
    var done = false
    /// The song seen being prepared, so that only real work ends in the Ready card.
    var worked: String?

    struct Move: Equatable { var level: Double; var prepare = false }

    enum Card: Equatable {
        case ask, unpacking, ready
        case downloading(done: Int64, total: Int64)
        case preparing(Double)
        case failed(title: String, line: String)
    }

    func holds(_ model: VoiceRemoval.Model, _ song: VoiceRemoval.Song) -> Bool {
        if model == .unavailable || declined { return false }
        switch song {
        case .ready, .unsupported: return false
        default: return true
        }
    }

    /// Whether the small button that brings the card back has anything to offer.
    func holdable(_ model: VoiceRemoval.Model, _ song: VoiceRemoval.Song) -> Bool {
        var again = self
        again.declined = false
        return again.holds(model, song)
    }

    private func starts(_ model: VoiceRemoval.Model, _ song: VoiceRemoval.Song) -> Bool {
        (wish != nil || asked) && model == .ready && song == .notPrepared
    }

    /// The person moved the plug.
    mutating func drag(to v: Double, model: VoiceRemoval.Model, song: VoiceRemoval.Song) -> Move {
        done = false
        if v == 1 { wish = nil; asked = false; return Move(level: 1) }
        guard holds(model, song) else { wish = nil; return Move(level: v) }
        wish = v
        return Move(level: 1, prepare: starts(model, song))
    }

    /// The download, the song or the track changed.
    mutating func settle(level: Double, model: VoiceRemoval.Model, song: VoiceRemoval.Song, path: String?) -> Move {
        if song != .ready { done = false }
        if !holds(model, song) {
            if song == .ready, wish != nil || asked, worked != nil, worked == path { done = true }
            let target = wish ?? level
            wish = nil; asked = false; worked = nil
            return Move(level: target)
        }
        if wish == nil, level != 1 { wish = level }          // the next song, with the plug already away from Whole song
        if case .preparing = song, wish != nil || asked { worked = path }
        return Move(level: wish == nil ? level : 1, prepare: starts(model, song))
    }

    mutating func notNow(level: Double) -> Move {
        let target = wish ?? level
        declined = true; wish = nil; asked = false
        return Move(level: target)
    }

    mutating func ask(level: Double, model: VoiceRemoval.Model, song: VoiceRemoval.Song) -> Move {
        declined = false; asked = true
        if level != 1, holds(model, song) { wish = level }
        return Move(level: wish == nil ? level : 1, prepare: starts(model, song))
    }

    mutating func cancel() { wish = nil; asked = false; worked = nil }

    /// Leaving the page: only "Not now" lasts.
    mutating func leave() { cancel(); done = false }

    func card(model: VoiceRemoval.Model, song: VoiceRemoval.Song) -> Card? {
        if model == .unavailable { return nil }
        if done, song == .ready { return .ready }
        guard wish != nil || asked else { return nil }
        switch model {
        case .unavailable: return nil
        case .missing: return .ask
        case let .downloading(done, total): return .downloading(done: done, total: total)
        case .unpacking: return .unpacking
        case let .failed(f): return Self.card(for: f)
        case .ready:
            switch song {
            case let .preparing(p): return .preparing(p)
            case let .failed(why): return .failed(title: "That did not work", line: why)
            case .notPrepared, .ready, .unsupported: return nil
            }
        }
    }

    private static func card(for f: VoiceRemoval.Failure) -> Card {
        switch f {
        case .offline: .failed(title: "No internet", line: "Connect, then try again.")
        case let .noSpace(needed): .failed(title: "Not enough space", line: needed > 0 ? "Free up about \(sizeText(needed)), then try again." : "Free up some space, then try again.")
        case .damaged: .failed(title: "The download is damaged", line: "Try again to fetch it once more.")
        case let .other(why): .failed(title: "That did not work", line: why)
        }
    }

    static func sizeText(_ bytes: Int64) -> String {
        let mb = (Double(max(0, bytes)) / 1_000_000).rounded()
        return mb < 1000 ? "\(Int(mb)) MB" : String(format: "%.1f GB", mb / 1000)
    }
}

/// The full card where it fits beside the words, otherwise one line above the cable.
enum KaraokeCardForm: Equatable {
    case card, line
    static let width: CGFloat = 350
    static let height: CGFloat = 212
    static func of(width: CGFloat, height: CGFloat, scale: CGFloat) -> KaraokeCardForm {
        width >= 780 && height >= Self.height * max(1, scale) + 8 ? .card : .line
    }
}

/// Holds the plug's state for the run of the app and passes its moves on to the player.
@MainActor
final class KaraokePlugStore: ObservableObject {
    static let shared = KaraokePlugStore()
    @Published private(set) var plug = KaraokePlug()
    /// The next change of level is the app's own, so the plug slides to it.
    @Published private(set) var slides = false
    private var voice: VoiceRemoval { .shared }

    func drag(to v: Double, _ m: PlayerModel) {
        apply(m, slide: false) { $0.drag(to: v, model: voice.model, song: voice.song) }
    }
    func settle(_ m: PlayerModel) {
        apply(m) { $0.settle(level: Double(m.vocalLevel), model: voice.model, song: voice.song, path: m.focusItem?.path) }
    }
    func notNow(_ m: PlayerModel) { apply(m) { $0.notNow(level: Double(m.vocalLevel)) } }
    func ask(_ m: PlayerModel) { apply(m) { $0.ask(level: Double(m.vocalLevel), model: voice.model, song: voice.song) } }

    func cancel() {
        change { $0.cancel() }
        if case .downloading = voice.model { voice.cancelDownload() } else { voice.cancelPreparing() }
    }
    func retry() {
        if case .failed = voice.model { voice.download() } else { voice.prepare() }
    }
    func dismiss() { change { $0.done = false } }
    func leave() { change { $0.leave() } }

    private func change(_ edit: (inout KaraokePlug) -> Void) {
        var next = plug
        edit(&next)
        if next != plug { plug = next }
    }

    private func apply(_ m: PlayerModel, slide: Bool = true, _ step: (inout KaraokePlug) -> KaraokePlug.Move) {
        var move = KaraokePlug.Move(level: Double(m.vocalLevel))
        change { move = step(&$0) }
        // only real changes reach the player: each one replaces the audio already buffered
        if m.vocalLevel != Float(move.level) {
            slides = slide
            m.vocalLevel = Float(move.level)
        } else if !slide { slides = false }
        if move.prepare { voice.prepare() }
    }
}

/// The card, or its one-line form.
struct KaraokeVoiceCard: View {
    @EnvironmentObject var m: PlayerModel
    @ObservedObject var voice = VoiceRemoval.shared
    @ObservedObject var store = KaraokePlugStore.shared
    @ObservedObject var waveforms = WaveformStore.shared
    let card: KaraokePlug.Card
    let form: KaraokeCardForm

    var body: some View {
        Group {
            if form == .card { full } else { line }
        }
        .foregroundStyle(.white)
        .background(RoundedRectangle(cornerRadius: Metrics.radius(20), style: .continuous).fill(karaokeInk.opacity(0.62)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .task(id: card == .ready) {
            guard card == .ready else { return }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { store.dismiss() }
        }
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(Typo.face(Typo.sized(17), .bold)).lineLimit(1)
                Spacer(minLength: 8)
                if let percent { Text(percent).font(Typo.face(Typo.sized(14), .bold)) }
            }
            Text(detail).font(Typo.sans(13.5)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            waves
            Spacer(minLength: 4)
            if let fraction { bar(fraction) }
            buttons.frame(minHeight: 30)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(width: KaraokeCardForm.width)
        .frame(minHeight: KaraokeCardForm.height)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var line: some View {
        HStack(spacing: 10) {
            Text(title).font(Typo.face(Typo.sized(14), .bold)).lineLimit(1).layoutPriority(1)
            Text(percent ?? detail).font(Typo.sans(13)).lineLimit(1).help(detail)
            Spacer(minLength: 4)
            buttons
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var waves: some View {
        let split: Bool
        switch card {
        case .preparing, .ready: split = true
        default: split = false
        }
        let path = m.focusItem?.path
        let joined = waveforms.overview(path)?.columns(KaraokeWaves.slices).map(\.rms) ?? []
        return KaraokeWaves(columns: split ? voice.columns : [], joined: joined, faint: !split)
            .equatable()
            .frame(height: 80)
            .overlay(alignment: .topTrailing) { if split { tag("voice", CableMark.orange.color).offset(y: -8) } }
            .overlay(alignment: .bottomTrailing) { if split { tag("music", .white).offset(y: 4) } }
            .accessibilityHidden(true)
            .onAppear { waveforms.request(path) }
            .onChangeCompat(of: path) { _, p in waveforms.request(p) }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(Typo.face(Typo.sized(12), .bold)).foregroundStyle(color)
    }

    private func bar(_ fraction: Double) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(CableMark.gold.color).frame(width: g.size.width * fraction)
            }
        }
        .frame(height: 6).padding(.bottom, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Download progress")
        .accessibilityValue("\(Int(fraction * 100)) per cent")
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 10) {
            switch card {
            case .ask:
                pill("Download", main: true) { voice.download() }
                pill("Not now") { store.notNow(m) }
            case .downloading, .preparing: pill("Cancel") { store.cancel() }
            case .unpacking: EmptyView()
            case .ready: pill("Done", main: true) { store.dismiss() }
            case .failed:
                pill("Try again", main: true) { store.retry() }
                pill("Not now") { store.notNow(m) }
            }
        }
    }

    private func pill(_ title: String, main: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Typo.face(Typo.sized(13.5), .bold)).foregroundStyle(main ? karaokeInk : .white).lineLimit(1).fixedSize()
                .padding(.horizontal, 16).frame(minHeight: 30)
                .background(Capsule().fill(main ? karaokeCream : .white.opacity(0.16))).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var title: String {
        switch card {
        case .ask: "Cleaner voice removal"
        case .downloading: "Downloading"
        case .unpacking: "Unpacking"
        case .preparing: "Preparing this song"
        case .ready: "Ready"
        case let .failed(title, _): title
        }
    }

    private var detail: String {
        switch card {
        case .ask: "A one-time download, about \(KaraokePlug.sizeText(voice.downloadSize))."
        case let .downloading(done, total): "\(KaraokePlug.sizeText(done)) of about \(KaraokePlug.sizeText(total))"
        case .unpacking: "Almost there."
        case .preparing: store.plug.wish.map { "Then the plug moves to \(KaraokeFill.spoken($0))." } ?? "This takes a moment, once for each song."
        case .ready: "Saved. Next time is instant."
        case let .failed(_, line): line
        }
    }

    private var percent: String? {
        if case let .preparing(p) = card { return "\(Int(min(1, max(0, p)) * 100))%" }
        return nil
    }

    private var fraction: Double? {
        if case let .downloading(done, total) = card { return total > 0 ? min(1, max(0, Double(done) / Double(total))) : 0 }
        return nil
    }
}

/// Voice above and music below for the slices already separated, one wave in the middle for the rest.
private struct KaraokeWaves: View, Equatable {
    static let slices = VoiceRemoval.columnCount
    let columns: [VoiceRemoval.Column]
    let joined: [Float]
    let faint: Bool

    var body: some View {
        Canvas { c, size in
            let pitch = size.width / CGFloat(Self.slices), mid = size.height / 2
            func height(_ v: Float) -> CGFloat { 3 + 17 * CGFloat(min(1, max(0, v))) }
            func stroke(_ i: Int, _ y: CGFloat, _ h: CGFloat, _ color: Color) {
                let x = (CGFloat(i) + 0.5) * pitch
                c.stroke(Path { $0.move(to: CGPoint(x: x, y: y - h / 2)); $0.addLine(to: CGPoint(x: x, y: y + h / 2)) },
                         with: .color(color), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
            for i in 0..<Self.slices {
                if i < columns.count {
                    stroke(i, mid - size.height * 0.27, height(columns[i].voice), CableMark.orange.color)
                    stroke(i, mid + size.height * 0.27, height(columns[i].music), karaokeCream)
                } else {
                    stroke(i, mid, i < joined.count ? height(joined[i]) : 6, karaokeCream.opacity(faint ? 0.35 : 0.5))
                }
            }
        }
    }
}

/// Settings → Now Playing → Lyrics: the space the voice removal takes.
struct VoiceRemovalSettingsRow: View {
    @ObservedObject private var voice = VoiceRemoval.shared
    @State private var kept: Int64 = 0

    var body: some View {
        if voice.model != .unavailable {
            VStack(alignment: .leading, spacing: 8) {
                Text("Cleaner voice removal").font(Typo.sans(14))
                row("Download", voice.model == .ready ? voice.downloadSize : 0, label: "Remove the voice removal download") { voice.removeModel() }
                row("Saved songs", kept, label: "Remove saved songs") { voice.removeKeptVoices(); kept = voice.keptBytes }
            }
            .onAppear { kept = voice.keptBytes }
        }
    }

    private func row(_ title: String, _ bytes: Int64, label: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 16) {
            Text("\(title): \(KaraokePlug.sizeText(bytes))").font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary)
            Spacer(minLength: 8)
            Button("Remove", action: remove).disabled(bytes <= 0).accessibilityLabel(label)
        }
    }
}
