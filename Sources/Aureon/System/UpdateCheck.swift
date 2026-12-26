import AppKit
import Combine

// Asks the project's releases page, at every launch and once a day while it stays open, whether there is a newer version. Nothing is downloaded or installed.

/// A version number such as 0.6.0 or v1.2.0-beta.1.
struct AppVersion: Equatable, Comparable {
    var numbers: [Int]
    var pre: String

    init?(_ text: String) {
        var s = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        if let plus = s.firstIndex(of: "+") { s = s[..<plus] }
        var tail = ""
        if let dash = s.firstIndex(of: "-") { tail = String(s[s.index(after: dash)...]); s = s[..<dash] }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 6 else { return nil }
        var n: [Int] = []
        for p in parts {
            guard let v = Int(p), v >= 0 else { return nil }
            n.append(v)
        }
        while n.count > 1, n.last == 0 { n.removeLast() }
        numbers = n; pre = tail
    }

    static func < (a: AppVersion, b: AppVersion) -> Bool {
        if a.numbers != b.numbers { return a.numbers.lexicographicallyPrecedes(b.numbers) }
        if a.pre.isEmpty { return false }           // the release itself comes after its trial versions
        if b.pre.isEmpty { return true }
        return a.pre.compare(b.pre, options: .numeric) == .orderedAscending
    }

    static func isNewer(_ latest: String, than current: String) -> Bool {
        guard let l = AppVersion(latest), let c = AppVersion(current) else { return false }
        return c < l
    }
}

/// The parts of a release that are shown.
struct ReleaseInfo: Equatable {
    var version: String
    var notes: String
    var page: URL

    static let latestPage = URL(string: "https://github.com/retrohog/Aureon/releases/latest")
    static let notesLimit = 4000

    static func parse(_ data: Data) -> ReleaseInfo? {
        guard data.count <= 1_000_000, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = o["tag_name"] as? String, tag.count <= 40, AppVersion(tag) != nil,
              o["draft"] as? Bool != true, o["prerelease"] as? Bool != true,
              let page = safePage(o["html_url"] as? String) ?? latestPage else { return nil }
        let body = (o["body"] as? String ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        let clean = String(String.UnicodeScalarView(body.unicodeScalars.prefix(notesLimit).filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }))
        return ReleaseInfo(version: tag, notes: clean.trimmingCharacters(in: .whitespacesAndNewlines), page: page)
    }

    /// Only a page of this project on github.com is ever opened.
    static func safePage(_ text: String?) -> URL? {
        guard let text, let u = URL(string: text), u.scheme == "https", u.host == "github.com", u.path.hasPrefix("/retrohog/Aureon/"), !u.path.contains("..") else { return nil }
        return u
    }
}

@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    static let enabledKey = "aureon.updates.check", lastKey = "aureon.updates.last"
    private static let day: Double = 86_400

    @Published var enabled: Bool {
        didSet {
            guard quiet == false else { return }
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if enabled { checkIfDue() }
        }
    }
    @Published private(set) var release: ReleaseInfo?
    @Published private(set) var checking = false
    @Published private(set) var message: String?
    private var lastTry: Double

    private var quiet: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["AUREON_SNAPSHOT"] != nil || env["AUREON_TESTING"] != nil
    }

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        lastTry = UserDefaults.standard.double(forKey: Self.lastKey)
    }

    /// The running version, when the app is a built bundle.
    var current: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    var newer: ReleaseInfo? {
        guard let release, let current, AppVersion.isNewer(release.version, than: current) else { return nil }
        return release
    }

    static func isDue(last: Double, now: Double) -> Bool { now - last >= day || last > now + day }

    func checkAtLaunch() { if enabled { check() } }

    func checkIfDue() {
        guard enabled, !quiet, !checking, Self.isDue(last: lastTry, now: Date().timeIntervalSince1970) else { return }
        check()
    }

    func check() {
        guard !quiet, !checking else { return }
        guard let url = URL(string: "https://api.github.com/repos/retrohog/Aureon/releases/latest") else { return }
        checking = true; message = nil
        lastTry = Date().timeIntervalSince1970
        UserDefaults.standard.set(lastTry, forKey: Self.lastKey)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        // the same words from every copy: no version, system or language
        request.setValue("Aureon", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        Task {
            let found = await Self.fetch(request)
            checking = false
            if let found {
                release = found
                if newer == nil { message = "You have the latest version." }
            } else {
                message = "The releases page could not be read."
            }
        }
    }

    private nonisolated static func fetch(_ request: URLRequest) async -> ReleaseInfo? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return ReleaseInfo.parse(data)
    }

    func openReleasePage() {
        if let url = newer?.page ?? ReleaseInfo.latestPage { NSWorkspace.shared.open(url) }
    }
}
