import SwiftUI

// The six pages of the setup. Each choice takes effect at once.

/// A label at the left, its switcher at the right.
private struct SetupRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 16) {
            Text(title).font(Typo.sans(14)).fixedSize()
            Spacer(minLength: 0)
            content
        }
        .frame(minHeight: 52)
        .overlay(alignment: .bottom) { Rule() }
    }
}

/// A wide choice: an icon, a name, a line about it, and a tick when chosen or a word for what a click does.
private struct SetupChoice: View {
    let icon: String
    let title: String
    let detail: String
    var selected = false
    var button: String? = nil
    let action: () -> Void

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(Typo.sans(16)).frame(width: 22).foregroundStyle(selected ? Brand.accentText : Brand.inkSecondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.sans(14, .semibold))
                    Text(detail).font(Typo.sans(12.5)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                trailing
            }
            .padding(.horizontal, 18).frame(maxWidth: .infinity, minHeight: 64)
            .background(shape.fill(Brand.panel2))
            .overlay(shape.strokeBorder(Brand.accent.opacity(selected ? 1 : 0), lineWidth: 2))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title). \(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var trailing: some View {
        if selected {
            Image(systemName: "checkmark").font(Typo.sans(14, .semibold)).foregroundStyle(Brand.accentText)
        } else if let button {
            Text(button).font(Typo.sans(13, .semibold)).padding(.horizontal, 16).frame(height: 36)
                .background(Capsule().fill(Brand.ink.opacity(0.08)))
        }
    }
}

// MARK: 1. Look

struct SetupLookStep: View {
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 70, maximum: 80), spacing: 12)], alignment: .leading, spacing: 14) {
                ForEach(Theme.families) { ThemeSwatch(family: $0) }
            }
            VStack(spacing: 0) {
                SetupRow(title: "Mode") {
                    PillSwitcher(items: AppearanceMode.pickerOrder, selection: $m.appearance, label: { $0 == .system ? "Match the Mac" : $0.title }, prefix: "Mode")
                }
                SetupRow(title: "Text size") {
                    PillSwitcher(items: SetupTextSize.allCases, selection: textSize, label: { $0.rawValue }, prefix: "Text size")
                }
            }
        }
    }

    private var textSize: Binding<SetupTextSize> {
        Binding(get: { SetupTextSize.nearest(m.look.textScale) }, set: { m.look.textScale = $0.scale })
    }
}

private struct ThemeSwatch: View {
    let family: Theme.Family
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        let on = m.themeFamily == family.id
        let theme = m.theme.isLight ? family.light : family.dark
        return Button { m.choose(family: family.id) } label: {
            VStack(spacing: 6) {
                preview(theme, on: on)
                Text(family.name).font(Typo.sans(12, on ? .semibold : .regular)).lineLimit(1)
                    .foregroundStyle(on ? Brand.ink : Brand.inkSecondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(family.name) theme")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func preview(_ theme: Theme, on: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
        return ZStack(alignment: .bottom) {
            shape.fill(theme.sidebar)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 4).fill(theme.panel2).frame(height: 16)
                Circle().fill(theme.accent).frame(width: 14, height: 14)
            }
            .padding(8)
        }
        .frame(height: 52)
        .overlay(shape.strokeBorder(on ? Brand.accent : Brand.rule, lineWidth: on ? 2 : 1))
    }
}

// MARK: 2. Music

struct SetupMusicStep: View {
    @ObservedObject var setup: SetupModel
    @ObservedObject var library: LibraryModel
    @EnvironmentObject var m: PlayerModel

    private var musicAdded: Bool { SetupModel.musicFolder.map { library.folders.contains($0.path) } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SetupChoice(icon: "folder", title: "Music", detail: "The usual folder on this Mac", selected: setup.musicChosen || musicAdded) { setup.musicChosen.toggle() }
            SetupChoice(icon: "folder.badge.plus", title: "Another folder", detail: "An external disk or a shared folder works too", button: "Choose…") { m.chooseMusicFolders() }
            SetupChoice(icon: "dot.radiowaves.left.and.right", title: "A music server", detail: "Subsonic, Jellyfin, Lyrion and others. You connect when setup is done",
                        selected: setup.serverChosen, button: "Connect…") { setup.serverChosen.toggle() }
            added
            Note(text: "No music yet? Skip this and start with radio or podcasts.", color: Brand.inkSecondary).padding(.top, 8)
        }
    }

    @ViewBuilder private var added: some View {
        ForEach(library.folders, id: \.self) { Note(text: "Added: " + $0, color: Brand.inkSecondary) }
        if library.importing { Note(text: "Reading your music…", color: Brand.accentText) }
    }
}

// MARK: 3. Output

struct SetupOutputStep: View {
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(m.devices) { d in
                SetupChoice(icon: "hifispeaker", title: d.name, detail: detail(d), selected: d.id == m.deviceID) { m.chooseOutput(d.id) }
            }
            VStack(spacing: 0) {
                SoundRow { Toggle("Follow each track's sample rate", isOn: $m.followRate) }
                SoundRow { Toggle("Exclusive access, for bit-perfect playback", isOn: $m.exclusive) }
            }
            .font(Typo.sans(14))
            .padding(.top, 8)
        }
    }

    private func detail(_ d: OutputDeviceInfo) -> String {
        d.rates.max().map { "Up to " + formatRate($0) } ?? "Rate not reported"
    }
}

// MARK: 4. Now Playing

struct SetupNowPlayingStep: View {
    @EnvironmentObject var m: PlayerModel
    static let layouts: [NowPlayingLayout] = [.classic, .stage, .vuMeters, .geek, .carousel, .turntable]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 16) {
                ForEach(Self.layouts) { card($0) }
            }
            Note(text: "There are more in Settings.", color: Brand.inkSecondary)
        }
    }

    private func card(_ layout: NowPlayingLayout) -> some View {
        let on = NowPlayingLayout.resolve(m.look.nowPlayingLayout) == layout
        let shape = RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
        return Button { m.look.nowPlayingLayout = layout.rawValue } label: {
            VStack(spacing: 8) {
                LayoutSketch(layout: layout)
                    .aspectRatio(176.0 / 112.0, contentMode: .fit)
                    .background(shape.fill(Brand.panel2))
                    .overlay(shape.strokeBorder(on ? Brand.accent : Brand.rule, lineWidth: on ? 2 : 1))
                Text(layout.title).font(Typo.sans(13, on ? .semibold : .regular)).foregroundStyle(on ? Brand.ink : Brand.inkSecondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(layout.title). \(layout.blurb)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A small drawing of a Now Playing layout, on a 176 × 112 sheet.
private struct LayoutSketch: View {
    let layout: NowPlayingLayout

    var body: some View {
        let ink = Brand.ink, accent = Brand.accent
        return Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 176, y: size.height / 112)
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color, _ r: CGFloat = 3) {
                ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r), with: .color(color))
            }
            func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color) {
                ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(color))
            }
            func line(_ a: CGPoint, _ b: CGPoint) {
                ctx.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(ink.opacity(0.7)), lineWidth: 2)
            }
            let cover = accent.opacity(0.75), faint = ink.opacity(0.35)
            switch layout {
            case .classic:
                box(18, 22, 56, 56, cover)
                box(88, 30, 62, 6, faint); box(88, 46, 72, 6, ink); box(88, 62, 50, 6, faint)
            case .stage:
                box(52, 24, 72, 6, faint); box(38, 42, 100, 6, ink); box(58, 60, 60, 6, faint)
                box(14, 78, 14, 14, cover)
            case .vuMeters:
                box(14, 24, 70, 46, ink.opacity(0.8), 5); box(92, 24, 70, 46, ink.opacity(0.8), 5)
                ctx.stroke(Path { $0.move(to: CGPoint(x: 46, y: 66)); $0.addLine(to: CGPoint(x: 60, y: 32)) }, with: .color(.red), lineWidth: 2)
                ctx.stroke(Path { $0.move(to: CGPoint(x: 124, y: 66)); $0.addLine(to: CGPoint(x: 134, y: 32)) }, with: .color(.red), lineWidth: 2)
            case .carousel:
                box(16, 36, 36, 36, accent.opacity(0.3)); box(124, 36, 36, 36, accent.opacity(0.3)); box(60, 24, 56, 56, cover)
            case .turntable:
                dot(76, 50, 34, Color.black); dot(76, 50, 12, cover)
                line(CGPoint(x: 130, y: 20), CGPoint(x: 130, y: 54)); line(CGPoint(x: 130, y: 54), CGPoint(x: 104, y: 70))
            default:
                box(62, 24, 52, 52, cover)
                for i in 0..<4 {
                    let y = 28 + CGFloat(i) * 13
                    box(14, y, 34, 6, faint); box(128, y, 34, 6, faint)
                }
            }
            box(34, 98, 108, 3, ink.opacity(0.18), 1.5); box(34, 98, 46, 3, accent, 1.5)
        }
        .accessibilityHidden(true)
    }
}

// MARK: 5. Side rail

struct SetupRailStep: View {
    @EnvironmentObject var m: PlayerModel
    static let entries: [RailEntry] = RailDestination.rail.map { RailEntry.destination($0) } + [.page(.liked), .page(.lab), .page(.rip)]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
            ForEach(Self.entries) { row($0) }
        }
    }

    private func row(_ entry: RailEntry) -> some View {
        Toggle(isOn: Binding(get: { m.rail.contains(entry) }, set: { _ in m.togglePin(entry) })) {
            HStack(spacing: 12) {
                Image(systemName: entry.icon).font(Typo.sans(14)).frame(width: 20)
                Text(entry.title).font(Typo.sans(14)).lineLimit(1)
            }
            .foregroundStyle(m.rail.contains(entry) ? Brand.ink : Brand.inkSecondary)
        }
        .padding(.horizontal, 16).frame(height: 52)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Brand.panel2))
    }
}

// MARK: 6. Done

struct SetupDoneStep: View {
    let setup: SetupModel
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SetupChoice(icon: RailDestination.soulseek.icon, title: "Soulseek", detail: "Sign in to search and download from other people", button: "Sign in…") {
                setup.finish(m, then: .tab(.soulseek))
            }
            SetupChoice(icon: "dot.radiowaves.left.and.right", title: "Last.fm", detail: "Keep a history of what you play", button: "Connect…") {
                setup.finish(m, then: .settings(.connect))
            }
            Note(text: "This setup will not appear again. To repeat it, open Settings and choose Run setup again.", color: Brand.inkSecondary).padding(.top, 8)
        }
    }
}
