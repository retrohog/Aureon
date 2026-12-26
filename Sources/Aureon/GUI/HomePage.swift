import SwiftUI

/// The landing page: a greeting for the time of day, a mix made from the time and from what you play (a new one every launch), chips to narrow it, quick
/// picks and shelves of albums.
struct HomePage: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var art: AlbumArt
    @EnvironmentObject var radio: RadioModel
    @Environment(\.chromeInset) private var inset
    @EnvironmentObject private var chrome: ChromeState
    @EnvironmentObject private var home: HomeModel

    var body: some View {
        let l = m.library
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if l.stats.tracks == 0 { empty } else { mixContent }
            }
            .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .underChrome(chrome, inset: inset)
        .background(alignment: .top) {
            // the Paper page has no edge of its own, so its tint starts from nothing
            let tint = m.hero.palette.accent.color.opacity(m.layout.coverTint ? (m.theme.hasCapsuleBar ? 0.12 : 0.22) : 0)
            LinearGradient(colors: m.theme.hasCapsuleBar ? [.clear, tint, .clear] : [tint, .clear], startPoint: .top, endPoint: .bottom).frame(height: 300).allowsHitTesting(false)
        }
        .onAppear { home.load(l.store, stats: l.stats) }
        .onChangeCompat(of: l.stats) { _, s in home.load(l.store, stats: s) }
    }

    @ViewBuilder private var mixContent: some View {
        if let mix = home.mix {
            let quick = Array(home.visibleQuick().prefix(8)), shelves = home.visibleShelves()
            let sections = m.layout.homeSections(mix: shelves.map(\.shelf.id))
            if m.layout.greeting { header(mix) }
            if m.layout.moodChips {
                HStack(spacing: 8) {
                    ForEach(HomeFilter.allCases) { f in PillChip(title: f.title, on: home.filter == f) { withAnimation(Motion.touch) { home.filter = f } } }
                }.padding(.top, m.layout.greeting ? 18 : 0)
            }
            RecapHomeCard()
            ForEach(sections) { section in
                switch section {
                case .quick:
                    if !quick.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                            ForEach(quick) { QuickTile(album: $0) }
                        }.padding(.top, 18)
                    }
                case .stations:
                    if !radio.favorites.isEmpty { stations.padding(.top, 26) }
                default:
                    if let s = shelves.first(where: { $0.shelf.id == section.rawValue }) { HomeShelfView(shelf: s.shelf, items: s.items).padding(.top, 26) }
                }
            }
            if sections.isEmpty {
                Text("Every section of Home is switched off. Turn some on in Customise.").font(Typo.callout).foregroundStyle(Brand.inkSecondary).padding(.top, 32)
            } else if quick.isEmpty && shelves.isEmpty {
                Text("Nothing in this mix matches “\(home.filter.title)” yet. Try another chip, or press Refresh mix.").font(Typo.callout).foregroundStyle(Brand.inkSecondary).padding(.top, 32)
            }
        } else {
            ProgressView().controlSize(.small).padding(.top, 40)
        }
    }

    private func header(_ mix: HomeMix) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text(mix.greeting).font(Typo.title(44)).tracking(-0.5).lineLimit(1)
                HStack(spacing: 8) {
                    Circle().fill(Brand.accent).frame(width: 7, height: 7)
                    Text(mix.why).font(Typo.sans(14.5)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: 16)
            HStack(spacing: 8) {
                Button { withAnimation(Motion.glide) { home.refreshMix(m.library.store) } } label: { Label("Refresh mix", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(OutlinePillStyle())
                Button { home.showReasons.toggle() } label: { Text("Why these?") }
                    .buttonStyle(OutlinePillStyle())
                    .windowPopover(isPresented: $home.showReasons, edge: .bottom) { reasons(mix) }
            }
        }
    }

    private func reasons(_ mix: HomeMix) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Why these").font(Typo.serif(16, .medium))
            ForEach(mix.reasons, id: \.self) { r in
                HStack(alignment: .top, spacing: 8) { Circle().fill(Brand.accent).frame(width: 6, height: 6).padding(.top, 6); Text(r).font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true) }
            }
            Text("Everything is worked out on this Mac from your own library and plays. Nothing is sent anywhere.").font(Typo.sans(12)).foregroundStyle(Brand.inkTertiary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(width: 320).background(Brand.canvas).foregroundStyle(Brand.ink)
    }

    private var stations: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("Your stations").font(Typo.serif(22, .medium)); Spacer(); Button("Show all") { radio.section = .favorites; m.tab = .radio }.buttonStyle(.plain).foregroundStyle(Brand.inkSecondary).font(Typo.sans(13)) }
            ScrollView(.horizontal, showsIndicators: false) { HStack(alignment: .top, spacing: 16) { ForEach(radio.favorites) { StationCard(station: $0).frame(width: 140) } }.padding(.bottom, 4) }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Listen without compromise").font(Typo.title(44)).tracking(-0.5)
            Text("Bit-perfect playback from your own library or from radio stations around the world. Add a folder of music and Home fills with a mix for the time of day.").font(Typo.sans(15)).foregroundStyle(Brand.inkSecondary).frame(maxWidth: 560, alignment: .leading)
            HStack(spacing: 8) {
                Button { chooseFolder() } label: { Label("Add folder", systemImage: "folder.badge.plus") }.buttonStyle(.solid).controlSize(.large)
                Button { m.tab = .radio } label: { Label("Browse radio", systemImage: "dot.radiowaves.left.and.right") }.buttonStyle(.rule).controlSize(.large)
            }
        }.padding(.top, 24)
    }

    private func chooseFolder() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true
        p.message = "Choose the folder(s) that contain your music"
        DispatchQueue.main.async { if p.runModal() == .OK { p.urls.forEach { m.library.addFolder($0) } } }
    }
}

/// A pill with a hairline outline and no fill: the secondary actions beside a title.
struct OutlinePillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration) }
    private struct Inner: View {
        let configuration: Configuration
        @StateObject private var hover = Box(false)
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label.font(Typo.sans(13, .medium)).labelStyle(.titleAndIcon)
                .foregroundStyle(Brand.ink.opacity(enabled ? 1 : 0.4))
                .padding(.horizontal, 16).frame(height: Metrics.pillHeight)
                .background(Capsule().fill(Brand.ink.opacity(configuration.isPressed ? 0.12 : (hover.v ? 0.07 : 0))))
                .overlay(Capsule().strokeBorder(Brand.ink.opacity(0.22), lineWidth: 1))
                .contentShape(Capsule())
                .animation(Motion.touch, value: hover.v)
                .onHover { hover.v = $0 }
        }
    }
}

/// A quick pick: a 56-point row on a raised plate, the cover at its left, the title beside it. A click opens the album; the play button appears under the pointer.
struct QuickTile: View {
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var art: AlbumArt
    let album: ReleaseDTO
    @StateObject private var hover = Box(false)

    var body: some View {
        let info = art.info[album.id]
        HStack(spacing: 12) {
            CoverView(image: info?.image, palette: ArtPalette.fallback(seed: album.title), corner: 0, symbol: "music.note").frame(width: 56, height: 56)
            Text(album.title).font(Typo.sans(14.5)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            if hover.v {
                Button { if let s = m.library.store { m.library.onReplace?(s.tracks(releaseID: album.id)) } } label: {
                    Image(systemName: "play.fill").font(Typo.sans(13)).foregroundStyle(Brand.onAccent).frame(width: 32, height: 32).background(Circle().fill(Brand.accent))
                }.buttonStyle(.plain).padding(.trailing, 10).transition(.opacity)
            }
        }
        .frame(height: 56)
        .background(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).fill(hover.v ? Brand.ink.opacity(0.12) : Brand.tile))
        .clipShape(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { m.tab = .albums; m.library.selectedID = album.id }
        .onHover { h in withAnimation(Motion.touch) { hover.v = h } }
        .onAppear { art.load(album) }
        .accessibilityElement(children: .combine).accessibilityLabel(album.title).accessibilityAddTraits(.isButton)
    }
}

/// A shelf: a title with its explanation, "Show all", and one row of covers that fills the width.
struct HomeShelfView: View {
    @EnvironmentObject var m: PlayerModel
    let shelf: HomeShelf
    let items: [ReleaseDTO]
    @StateObject private var hover = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(shelf.title).font(Typo.serif(22, .medium)).tracking(-0.2).lineLimit(1)
                    Text(shelf.sub).font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
                }
                Spacer()
                Button("Show all") { m.tab = .albums }.buttonStyle(.plain).font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary)
            }
            let row = ShelfRow(minCell: 150 * Look.current.density.cover * CGFloat(m.layout.homeCover) + 20)
            row {
                ForEach(items) { a in AlbumCard(album: a) { m.tab = .albums; m.library.selectedID = a.id } }
            }
            .background(alignment: .top) {
                if m.theme.hasFrontPanel { GeometryReader { g in WoodBoard().frame(height: 6).offset(y: row.cell(g.size.width)) } }
            }
            .clipped()
        }
    }
}

/// One row of equal cells that fills the width: as many as fit at `minCell`, the rest placed out of sight (and clipped).
struct ShelfRow: Layout {
    var minCell: CGFloat
    var gap: CGFloat = 16

    private func columns(_ width: CGFloat) -> Int {
        let w = width.isFinite ? width : 800                  // an unbounded proposal (measuring) gets a usual width
        return max(2, Int((w + gap) / (minCell + gap)))
    }
    func cell(_ width: CGFloat) -> CGFloat { let n = CGFloat(columns(width)); return (width - gap * (n - 1)) / n }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 800, n = columns(width), w = (width - gap * CGFloat(n - 1)) / CGFloat(n)
        let h = subviews.prefix(n).map { $0.sizeThatFits(ProposedViewSize(width: w, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let n = columns(bounds.width), w = (bounds.width - gap * CGFloat(n - 1)) / CGFloat(n)
        for (i, sv) in subviews.enumerated() {
            let x = i < n ? bounds.minX + CGFloat(i) * (w + gap) : bounds.maxX + 400
            sv.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: w, height: nil))
        }
    }
}

/// A door to another page, as a glass tile: the tint lives only in the symbol and a faint glow on hover.
struct PromoTile: View {
    let title: String
    let subtitle: String
    let symbol: String
    var tint: Color = Brand.accent
    let action: () -> Void
    @StateObject private var hover = Box(false)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.radius(16), style: .continuous)
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(Typo.sans(21, .medium)).symbolRenderingMode(.monochrome).foregroundStyle(tint)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(tint.opacity(0.14)))
                    .overlay(Circle().strokeBorder(tint.opacity(0.32), lineWidth: 0.8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.serif(17, .regular)).tracking(-0.2)
                    Text(subtitle).font(Typo.sans(12)).foregroundStyle(Brand.inkSecondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(Typo.sans(12, .semibold)).foregroundStyle(Brand.inkTertiary).offset(x: hover.v ? 2 : 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity).frame(height: 96)
            .contentShape(shape)
            .glassSurface(shape, tint: hover.v ? tint.opacity(0.07) : nil)
            .scaleEffect(hover.v ? 1.01 : 1)
        }
        .buttonStyle(.plain).onHover { h in withAnimation(.easeOut(duration: 0.14)) { hover.v = h } }
        .accessibilityLabel(title).accessibilityHint(subtitle)
    }
}

// MARK: - Settings

/// Every setting by name, so the search at the top of Settings can find one and jump to its section.
struct SettingsIndexItem: Identifiable, Equatable {
    var id: String { title + "|" + section.rawValue }
    let title: String
    let section: SettingsSection
    var words = ""
}

enum SettingsIndex {
    static let items: [SettingsIndexItem] = [
        .init(title: "Mode: Dark, Light or Auto", section: .appearance, words: "theme day night appearance system"),
        .init(title: "Pure black", section: .appearance, words: "amoled oled black"),
        .init(title: "Colour", section: .appearance, words: "theme family amoled graphite midnight ocean forest mint plum violet rose ember cocoa dune slate receiver hi-fi amber"),
        .init(title: "Brightness", section: .appearance, words: "lighter darker surfaces"),
        .init(title: "Player bar", section: .appearance, words: "hi-fi hifi receiver player bar style simple classic retro meters needle knob dial standard"),
        .init(title: "Accent colour", section: .appearance, words: "highlight"),
        .init(title: "Density", section: .appearance, words: "compact comfortable spacing"),
        .init(title: "Font", section: .appearance, words: "family typeface figtree system weight light regular medium"),
        .init(title: "Text size", section: .appearance, words: "scale larger smaller"),
        .init(title: "Backdrop", section: .appearance, words: "flat soft album starlight stars background"),
        .init(title: "Page transitions", section: .appearance, words: "fade motion animation"),
        .init(title: "Scroll to change volume", section: .appearance, words: "wheel trackpad"),
        .init(title: "Launch animation", section: .appearance, words: "splash start"),
        .init(title: "Now Playing layout", section: .nowPlaying, words: "geek mode vu meters stage classic full-bleed carousel chillax poster turntable vinyl record tonearm"),
        .init(title: "Lyrics: show, size, timing, lookup", section: .nowPlaying, words: "words karaoke offset lrc online"),
        .init(title: "Add to playlist button", section: .nowPlaying, words: "heart"),
        .init(title: "Credits under the artist", section: .nowPlaying, words: "composer producer conductor"),
        .init(title: "Signal path and format tags", section: .nowPlaying, words: "lossless hi-res quality"),
        .init(title: "Hide the controls when the pointer rests", section: .nowPlaying, words: "idle fade top bar"),
        .init(title: "Seek bar", section: .nowPlaying, words: "waveform line scrubber progress"),
        .init(title: "Customise the window: sidebar, Home, player bar, corners", section: .appearance, words: "layout arrange sidebar columns volume slider hide move"),
        .init(title: "Mini player: form", section: .miniPlayer, words: "bar strip card popover"),
        .init(title: "Mini player: background and opacity", section: .miniPlayer, words: "solid gradient blur transparent"),
        .init(title: "Mini player: keep on top, every desktop, remember place", section: .miniPlayer, words: "float pin spaces"),
        .init(title: "Hide the Aureon window while the mini player is open", section: .miniPlayer, words: "swap"),
        .init(title: "Menu bar player", section: .miniPlayer, words: "status item popover logo title"),
        .init(title: "Notch player", section: .miniPlayer, words: "island pill top of screen"),
        .init(title: "Notch glow", section: .miniPlayer, words: "light edge halo song line colour"),
        .init(title: "Full screen looks", section: .fullScreen, words: "screensaver visualiser lights city words needles"),
        .init(title: "Full screen: start by itself", section: .fullScreen, words: "idle screen saver minutes"),
        .init(title: "Pages in the rail", section: .sidebar, words: "sidebar hide show reorder"),
        .init(title: "Layout: Normal or DJ console", section: .general, words: "decks mixer"),
        .init(title: "Run setup again", section: .general, words: "welcome first launch"),
        .init(title: "Volume safety", section: .general, words: "ceiling limit headphones"),
        .init(title: "Artwork and covers online", section: .general, words: "fetch portraits"),
        .init(title: "Look up missing lyrics online", section: .general, words: "lrclib"),
        .init(title: "Resume where you left off", section: .startup, words: "restore queue paused playing ask fresh"),
        .init(title: "What is remembered", section: .startup, words: "queue page window output scroll position"),
        .init(title: "Reset window size", section: .startup, words: "display"),
        .init(title: "MIDI controllers", section: .midi, words: "learn ddj nanokontrol"),
        .init(title: "Last.fm", section: .connect, words: "scrobble"),
        .init(title: "ListenBrainz", section: .connect, words: "scrobble token"),
        .init(title: "Discord presence", section: .connect, words: "rich presence"),
        .init(title: "Remote control", section: .connect, words: "daemon companion pair"),
        .init(title: "Cloud storage", section: .cloud, words: "s3 b2 backblaze r2 wasabi minio bucket"),
        .init(title: "Music servers", section: .cloud, words: "navidrome subsonic lyrion lms jellyfin plex"),
        .init(title: "Share this library with a phone", section: .cloud, words: "bridge companion local network sharing key"),
        .init(title: "Quiet mode and system optimisation", section: .system, words: "scheduling helper power"),
        .init(title: "Freeze recorder", section: .system, words: "stall hang"),
        .init(title: "Hardware path diagnostics", section: .system, words: "exclusive integer rates dac"),
    ]

    /// The settings whose name, section or keywords contain every word of the query.
    static func search(_ query: String) -> [SettingsIndexItem] {
        let words = query.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard !words.isEmpty else { return [] }
        return items.filter { item in
            let hay = (item.title + " " + item.section.rawValue + " " + item.words).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }
}

struct SettingsPage: View {
    @EnvironmentObject var m: PlayerModel
    @StateObject private var query = Box("")

    /// The pages the listener hid from the rail that live here instead.
    private var hiddenPages: [Tab] { m.sidebar.hiddenTabs.filter { [.audio, .dsp, .deepDive, .rip, .convert].contains($0) } }
    private var currentID: String { m.settingsPage.map { "p:" + $0.rawValue } ?? "s:" + m.settingsSection.rawValue }
    private func choose(_ section: SettingsSection) { m.settingsPage = nil; m.settingsSection = section }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            master.frame(width: 226)
            detail
        }
    }

    private var master: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary)
                TextField("Search settings", text: $query.v).textFieldStyle(.plain).font(Typo.sans(14))
                if !query.v.isEmpty { Button { query.v = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Brand.inkTertiary) }.buttonStyle(.plain).accessibilityLabel("Clear the search") }
            }
            .padding(.horizontal, 14).frame(height: 38).background(RoundedRectangle(cornerRadius: Metrics.radius(12), style: .continuous).fill(Brand.panel2)).padding(.bottom, 8)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    if query.v.trimmingCharacters(in: .whitespaces).isEmpty {
                        ForEach(SettingsGroup.allCases) { g in
                            Text(g.rawValue).microLabel().foregroundStyle(Brand.inkTertiary).padding(.horizontal, 14).padding(.top, g == .look ? 2 : 14).padding(.bottom, 4)
                            ForEach(g.sections) { sec in row(sec.rawValue, icon: sec.icon, on: currentID == "s:" + sec.rawValue) { choose(sec) } }
                        }
                        if !hiddenPages.isEmpty {
                            Text("Pages you hid").microLabel().foregroundStyle(Brand.inkTertiary).padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 4)
                            ForEach(hiddenPages, id: \.self) { t in row(t.rawValue, icon: t.icon, on: currentID == "p:" + t.rawValue) { m.settingsPage = t } }
                        }
                    } else {
                        let found = SettingsIndex.search(query.v)
                        if found.isEmpty { Text("No setting has that name.").font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary).padding(.horizontal, 14).padding(.top, 8) }
                        ForEach(found) { item in
                            Button { choose(item.section); query.v = "" } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title).font(Typo.sans(13.5)).foregroundStyle(Brand.ink).lineLimit(2)
                                    Text(item.section.rawValue).font(Typo.sans(11.5)).foregroundStyle(Brand.inkTertiary)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("\(item.title), \(item.section.rawValue)")
                        }
                    }
                }
            }
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.top, 20).padding(.bottom, 16)
    }

    /// One row of the menu: the same height everywhere, the chosen one on a raised plate.
    private func row(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(TabMotion.animation) { action() } } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(Typo.sans(14)).frame(width: 20)
                Text(title).font(Typo.sans(14, on ? .medium : .regular)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).frame(height: 38)
            .foregroundStyle(on ? Brand.ink : Brand.inkSecondary)
            .background(RoundedRectangle(cornerRadius: Metrics.radius(12), style: .continuous).fill(on ? Brand.panel2 : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var detail: some View {
        if let t = m.settingsPage, m.sidebar.isHidden(t) {
            PageScaffold(title: t.rawValue) {
                switch t {
                case .audio: AudioTab()
                case .dsp: DSPTab()
                case .deepDive: DeepDiveTab()
                default:
                    Card(title: t.rawValue, subtitle: "Hidden from the pages") { Button("Open \(t.rawValue)") { m.djMode = false; m.tab = t } }
                }
            }
        } else if m.settingsSection == .cloud {
            CloudPage().id(m.settingsSection)
        } else {
            PageScaffold(title: m.settingsSection.rawValue, subtitle: nil, trailing: { if m.settingsSection == .appearance, m.look != LookSettings.defaults { resetLook } }) {
                switch m.settingsSection {
                case .general: VStack(spacing: 16) { GeneralSettings(); SystemSettingsCards(); SoulseekSettingsCard() }
                case .appearance: AppearanceSettings()
                case .nowPlaying: NowPlayingSettings()
                case .miniPlayer: MiniPlayerSettings()
                case .fullScreen: FullScreenSettings()
                case .startup: StartupSettings()
                case .sidebar: SidebarSettings()
                case .connect: ConnectTab()
                case .midi: MIDIPage()
                case .cloud: EmptyView()
                case .system: DiagnosticsTab()
                }
            }
            .id(m.settingsSection)
        }
    }

    private var resetLook: some View {
        HStack(spacing: 6) {
            Circle().fill(Brand.accent).frame(width: 6, height: 6)
            Text("Changed from default ·").font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary)
            Button("Reset page") { withAnimation(Motion.glide) { m.look = LookSettings() } }.buttonStyle(.plain).font(Typo.sans(13, .medium)).foregroundStyle(Brand.accentText)
        }
    }
}

/// Appearance: a live preview of the look on top, then the themes and everything that changes how the interface looks. The preview and the changes
/// show at once; nothing here keeps running when the page is closed.
struct AppearanceSettings: View {
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        VStack(spacing: 16) {
            preview
            Card(title: "Window", subtitle: "Move and hide the sidebar, the sections of Home and the buttons of the player bar, and keep whole layouts") {
                Button("Customise the window") { if !m.customising { m.toggleCustomise() } }.buttonStyle(.rule)
            }
            Card(title: "Theme", subtitle: "Colours for the whole app") { ThemePicker() }
            Card(title: "Player bar", subtitle: "Standard follows your theme. Simple and Hi-fi work with every theme") { BarStyleChoice() }
            Card(title: "Window edge", subtitle: "A soft shade around the window. Off by default") {
                SegmentedChoice(selection: $m.look.windowEdge, items: WindowEdgeStrength.allCases, label: { $0.title }, singleLine: true)
            }
            if m.backdrop == .starlight { StarlightGroup() }
            if m.backdrop != .off {
                Card(title: "Backdrop strength", subtitle: "How far the cover's colours and the wash reach into the pages") {
                    LookSliderRow(title: "Strength", value: $m.look.backdrop, defaultValue: LookSettings.defaults.backdrop)
                }
            }
        }
    }

    /// The current look in one strip: what is playing (or a sample), its tags and the two buttons.
    private var preview: some View {
        let d = m.focusDisplay
        return HStack(spacing: 20) {
            CoverView(image: m.hero.image ?? m.focusItem?.thumb, palette: m.hero.palette, corner: 8).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 5) {
                Text(d?.title ?? "Harbour Lights").font(Typo.serif(17, .regular)).lineLimit(1)
                Text(d.map { $0.artist } ?? "Marlowe Quay").font(Typo.sans(13)).foregroundStyle(Brand.inkSecondary).lineLimit(1)
            }
            NowPlayingTags(place: .bar).frame(maxWidth: 260)
            Spacer(minLength: 8)
            Button { m.togglePlay() } label: { Text(m.isActive && m.status.state == .playing ? "Pause" : "Play") }.buttonStyle(.solid).disabled(m.items.isEmpty)
            Button { m.shuffle = m.shuffle == .off ? .normal : .off } label: { Text("Shuffle") }.buttonStyle(.rule)
            Text("Live preview").font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary)
        }
        .padding(.horizontal, 20).padding(.vertical, 10).frame(height: 64)
        .background(RoundedRectangle(cornerRadius: Metrics.radius(16), style: .continuous).fill(LinearGradient(colors: [m.hero.palette.accent.color.opacity(0.35), m.hero.palette.accent.color.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)).background(RoundedRectangle(cornerRadius: Metrics.radius(16), style: .continuous).fill(Brand.panel2)))
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        VStack(spacing: 16) {
            Card(title: "Layout", subtitle: "The same player, arranged for listening or for mixing") {
                SegmentedChoice(selection: $m.djMode, items: [false, true]) { $0 ? "DJ console" : "Normal" }.frame(maxWidth: 280)
                Note(text: "The DJ console has two decks, a mixer and a crossfader. You can switch at any time with the button in the top-right corner.")
            }
            Card(title: "First-time setup", subtitle: "Choose your theme, music, output and sidebar again") {
                RuleButton(title: "Run setup again") { SetupModel.shared.present() }
            }
            Card(title: "Volume safety", subtitle: "A click on the volume line can raise the level only a little at a time, so a slip never makes it suddenly loud") {
                HStack {
                    Text("Never go above").frame(width: 110, alignment: .leading)
                    ValueSlider(value: Binding(get: { Double(m.volumeLimit) }, set: { m.volumeLimit = Float($0) }), in: 0.2...1, step: 0.05)
                    Text("\(Int(m.volumeLimit * 100))%").monospacedDigit().frame(width: 48, alignment: .trailing)
                }
                Note(text: m.volumeLimit < 1 ? "Aureon's volume controls stop at \(Int(m.volumeLimit * 100))% of the device volume." : "No ceiling. Consider setting one if you use headphones.")
            }
            Card(title: "Artwork", subtitle: "Covers come from the file's own tags first (FLAC pictures, ID3, ALAC covr)") {
                Toggle("Look up missing covers and artist portraits online", isOn: $m.fetchMissingArt)
                Note(text: "Only the artist and album names are sent — to the iTunes Search API, MusicBrainz / Cover Art Archive, Deezer and Wikipedia. Results are cached on this Mac.")
            }
            Card(title: "Lyrics", subtitle: "Lyrics come from an .lrc file next to the song and from the file's own tags first") {
                LyricsSettingsToggle()
                Note(text: "Only the song's title, artist, album and length are sent, to LRCLIB (lrclib.net). Results are cached on this Mac.")
            }
            Card(title: "About", subtitle: "") {
                HStack(spacing: 16) {
                    AppLogo(size: 56)
                    VStack(alignment: .leading, spacing: 2) { Text("Aureon").font(Typo.serif(17, .regular)); Text("An audiophile music player for the Mac").font(Typo.caption).foregroundStyle(Brand.inkSecondary) }
                }
            }
            Card(title: "Window", subtitle: "") {
                Button("Reset window size") { WindowMemoryController.shared.forget(); if let w = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.canBecomeMain && !($0 is MiniPanel) }) { w.setContentSize(NSSize(width: 1080, height: 700)); w.center() } }
            }
        }
    }
}
