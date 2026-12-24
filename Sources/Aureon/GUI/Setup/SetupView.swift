import SwiftUI

/// Lays the setup over the main window while it is shown; what is underneath takes no clicks, keys or VoiceOver focus.
struct FirstLaunchSetup: ViewModifier {
    @ObservedObject var setup: SetupModel
    let m: PlayerModel

    func body(content: Content) -> some View {
        content
            .disabled(setup.shown)
            .accessibilityHidden(setup.shown)
            .overlay {
                if setup.shown, let wall = setup.wall { SetupView(setup: setup, wall: wall).environmentObject(m) }
            }
            .onAppear { setup.presentIfFresh(SetupModel.freshAtLaunch) }
    }
}

struct SetupView: View {
    @ObservedObject var setup: SetupModel
    let wall: CoverWallModel
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        HStack(spacing: 0) {
            side
            // the colours and type are read as views are made: a new theme or text size builds the right side again
            SetupPane(setup: setup).id(m.theme.id + "|\(m.lookRevision)")
        }
        .background(Brand.window)
        .foregroundStyle(Brand.ink)
        .tracking(Typo.bodyTracking)
        .toggleStyle(.rule)
        .ignoresSafeArea(.container, edges: .top)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var side: some View {
        ZStack(alignment: .bottom) {
            Brand.canvas
            CoverWallView(wall: wall, ownAllowed: setup.step.rawValue > SetupStep.music.rawValue)
            LinearGradient(colors: [.clear, .black.opacity(0.92)], startPoint: .top, endPoint: .bottom)
                .frame(height: 150).allowsHitTesting(false)
            SetupDots(step: setup.step, accent: Theme.resolve(family: m.themeFamily, light: false, pureBlack: false).accent)
                .padding(.bottom, 24)
        }
        .frame(width: 300)
        .clipped()
    }
}

private struct SetupDots: View {
    let step: SetupStep
    let accent: Color

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 6) {
                ForEach(SetupStep.allCases, id: \.self) { s in
                    Capsule().fill(s == step ? accent : Color.white.opacity(0.5)).frame(width: s == step ? 18 : 6, height: 6)
                }
            }
            Text(step.position).font(Typo.sans(13)).foregroundStyle(Color.white.opacity(0.85))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.position)
    }
}

private struct SetupPane: View {
    @ObservedObject var setup: SetupModel
    @EnvironmentObject var m: PlayerModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    heading
                    content
                }
                .frame(maxWidth: 580, alignment: .leading)
                .padding(.horizontal, 48).padding(.top, 56).padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(setup.step.title).font(Typo.title(30)).accessibilityAddTraits(.isHeader)
            Text(setup.step.blurb).font(Typo.sans(15)).foregroundStyle(Brand.inkSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var content: some View {
        switch setup.step {
        case .look: SetupLookStep()
        case .music: SetupMusicStep(setup: setup, library: m.library)
        case .output: SetupOutputStep()
        case .nowPlaying: SetupNowPlayingStep()
        case .rail: SetupRailStep()
        case .done: SetupDoneStep(setup: setup)
        }
    }

    private var footer: some View {
        HStack(spacing: 24) {
            if setup.step != .done {
                Button("Skip setup") { setup.close() }.buttonStyle(.plain).foregroundStyle(Brand.inkSecondary)
            }
            Spacer(minLength: 0)
            if setup.step != .look {
                Button("Back") { setup.back() }.buttonStyle(.plain).foregroundStyle(Brand.inkSecondary)
            }
            Button(setup.step == .done ? "Start listening" : "Next") { setup.next(m) }
                .buttonStyle(.solid).keyboardShortcut(.defaultAction)
        }
        .font(Typo.sans(14, .medium))
        .padding(.horizontal, 48).padding(.top, 12).padding(.bottom, 28)
    }
}
