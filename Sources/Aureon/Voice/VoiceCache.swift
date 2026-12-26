import Foundation

/// The prepared voice of each song: 16-bit interleaved stereo at the song's own rate, behind a short header.
/// Keyed like the other caches, by path, modification time and size, and by the model that made it.
final class VoiceCache: @unchecked Sendable {
    static let defaultLimit: Int64 = 10 << 30
    static let shared = VoiceCache(directory: defaultDirectory, version: { VoiceModelStore.shared.version })
    static var defaultDirectory: URL {
        if ProcessInfo.processInfo.environment["AUREON_TESTING"] != nil {
            return FileManager.default.temporaryDirectory.appendingPathComponent("aureon-tests-voices-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Aureon/Voices", isDirectory: true)
    }

    let directory: URL
    var limit: Int64
    /// nil while there is no model at all: nothing is then looked up.
    private let version: () -> String?

    init(directory: URL, limit: Int64 = VoiceCache.defaultLimit, version: @escaping () -> String?) {
        self.directory = directory; self.limit = limit; self.version = version
    }

    private static let magic = Array("AURV".utf8)
    /// magic, key length, rate, frames, key, columns
    private static func headerSize(keyBytes: Int) -> Int { 4 + 4 + 8 + 8 + keyBytes + VoiceRemoval.columnCount * 8 }

    private func key(_ path: String) -> String? {
        guard let v = version(), let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let mtime = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(v)|\((a[.size] as? NSNumber)?.int64Value ?? 0)|\(mtime)|\(path)"
    }

    private func file(_ key: String) -> URL {
        var h: UInt64 = 1469598103934665603
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return directory.appendingPathComponent(String(h, radix: 16) + ".voice")
    }

    /// The kept voice of a song, marked as just used. A damaged file is removed.
    func track(path: String) -> VoiceTrack? {
        guard let key = key(path) else { return nil }
        let url = file(key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let track = VoiceTrack(url: url, key: key) else { try? FileManager.default.removeItem(at: url); return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return track
    }

    /// Collects a voice in a temporary file; it appears in the cache only when committed.
    func writer(path: String, rate: Double) throws -> VoiceWriter? {
        guard let key = key(path) else { return nil }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try VoiceWriter(to: file(key), key: key, rate: rate) { [weak self] written in self?.trim(keeping: written) }
    }

    private func files() -> [(url: URL, size: Int64, used: Date)] {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return all.filter { $0.hasSuffix(".voice") }.compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
            return (url, (a[.size] as? NSNumber)?.int64Value ?? 0, a[.modificationDate] as? Date ?? .distantPast)
        }
    }

    var totalBytes: Int64 { files().reduce(0) { $0 + $1.size } }

    /// Least recently used goes first. The one just written stays.
    func trim(keeping: URL? = nil) {
        var all = files().sorted { $0.used < $1.used }
        var total = all.reduce(0) { $0 + $1.size }
        all.removeAll { $0.url.lastPathComponent == keeping?.lastPathComponent }
        for f in all where total > limit { try? FileManager.default.removeItem(at: f.url); total -= f.size }
    }

    func removeAll() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}

/// A kept voice, mapped from its file.
final class VoiceTrack {
    let rate: Double
    let frames: Int
    let columns: [VoiceRemoval.Column]
    private let data: Data
    private let start: Int

    init?(url: URL, key: String? = nil) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count >= 24, Array(data.prefix(4)) == Array("AURV".utf8) else { return nil }
        func number(_ at: Int, _ bytes: Int) -> UInt64 { (0..<bytes).reduce(0) { $0 | UInt64(data[at + $1]) << (8 * $1) } }
        let keyBytes = Int(number(4, 4)), frames64 = number(16, 8)
        let columnsAt = 24 + keyBytes, start = columnsAt + VoiceRemoval.columnCount * 8
        guard keyBytes < 1 << 16, frames64 < 1 << 40, data.count == start + Int(frames64) * 4 else { return nil }
        if let key, data[24..<(24 + keyBytes)] != Data(key.utf8) { return nil }
        rate = Double(bitPattern: number(8, 8)); frames = Int(frames64)
        columns = (0..<VoiceRemoval.columnCount).map {
            VoiceRemoval.Column(voice: Float(bitPattern: UInt32(number(columnsAt + $0 * 8, 4))), music: Float(bitPattern: UInt32(number(columnsAt + $0 * 8 + 4, 4))))
        }
        self.data = data; self.start = start
    }

    /// Interleaved stereo, left-justified in 32 bits. Returns the frames there were from `frame` on.
    func read(at frame: Int, into out: UnsafeMutablePointer<Int32>, frames n: Int) -> Int {
        let have = max(0, min(n, frames - frame))
        guard have > 0 else { return 0 }
        data.withUnsafeBytes { raw in
            let base = start + frame * 4
            for k in 0..<(have * 2) {
                out[k] = Int32(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: base + k * 2, as: Int16.self))) << 16
            }
        }
        return have
    }
}

final class VoiceWriter {
    private let destination: URL, temporary: URL
    private let key: [UInt8]
    private let rate: Double
    private let handle: FileHandle
    private let committed: (URL) -> Void
    private var open = true
    private(set) var frames = 0

    fileprivate init(to destination: URL, key: String, rate: Double, committed: @escaping (URL) -> Void) throws {
        self.destination = destination; self.key = Array(key.utf8); self.rate = rate; self.committed = committed
        temporary = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        handle = try FileHandle(forWritingTo: temporary)
        try handle.write(contentsOf: header([]))                       // room for it; written again with the true numbers
    }

    deinit { discard() }

    private func header(_ columns: [VoiceRemoval.Column]) -> Data {
        var d = Data("AURV".utf8)
        func add(_ v: UInt64, _ bytes: Int) { for b in 0..<bytes { d.append(UInt8(truncatingIfNeeded: v >> (8 * b))) } }
        add(UInt64(key.count), 4); add(rate.bitPattern, 8); add(UInt64(frames), 8)
        d.append(contentsOf: key)
        for i in 0..<VoiceRemoval.columnCount {
            let c = i < columns.count ? columns[i] : VoiceRemoval.Column(voice: 0, music: 0)
            add(UInt64(c.voice.bitPattern), 4); add(UInt64(c.music.bitPattern), 4)
        }
        return d
    }

    /// Interleaved stereo, full scale 1.
    func append(_ samples: [Float]) throws {
        var d = Data(count: samples.count * 2)
        d.withUnsafeMutableBytes { raw in
            for (k, s) in samples.enumerated() {
                let v = s.isFinite ? max(-32768, min(32767, (s * 32768).rounded())) : 0
                raw.storeBytes(of: Int16(v).littleEndian, toByteOffset: k * 2, as: Int16.self)
            }
        }
        try handle.write(contentsOf: d)
        frames += samples.count / 2
    }

    func commit(columns: [VoiceRemoval.Column]) throws {
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header(columns))
        try handle.close()
        _ = try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)          // a rename: the file is there whole or not at all
        open = false
        committed(destination)
    }

    func discard() {
        guard open else { return }
        open = false
        try? handle.close()
        try? FileManager.default.removeItem(at: temporary)
    }
}
