import SwiftUI

// The word about a newer version: a dark card under the top bar, at the right. The same in every theme.

struct UpdateNotice: View {
    private static let quiet = ProcessInfo.processInfo.environment["AUREON_SNAPSHOT"] != nil || ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil
    private static let ground = RGB(0.090, 0.090, 0.110).color, cream = RGB(0.965, 0.949, 0.918).color
    private static let soft = RGB(0.725, 0.706, 0.663).color, ink = RGB(0.106, 0.106, 0.133).color

    @ObservedObject private var updates = UpdateChecker.shared
    @ObservedObject private var setup = SetupModel.shared
    @ObservedObject private var nav = AddonNav.shared
    @ObservedObject private var news = WhatsNewModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var ready = Box(false)          // the launch animation is over

    private var release: ReleaseInfo? {
        guard !Self.quiet, ready.v, !setup.shown, !news.up, !nav.fills else { return nil }
        return updates.notice
    }

    var body: some View {
        let shown = release
        ZStack {
            if let shown { card(shown).transition(.opacity.combined(with: .offset(y: -12))) }
        }
        .padding(.top, Metrics.topBarHeight + 14).padding(.trailing, 28)
        .animation(reduceMotion ? nil : Motion.carpet, value: shown?.version)
        .task { await waitForLaunch() }
    }

    @MainActor private func waitForLaunch() async {
        repeat {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if Task.isCancelled { return }
        } while SplashController.shared.isRunning
        ready.v = true
    }

    private func card(_ release: ReleaseInfo) -> some View {
        let version = String(release.version.drop(while: { $0 == "v" || $0 == "V" }))
        return VStack(spacing: 0) {
            UpdateArt(version: version)
            words(version)
        }
        .frame(width: 396)
        .background(Self.ground)
        .foregroundStyle(Self.cream)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .shadow(color: .black.opacity(0.32), radius: 28, y: 18)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Update")
    }

    private func words(_ version: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Version \(version) is available").font(Typo.sans(26, .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Text("You have \(updates.current ?? "an earlier version").").font(Typo.sans(14.5)).foregroundStyle(Self.soft).padding(.top, 5)
            HStack(spacing: 10) {
                pill("Download", fill: CableMark.orange.color, text: Self.ink) { updates.download(); updates.later() }
                pill("See what's new", fill: Color.white.opacity(0.11), text: Self.cream) { updates.openReleasePage(); updates.later() }
            }
            .padding(.top, 18)
            HStack {
                link("Skip this version", help: "Do not mention this version again") { updates.skip() }
                Spacer(minLength: 8)
                link("Later", help: "Put this away until the next launch") { updates.later() }
            }
            .padding(.top, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 26).padding(.top, 16).padding(.bottom, 22)
    }

    private func pill(_ title: String, fill: Color, text: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Typo.sans(15, .medium)).foregroundStyle(text).lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: 46)
                .background(Capsule().fill(fill))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private func link(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(Typo.sans(13.5, .medium)).foregroundStyle(Self.soft).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help).accessibilityLabel(title)
    }
}

/// The cable and its plug beside a small DAC that shows the version.
private struct UpdateArt: View {
    let version: String

    var body: some View {
        ZStack {
            Canvas { ctx, _ in
                cable(ctx)
                dac(ctx)
            }
            Text(version).font(Typo.sans(36, .semibold)).foregroundStyle(CableMark.orange.color)
                .lineLimit(1).minimumScaleFactor(0.4).frame(width: 96)
                .position(x: 234, y: 64)
        }
        .frame(width: 396, height: 112)
        .accessibilityHidden(true)
    }

    private func cable(_ ctx: GraphicsContext) {
        func line(_ y: CGFloat) -> Path { Path { $0.move(to: CGPoint(x: -20, y: y)); $0.addLine(to: CGPoint(x: 70, y: y)) } }
        ctx.stroke(line(64), with: .color(RGB(0.965, 0.949, 0.918).color), lineWidth: 15)
        ctx.stroke(line(59), with: .color(.black.opacity(0.14)), lineWidth: 3)
        let plug = CGAffineTransform(translationX: 75.3, y: 64).scaledBy(x: 0.52, y: 0.52)
        ctx.fill(Path(CableMark.grip).applying(plug), with: .color(CableMark.orange.color))
        ctx.fill(Path(CableMark.pin).applying(plug), with: .color(CableMark.gold.color))
        ctx.fill(Path(roundedRect: CGRect(x: 73, y: 52.5, width: 20, height: 4.6), cornerRadius: 2.3), with: .color(.white.opacity(0.45)))
    }

    private func dac(_ ctx: GraphicsContext) {
        ctx.fill(Path(roundedRect: CGRect(x: 168, y: 18, width: 200, height: 92), cornerRadius: 20), with: .color(RGB(0.914, 0.894, 0.847).color))
        ctx.fill(Path(roundedRect: CGRect(x: 180, y: 30, width: 108, height: 68), cornerRadius: 11), with: .color(RGB(0.047, 0.047, 0.063).color))
        let knob = Path(ellipseIn: CGRect(x: 304, y: 40, width: 48, height: 48))
        ctx.fill(knob, with: .color(.white))
        ctx.stroke(knob, with: .color(RGB(0.659, 0.643, 0.604).color), lineWidth: 1.5)
        let hand = Path { $0.move(to: CGPoint(x: 343.6, y: 55)); $0.addLine(to: CGPoint(x: 334.9, y: 60)) }
        ctx.stroke(hand, with: .color(CableMark.orange.color), style: StrokeStyle(lineWidth: 5, lineCap: .round))
    }
}
