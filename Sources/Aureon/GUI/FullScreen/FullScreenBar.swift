import SwiftUI
import AppKit

// The small capsule at the bottom of the full-screen look: three buttons at rest, all of them while it is in use, and the song's progress as its fill.

enum FullScreenPanel: String { case volume, more }

enum FullScreenBar {
    static let widest = 420.0, resting = 148.0, height = 48.0

    static func expanded(hovering: Bool, keyboard: Bool, open: Bool, seeking: Bool, voiceOver: Bool) -> Bool { hovering || keyboard || open || seeking || voiceOver }
    static func width(expanded: Bool, room: Double) -> Double { min(expanded ? widest : resting, room - 16) }
    /// The Lyrics button: there, and back to the look that was on before. Opened on Lyrics, there is none, so the first look.
    static func lyrics(_ look: FullScreenLook, before: FullScreenLook?) -> (look: FullScreenLook, before: FullScreenLook?) {
        look == .words ? (before ?? .lights, nil) : (.words, look)
    }
}

private let capsuleInk = BarInk(fill: 0x121117, ink: 0xFFFFFF, soft: 0xC8C4D0, accent: RGB(1, 0.69, 0.53))
private let capsuleGround = Color(red: 0.07, green: 0.067, blue: 0.09).opacity(0.82)

struct FullScreenControls: View {
    @ObservedObject var controller: FullScreenController
    /// The width of the screen.
    let room: Double
    @EnvironmentObject var m: PlayerModel
    @EnvironmentObject var c: CollectionsModel
    @EnvironmentObject var progress: ProgressModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: String?
    @StateObject private var hover = Box(false)

    private var expanded: Bool {
        FullScreenBar.expanded(hovering: controller.barHovered, keyboard: focus != nil && controller.tabbed, open: controller.panel != nil,
                               seeking: m.scrub != nil, voiceOver: NSWorkspace.shared.isVoiceOverEnabled)
    }

    var body: some View {
        VStack(spacing: 8) {
            if let panel = controller.panel {
                small(panel).padding(.horizontal, 40)
                    .frame(width: FullScreenBar.width(expanded: true, room: room), alignment: panel == .volume ? .leading : .trailing)
            }
            capsule
        }
        .foregroundStyle(Color.white)
        .onHover { controller.barHover($0) }
        .animation(reduceMotion ? nil : Motion.glide, value: expanded)
        .onChangeCompat(of: focus) { _, f in controller.barFocus(f != nil) }
        .onChangeCompat(of: controller.panel) { old, new in
            if new == nil, let old, controller.tabbed { focus = old.rawValue }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Player")
    }

    private var capsule: some View {
        // the three buttons stay under the pointer while the capsule widens around them
        ZStack {
            if expanded {
                HStack(spacing: 4) {
                    time(of: m.scrub ?? progress.position)
                    opener(.volume, "Volume", icon: !m.hasVolume ? "lock" : (m.muteMemory.isMuted(m.volume) ? "speaker.slash" : "speaker.wave.2"))
                    Spacer(minLength: 0)
                    opener(.more, "More", icon: "ellipsis")
                    key("close", "Close full screen") { controller.close() } label: { symbol("xmark") }
                    time(of: progress.duration)
                }
            }
            HStack(spacing: 4) { transport }
        }
        .padding(.horizontal, 12)
        .frame(width: FullScreenBar.width(expanded: expanded, room: room), height: FullScreenBar.height)
        .background { seek }
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1).allowsHitTesting(false))
        .onHover { hover.v = $0 }
        .scrollAdjustable(hovering: hover.v && m.hasVolume && ScrollVolumeMode.saved != .off, plainWheel: true) { [m] notches in
            if notches != 0 { m.setVolume(Float(ScrollVolumeMode.apply(value: Double(m.volume), notches: notches))) }
            return true
        }
    }

    private func time(of seconds: Double) -> some View {
        Text(progress.duration > 0 && m.isActive ? clock(seconds) : "")
            .font(Typo.mono(11, .medium)).lineLimit(1).frame(width: 44).allowsHitTesting(false)
    }

    @ViewBuilder private var transport: some View {
        let playing = m.isActive && m.status.state == .playing
        key("previous", "Previous song") { m.player.send(.previous) } label: { TransportGlyph(kind: .previous, size: 15) }
        key("play", playing ? "Pause" : "Play") { m.togglePlay() } label: {
            TransportGlyph(kind: playing ? .pause : .play, size: 15).foregroundStyle(Color.black).frame(width: 36, height: 36).background(Circle().fill(Color.white))
        }
        key("next", "Next song") { m.player.send(.next) } label: { TransportGlyph(kind: .next, size: 15) }
    }

    private func opener(_ panel: FullScreenPanel, _ title: String, icon: String) -> some View {
        let open = controller.panel == panel
        return Button { controller.panel = open ? nil : panel } label: {
            symbol(icon, on: open).frame(width: 36, height: 36).contentShape(Circle())
        }
        .buttonStyle(.plain).focused($focus, equals: panel.rawValue).help(title).accessibilityLabel(title)
        .accessibilityValue(open ? "open" : "")
    }

    private func symbol(_ name: String, on: Bool = false) -> some View {
        Image(systemName: name).font(Typo.sans(15, .medium)).foregroundStyle(on ? capsuleInk.accent : Color.white)
    }

    private func key<L: View>(_ id: String, _ title: String, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button { controller.panel = nil; action() } label: { label().frame(width: 36, height: 36).contentShape(Circle()) }
            .buttonStyle(.plain).focused($focus, equals: id).help(title).accessibilityLabel(title)
    }

    private func small(_ panel: FullScreenPanel) -> some View {
        HStack(spacing: 4) {
            if panel == .volume { volume } else { more }
        }
        .padding(.horizontal, 12).frame(height: 44)
        .background(Capsule().fill(capsuleGround))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1).allowsHitTesting(false))
    }

    @ViewBuilder private var volume: some View {
        if m.hasVolume {
            VolumeSlider(value: Binding(get: { Double(m.volume) }, set: { m.setVolume(Float($0)) }), limit: Double(m.volumeLimit))
                .environment(\.barInk, capsuleInk).frame(width: 150)
        } else {
            Text("Set the volume on the device").font(Typo.sans(12, .medium))
        }
    }

    @ViewBuilder private var more: some View {
        let item = m.focusItem.flatMap { $0.isStream ? nil : $0 }
        let liked = item.map { c.isLiked($0.path) } ?? false
        toggle("like", liked ? "Remove from Liked Songs" : "Add to Liked Songs", icon: liked ? "heart.fill" : "heart", on: liked) {
            if let item { c.toggleLike(path: item.path) }
        }
        .disabled(item == nil)
        toggle("shuffle", "Shuffle: \(m.shuffle.title)", icon: m.shuffle.icon, on: m.shuffle != .off) {
            let all = ShuffleMode.allCases
            ShuffleChoices.select(all[((all.firstIndex(of: m.shuffle) ?? 0) + 1) % all.count], in: m)
        }
        toggle("repeat", "Repeat \(m.repeatMode == .off ? "off" : m.repeatMode == .all ? "all" : "one")",
               icon: m.repeatMode == .one ? "repeat.1" : "repeat", on: m.repeatMode != .off) {
            m.repeatMode = RepeatMode(rawValue: (m.repeatMode.rawValue + 1) % 3) ?? .off
        }
        toggle("lyrics", "Lyrics", icon: "quote.bubble", on: controller.look == .words) { controller.toggleLyrics() }
    }

    private func toggle(_ id: String, _ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { symbol(icon, on: on).frame(width: 36, height: 36).contentShape(Circle()) }
            .buttonStyle(.plain).focused($focus, equals: id).help(title).accessibilityLabel(title)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The capsule itself: filled as far as the song has played, and dragged or clicked to seek.
    private var seek: some View {
        let dur = progress.duration, pos = m.scrub ?? progress.position
        let enabled = dur > 0 && m.isActive
        return GeometryReader { g in
            ZStack(alignment: .leading) {
                capsuleGround
                Color.white.opacity(0.16).frame(width: enabled ? g.size.width * CGFloat(ScrubMath.fraction(position: pos, duration: dur)) : 0)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in if enabled { controller.panel = nil; m.scrub = ScrubMath.time(x: Double(v.location.x), width: Double(g.size.width), duration: dur) } }
                .onEnded { _ in if let t = m.scrub { m.player.send(.seekTo(t)); m.scrub = nil } })
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Position in song")
        .accessibilityValue(enabled ? "\(Int(pos / dur * 100)) percent" : "")
        .accessibilityAdjustableAction { dir in
            if enabled { m.player.send(.seekTo(ScrubMath.scrolled(from: progress.position, notches: dir == .increment ? 2 : -2, duration: dur))) }
        }
        .accessibilityHidden(!enabled)
    }
}
