import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(CoreML)
import CoreML
#endif

/// Where the published model is and what it must be. Empty until there is one: the feature then reports itself unavailable.
struct VoiceModelInfo: Equatable, Sendable {
    var url: String, bytes: Int64, sha256: String, version: String
    static let published = VoiceModelInfo(url: "", bytes: 0, sha256: "", version: "1")
}

/// Downloads, checks, unpacks, compiles and deletes the model.
final class VoiceModelStore: @unchecked Sendable {
    typealias State = VoiceRemoval.Model
    /// Appends what is missing to `partial`, continuing where it ends if the server allows, and reports the file's size as it grows.
    typealias Fetch = @Sendable (_ url: URL, _ partial: URL, _ progress: @escaping @Sendable (Int64) -> Void) async throws -> Void

    /// The parts that need the system or the network; tests put their own in.
    struct System: @unchecked Sendable {
        var fetch: Fetch = VoiceModelStore.fetch
        var digest: (URL) throws -> String = VoiceModelStore.sha256
        var unpack: (_ zip: URL, _ folder: URL) throws -> Void = VoiceModelStore.unzip
        var freeBytes: (URL) -> Int64? = VoiceModelStore.freeBytes
    }

    static let shared = VoiceModelStore(info: .published, directory: defaultDirectory,
                                        override: ProcessInfo.processInfo.environment["AUREON_VOICE_MODEL"], supported: appleSilicon)
    static var appleSilicon: Bool {
#if arch(arm64)
        true
#else
        false
#endif
    }
    static var defaultDirectory: URL {
        if ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil {
            return FileManager.default.temporaryDirectory.appendingPathComponent("aureon-tests-voice-model-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Aureon/Models/Voice", isDirectory: true)
    }

    let info: VoiceModelInfo
    let directory: URL
    private let local: URL?
    private let supported: Bool
    private let system: System
    private let lock = NSLock()
    private var current: State = .unavailable
    private var task: Task<Void, Never>?
    var onChange: ((State) -> Void)?

    init(info: VoiceModelInfo, directory: URL, override: String? = nil, supported: Bool = true, system: System = System()) {
        self.info = info; self.directory = directory; self.supported = supported; self.system = system
        local = override.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        current = idleState()
    }

    var available: Bool { supported && (local != nil || !info.url.isEmpty) }
    /// Part of the key of every kept voice. A trial model on disk counts as new whenever it is written again.
    var version: String? {
        guard available else { return nil }
        guard let local else { return info.version }
        let at = (try? FileManager.default.attributesOfItem(atPath: local.path))?[.modificationDate] as? Date
        return "local-\(Int(at?.timeIntervalSince1970 ?? 0))"
    }

    /// The unpacked package, or the one named by AUREON_VOICE_MODEL.
    var package: URL { local ?? directory.appendingPathComponent("\(info.version)/model.mlpackage", isDirectory: true) }
    private var partial: URL { directory.appendingPathComponent("\(info.version).zip.part") }

    var state: State { lock.lock(); defer { lock.unlock() }; return current }

    private func set(_ s: State) {
        lock.lock(); let changed = s != current; current = s; lock.unlock()
        if changed { onChange?(s) }
    }

    private func idleState() -> State {
        if !available { return .unavailable }
        return FileManager.default.fileExists(atPath: package.path) ? .ready : .missing
    }

    func download() {
        lock.lock(); defer { lock.unlock() }
        guard available, local == nil, task == nil else { return }
        switch current { case .missing, .failed: break; default: return }
        task = Task.detached(priority: .utility) { [weak self] in await self?.install() }
    }

    /// Stops a download; what has arrived is kept and continued next time.
    func cancel() { lock.lock(); let t = task; lock.unlock(); t?.cancel() }

    /// Waits for a running download to end (tests).
    func wait() async { let t = running(); await t?.value }
    private func running() -> Task<Void, Never>? { lock.lock(); defer { lock.unlock() }; return task }
    /// The new state and the end of the download appear together.
    private func finish(_ s: State) {
        lock.lock(); task = nil; current = s; lock.unlock()
        onChange?(s)
    }

    private func install() async {
        let fm = FileManager.default
        let folder = directory.appendingPathComponent(info.version, isDirectory: true)
        var result = State.ready
        do {
            guard let url = URL(string: info.url) else { throw CocoaError(.fileReadInvalidFileName) }
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let have = Self.size(partial)
            // the zip, the unpacked package and the compiled model are all on disk at once
            let needed = info.bytes * 3 - have
            if let free = system.freeBytes(directory), free < needed { throw Short(needed: needed) }
            set(.downloading(done: have, total: info.bytes))
            if have != info.bytes {
                try await system.fetch(url, partial) { [weak self] done in
                    guard let self else { return }
                    self.set(.downloading(done: done, total: self.info.bytes))
                }
            }
            try Task.checkCancellation()
            set(.unpacking)
            guard try system.digest(partial).lowercased() == info.sha256.lowercased() else { throw Damaged() }
            let unpacked = directory.appendingPathComponent("unpacking", isDirectory: true)
            _ = try? fm.removeItem(at: unpacked)
            defer { try? fm.removeItem(at: unpacked) }
            try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
            try system.unpack(partial, unpacked)
            guard let found = fm.enumerator(atPath: unpacked.path)?.lazy.compactMap({ $0 as? String }).first(where: { $0.hasSuffix(".mlpackage") })
            else { throw Damaged() }
            _ = try? fm.removeItem(at: folder)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.moveItem(at: unpacked.appendingPathComponent(found), to: package)
            _ = try? fm.removeItem(at: partial)
        } catch {
            if error is Damaged { _ = try? fm.removeItem(at: partial) }
            result = Task.isCancelled ? .missing : .failed(Self.failure(error))
        }
        finish(result)
    }

    private struct Short: Error { var needed: Int64 }
    private struct Damaged: Error {}

    static func failure(_ error: Error) -> VoiceRemoval.Failure {
        if let s = error as? Short { return .noSpace(needed: s.needed) }
        if error is Damaged { return .damaged }
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .timedOut, .dnsLookupFailed: return .offline
            default: break
            }
        }
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace { return .noSpace(needed: 0) }
        return .other(error.localizedDescription)
    }

    func delete() {
        cancel()
        guard local == nil else { return }
        _ = try? FileManager.default.removeItem(at: directory)
        set(idleState())
    }

    private static func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

#if canImport(CoreML)
    /// Compiling takes a while and its result depends on the system, so it is done once per system version.
    func compiled() throws -> URL {
        let os = ProcessInfo.processInfo.operatingSystemVersionString.filter { $0.isLetter || $0.isNumber }
        let dest = directory.appendingPathComponent("compiled/\(version ?? "none")-\(os).mlmodelc", isDirectory: true)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = try MLModel.compileModel(at: package)
        _ = try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: temporary, to: dest)
        return dest
    }
#endif

    // MARK: the system's answers

    static func freeBytes(_ url: URL) -> Int64? {
#if canImport(Darwin)
        return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
#else
        return nil
#endif
    }

    static func sha256(_ url: URL) throws -> String {
#if canImport(CryptoKit)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let piece = try autoreleasepool(invoking: { try file.read(upToCount: 1 << 20) }), !piece.isEmpty { hash.update(data: piece) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
#else
        throw CocoaError(.featureUnsupported)
#endif
    }

    static func unzip(_ zip: URL, _ folder: URL) throws {
#if os(macOS)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, folder.path]
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw Damaged() }
#else
        throw CocoaError(.featureUnsupported)
#endif
    }

    static let fetch: Fetch = { url, partial, progress in
#if canImport(Darwin)
        let have = size(partial)
        var request = URLRequest(url: url)
        if have > 0 { request.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 || code == 206 else { throw URLError(.badServerResponse) }
        if code == 200 || !FileManager.default.fileExists(atPath: partial.path) {          // 200: the server sends it all again
            guard FileManager.default.createFile(atPath: partial.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        let file = try FileHandle(forWritingTo: partial)
        defer { try? file.close() }
        var done = Int64(try file.seekToEnd())
        var piece = Data(capacity: 1 << 20)
        for try await byte in bytes {
            piece.append(byte)
            if piece.count == 1 << 20 {
                try file.write(contentsOf: piece); done += Int64(piece.count); piece.removeAll(keepingCapacity: true)
                progress(done)
            }
        }
        try file.write(contentsOf: piece)
        progress(done + Int64(piece.count))
#else
        throw CocoaError(.featureUnsupported)
#endif
    }
}
