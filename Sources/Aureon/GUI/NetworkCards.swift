import SwiftUI
import AppKit
import CoreImage

/// The three network features, owned by the player.
@MainActor
final class NetworkModel {
    let web = WebRemote()
    let renderer = MediaRenderer()
    let direct = DirectStream()

    /// Starts what was left switched on, one turn of the run loop after the player exists.
    func attach(_ model: PlayerModel) {
        let env = ProcessInfo.processInfo.environment
        guard env["AUREON_SNAPSHOT"] == nil, env["AUREON_TESTING"] == nil else { return }
        web.model = model; renderer.model = model; direct.model = model
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.web.apply(); self?.renderer.apply() } }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderer.shutdown(); self?.direct.stop() }
        }
    }
}

enum QRCode {
    static func image(_ text: String, side: CGFloat = 180) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = filter.outputImage, out.extent.width > 0 else { return nil }
        let scale = max(1, (side * 2 / out.extent.width).rounded(.down))
        let big = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(big, from: big.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
    }
}

struct PhoneRemoteCard: View {
    @ObservedObject var remote: WebRemote

    var body: some View {
        Card(title: "Phone remote", subtitle: "Control Aureon from any phone's browser on the same Wi-Fi") {
            Toggle("Allow the phone remote on this network", isOn: $remote.on)
            if remote.on, !remote.address.isEmpty { pairing }
            if let m = remote.message { Note(text: m, color: Brand.caution) }
            Note(text: "Off unless you switch it on. A phone has to be paired once with a code shown here. The page is not encrypted, so use it on a network you trust. The volume never goes above your volume limit.")
        }
    }

    @ViewBuilder private var pairing: some View {
        Text(remote.address).font(Typo.mono(13, .regular)).textSelection(.enabled)
        if let code = remote.code {
            HStack(alignment: .top, spacing: 16) {
                if let qr = QRCode.image(remote.pairingLink) {
                    Image(nsImage: qr).interpolation(.none).padding(8).background(Color.white)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(code).font(Typo.mono(22, .semibold)).textSelection(.enabled)
                    Note(text: "Scan the square, or open the address and type this code. It works once, for two minutes.")
                    RuleButton(title: "Cancel", symbol: "xmark") { remote.cancelPairing() }
                }
            }
        } else {
            RuleButton(title: "Pair a phone…", symbol: "iphone.badge.plus", filled: true) { remote.startPairing() }
        }
        ForEach(remote.phones) { p in
            HStack { Image(systemName: "iphone"); Text(p.name); Spacer(); RuleButton(title: "Forget", symbol: "trash") { remote.forget(p.id) } }
        }
    }
}

struct RendererCard: View {
    @ObservedObject var renderer: MediaRenderer

    var body: some View {
        Card(title: "Network player", subtitle: "Let other apps on your network send music to this Mac (UPnP / DLNA)") {
            Toggle("Appear as a player on this network", isOn: $renderer.on)
            if renderer.running { Note(text: "Visible as “\(renderer.name)”.") }
            if let m = renderer.message { Note(text: m, color: Brand.caution) }
            Note(text: "Off unless you switch it on. While on, anyone on your local network can play music here and change the volume, up to your volume limit: there is no pairing in this standard. What is sent replaces the queue. A file is fetched in full before it starts.")
        }
    }
}

struct DirectStreamCard: View {
    @ObservedObject var direct: DirectStream

    var body: some View {
        Card(title: "Direct to a network DAC", subtitle: "Hand one UPnP / DLNA player the file itself, at its own rate and depth") {
            HStack(spacing: 12) {
                RuleButton(title: direct.scanning ? "Searching…" : "Find players", symbol: "dot.radiowaves.left.and.right") { direct.scan() }.disabled(direct.scanning)
                if direct.active != nil || direct.starting { RuleButton(title: "Stop", symbol: "stop.fill") { direct.stop() } }
            }
            ForEach(direct.targets) { t in row(t) }
            if direct.active != nil { transport }
            if let w = direct.way { Note(text: w, color: Brand.caution) }
            Note(text: "Plays the queue from the current track. The device decodes the file, so EQ, effects and Aureon's volume are not applied. If it cannot take a file, Aureon switches to the live zone stream and says so.")
        }
    }

    private func row(_ t: DirectTarget) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "hifispeaker").foregroundStyle(Brand.inkSecondary)
            VStack(alignment: .leading, spacing: 0) { Text(t.device.name); Text("\(t.device.manufacturer) \(t.device.model)").font(Typo.caption2).foregroundStyle(Brand.inkTertiary) }
            Spacer()
            if direct.active?.id == t.id { Badge(text: "Direct", color: .green) }
            else { RuleButton(title: "Play here", symbol: "play.fill") { direct.play(on: t) }.disabled(direct.starting) }
        }
    }

    @ViewBuilder private var transport: some View {
        Text(direct.title).font(Typo.sans(13, .medium)).lineLimit(1)
        HStack(spacing: 12) {
            RuleButton(title: "Previous", symbol: "backward.fill") { direct.previousTrack() }
            RuleButton(title: direct.playing ? "Pause" : "Play", symbol: direct.playing ? "pause.fill" : "play.fill") { direct.togglePlay() }
            RuleButton(title: "Next", symbol: "forward.fill") { direct.nextTrack() }
        }
        if direct.duration > 0 {
            HStack {
                ValueSlider(value: Binding(get: { min(direct.position, direct.duration) }, set: { direct.seek(to: $0) }), in: 0...direct.duration, step: 1)
                Text("\(RendererXML.time(direct.position)) / \(RendererXML.time(direct.duration))").font(Typo.mono(11, .regular))
            }
        }
        if let v = direct.volume {
            HStack {
                Text("Device volume").font(Typo.caption).foregroundStyle(Brand.inkSecondary)
                ValueSlider(value: Binding(get: { v }, set: { direct.setVolume($0) }), in: 0...1, step: 0.01)
                Text("\(Int((v * 100).rounded()))%").font(Typo.mono(11, .regular))
            }
        }
    }
}
