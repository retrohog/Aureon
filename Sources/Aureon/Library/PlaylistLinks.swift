import Foundation

// Spotify and Apple Music hand out a share link rather than a file, so the songs are read from the services' public pages.

enum PlaylistLink: Equatable, Sendable {
    case spotify(kind: String, id: String)
    case short(host: String, code: String)
    case apple(country: String, kind: String, id: String)

    /// Built from the checked parts, never from what was pasted.
    var url: URL {
        switch self {
        case .spotify(let kind, let id): return URL(string: "https://open.spotify.com/embed/\(kind)/\(id)")!
        case .short(let host, let code): return URL(string: "https://\(host)/\(code)")!
        case .apple(let country, let kind, let id): return URL(string: "https://music.apple.com/\(country)/\(kind)/x/\(id)")!
        }
    }

    var isTrack: Bool {
        switch self {
        case .spotify("track", _), .apple(_, "song", _): true
        default: false
        }
    }
}

struct LinkAnswer: Sendable {
    var data: Data
    var status: Int
    /// Where the redirects ended.
    var url: URL
    var retryAfter: Double? = nil
}

typealias LinkTransport = @Sendable (URL) async throws -> LinkAnswer

struct LinkImport: Sendable {
    var lists: [(playlist: ImportedPlaylist, from: String)] = []
    var messages: [String] = []
}

enum PlaylistLinks {
    static let maxBytes = 12 << 20
    static let maxSongLinks = 1000
    static let hosts: Set<String> = ["open.spotify.com", "spotify.link", "spotify.app.link", "music.apple.com"]

    static func mayFetch(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.user == nil && url.port == nil && hosts.contains(url.host?.lowercased() ?? "")
    }

    // MARK: Recognising links

    /// nil unless everything in the text is a link, so that a list of songs stays a list.
    static func links(in text: String) -> [PlaylistLink]? {
        var out: [PlaylistLink] = []
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            guard let found = link(String(word)) else { return nil }
            out.append(found)
        }
        return out.isEmpty ? nil : out
    }

    static func link(_ word: String) -> PlaylistLink? {
        func plain(_ s: String, _ extra: String = "") -> Bool { !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || extra.contains($0)) } }
        func spotify(_ kind: String, _ id: String) -> PlaylistLink? {
            ["playlist", "album", "track"].contains(kind) && id.count == 22 && plain(id) ? .spotify(kind: kind, id: id) : nil
        }
        let uri = word.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if uri.count == 3, uri[0] == "spotify" { return spotify(uri[1], uri[2]) }

        guard let scheme = ["https://", "http://"].first(where: { word.lowercased().hasPrefix($0) }) else { return nil }
        var parts = word.dropFirst(scheme.count).prefix { $0 != "?" && $0 != "#" }.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return nil }
        let host = parts.removeFirst().lowercased()
        switch host {
        case "open.spotify.com":
            if parts.first?.hasPrefix("intl-") == true { parts.removeFirst() }
            return parts.count == 2 ? spotify(parts[0], parts[1]) : nil
        case "spotify.link", "spotify.app.link":
            return parts.count == 1 && parts[0].count <= 64 && plain(parts[0], "-_") ? .short(host: host, code: parts[0]) : nil
        case "music.apple.com":
            guard parts.count == 3 || parts.count == 4, parts[0].count == 2, parts[0].allSatisfy({ $0.isASCII && $0.isLetter }), let id = parts.last else { return nil }
            func number(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber } }
            let country = parts[0].lowercased()
            switch parts[1] {
            case "playlist": return id.hasPrefix("pl.") && plain(id, ".-_") ? .apple(country: country, kind: "playlist", id: id) : nil
            case "song": return number(id) ? .apple(country: country, kind: "song", id: id) : nil
            case "album":
                guard number(id) else { return nil }
                // a link to one song of an album carries the song's number as `i`
                let query = word.prefix { $0 != "#" }.drop { $0 != "?" }.dropFirst().split(separator: "&")
                guard let song = query.first(where: { $0.hasPrefix("i=") })?.dropFirst(2) else { return .apple(country: country, kind: "album", id: id) }
                return number(String(song)) ? .apple(country: country, kind: "song", id: String(song)) : nil
            default: return nil
            }
        default:
            return nil
        }
    }

    // MARK: Reading pages

    private static let changed = "The page could not be read. The service may have changed it."
    private static let notFound = "This playlist could not be found. Make it public or shareable first, then copy the link again."

    private static func script(_ id: String, in data: Data) throws -> [String: Any] {
        let html = String(decoding: data, as: UTF8.self)
        guard let mark = html.range(of: "id=\"\(id)\"", options: .literal),
              let open = html.range(of: ">", options: .literal, range: mark.upperBound..<html.endIndex),
              let close = html.range(of: "</script>", options: .literal, range: open.upperBound..<html.endIndex),
              let json = (try? JSONSerialization.jsonObject(with: Data(html[open.upperBound..<close.lowerBound].utf8))) as? [String: Any]
        else { throw AureonError.message(changed) }
        return json
    }

    private static func seconds(_ value: Any?) -> Double? { (value as? NSNumber).map { $0.doubleValue / 1000 }.flatMap { $0 > 0 ? $0 : nil } }

    /// `cut` is true for a playlist that fills the 100 places the page has.
    static func spotify(_ data: Data) throws -> (playlist: ImportedPlaylist, cut: Bool) {
        let props = (try script("__NEXT_DATA__", in: data)["props"] as? [String: Any])?["pageProps"] as? [String: Any]
        if (props?["status"] as? NSNumber)?.intValue == 404 { throw AureonError.message(notFound) }
        guard let state = props?["state"] as? [String: Any], let entity = (state["data"] as? [String: Any])?["entity"] as? [String: Any],
              let name = entity["name"] as? String ?? entity["title"] as? String else { throw AureonError.message(changed) }
        let type = entity["type"] as? String
        if type == "track" {
            let artists = (entity["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            return (ImportedPlaylist(name: name, songs: [ImportedSong(title: name, artist: artists.joined(separator: ", "), seconds: seconds(entity["duration"]))]), false)
        }
        guard let list = entity["trackList"] as? [[String: Any]] else { throw AureonError.message(changed) }
        let songs = list.compactMap { item -> ImportedSong? in
            guard item["entityType"] as? String ?? "track" == "track", let title = item["title"] as? String, !title.isEmpty else { return nil }
            // only comma plus no-break space parts two artists; a plain comma belongs to a name
            let artist = (item["subtitle"] as? String ?? "").replacingOccurrences(of: ",\u{00A0}", with: ", ")
            return ImportedSong(title: title, artist: artist, album: type == "album" ? name : "", seconds: seconds(item["duration"]))
        }
        if songs.isEmpty && !list.isEmpty && list.allSatisfy({ $0["title"] == nil }) { throw AureonError.message(changed) }
        return (ImportedPlaylist(name: name, songs: songs), type == "playlist" && list.count == 100)
    }

    /// `total` is how many songs the page says the list has.
    static func apple(_ data: Data, album: Bool) throws -> (playlist: ImportedPlaylist, total: Int?) {
        let first = (try script("serialized-server-data", in: data)["data"] as? [Any])?.first as? [String: Any]
        let sections = (first?["data"] as? [String: Any])?["sections"] as? [[String: Any]] ?? []
        func items(_ kind: String) -> [[String: Any]] { sections.filter { $0["itemKind"] as? String == kind }.flatMap { $0["items"] as? [[String: Any]] ?? [] } }
        guard let header = items("containerDetailHeaderLockup").first, let name = header["title"] as? String,
              sections.contains(where: { $0["itemKind"] as? String == "trackLockup" }) else { throw AureonError.message(changed) }
        let list = items("trackLockup")
        let songs = list.compactMap { item -> ImportedSong? in
            guard let title = item["title"] as? String, !title.isEmpty else { return nil }
            let from = (item["tertiaryLinks"] as? [[String: Any]])?.first?["title"] as? String
            return ImportedSong(title: title, artist: item["artistName"] as? String ?? "", album: album ? name : from ?? "", seconds: seconds(item["duration"]))
        }
        if songs.isEmpty && !list.isEmpty { throw AureonError.message(changed) }
        return (ImportedPlaylist(name: name, songs: songs), (header["trackCount"] as? NSNumber)?.intValue)
    }

    static func appleSong(_ data: Data) throws -> ImportedPlaylist {
        let first = (try script("serialized-server-data", in: data)["data"] as? [Any])?.first as? [String: Any]
        let sections = (first?["data"] as? [String: Any])?["sections"] as? [[String: Any]] ?? []
        let header = (sections.first { $0["itemKind"] as? String == "songDetailHeader" }?["items"] as? [[String: Any]])?.first
        guard let header, let title = header["title"] as? String, !title.isEmpty else { throw AureonError.message(changed) }
        return ImportedPlaylist(name: title, songs: [ImportedSong(title: title, artist: header["artists"] as? String ?? "", album: header["album"] as? String ?? "")])
    }

    // MARK: Fetching

    private struct Page: Sendable {
        var playlist: ImportedPlaylist
        var from: String
        var isSong = false
        var note: String? = nil
    }

    private static func get(_ url: URL, _ fetch: LinkTransport) async throws -> LinkAnswer {
        guard mayFetch(url) else { throw AureonError.message(notFound) }
        do {
            var answer = try await fetch(url)
            if answer.status == 429 {
                try await Task.sleep(nanoseconds: UInt64(min(30, max(0, answer.retryAfter ?? 1)) * 1_000_000_000))
                answer = try await fetch(url)
            }
            if answer.status == 404 { throw AureonError.message(notFound) }
            guard answer.status < 400 else { throw AureonError.message("The service did not answer (error \(answer.status)). Try again later.") }
            return answer
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost:
                throw AureonError.message("There is no connection to the internet. Check it and paste the link again.")
            default:
                throw AureonError.message("The service did not answer. Paste the link again.")
            }
        }
    }

    /// A short link ends at, or names, the full address.
    private static func full(_ answer: LinkAnswer) -> PlaylistLink? {
        if case .spotify(let kind, let id) = link(answer.url.absoluteString) { return .spotify(kind: kind, id: id) }
        let text = String(decoding: answer.data, as: UTF8.self)
        var from = text.startIndex
        while let hit = text.range(of: "https://open.spotify.com/", options: .literal, range: from..<text.endIndex) {
            let word = text[hit.lowerBound...].prefix { !$0.isWhitespace && !"\"'<>\\&".contains($0) }
            if let found = link(String(word)) { return found }
            from = hit.upperBound
        }
        return nil
    }

    private static func page(_ link: PlaylistLink, _ fetch: LinkTransport) async throws -> Page {
        var link = link
        if case .short = link {
            guard let found = full(try await get(link.url, fetch)) else { throw AureonError.message(notFound) }
            link = found
        }
        let data = try await get(link.url, fetch).data
        if case .apple(_, let kind, _) = link {
            if kind == "song" { return Page(playlist: try appleSong(data), from: "Apple Music link", isSong: true) }
            let read = try apple(data, album: kind == "album")
            let listed = read.playlist.songs.count
            let note = read.total.flatMap { $0 > listed ? "Apple Music listed only \(listed) of \($0) songs." : nil }
            return Page(playlist: read.playlist, from: "Apple Music link", note: note)
        }
        let read = try spotify(data)
        let note = read.cut ? "Spotify shares only the first 100 songs in a link. For the rest, select the songs in Spotify's desktop app, copy them, and paste here." : nil
        return Page(playlist: read.playlist, from: "Spotify link", isSong: link.isTrack, note: note)
    }

    /// Lists come back in the pasted order, with all single songs gathered into one where the first of them stood.
    static func read(_ pasted: [PlaylistLink], fetch: @escaping LinkTransport = { try await LinkSession.shared.get($0) },
                     progress: @escaping @Sendable (_ done: Int, _ total: Int) async -> Void = { _, _ in }) async -> LinkImport {
        var songLinks = 0
        let links = pasted.filter { link in
            guard link.isTrack else { return true }
            songLinks += 1
            return songLinks <= maxSongLinks
        }
        let total = links.filter(\.isTrack).count
        var results = [Result<Page, Error>?](repeating: nil, count: links.count)
        await withTaskGroup(of: (Int, Result<Page, Error>).self) { group in
            var next = 0, done = 0
            func job(_ i: Int) -> @Sendable () async -> (Int, Result<Page, Error>) {
                let link = links[i]
                return {
                    do { return (i, .success(try await page(link, fetch))) } catch { return (i, .failure(error)) }
                }
            }
            while next < min(4, links.count) { group.addTask(operation: job(next)); next += 1 }
            for await (i, result) in group {
                results[i] = result
                if links[i].isTrack { done += 1; await progress(done, total) }
                if next < links.count, group.addTaskUnlessCancelled(operation: job(next)) { next += 1 }
            }
        }

        var out = LinkImport(), songs: [ImportedSong] = [], songsFrom = "", place = 0, lost = 0, songProblem: String?
        func say(_ message: String) { if !out.messages.contains(message) { out.messages.append(message) } }
        for (link, result) in zip(links, results) {
            switch result {
            case .success(let page):
                if page.isSong {
                    if songs.isEmpty { place = out.lists.count; songsFrom = page.from }
                    songs += page.playlist.songs
                } else if page.playlist.songs.isEmpty {
                    say("No songs were found in this playlist.")
                } else {
                    out.lists.append((page.playlist, page.from))
                    if let note = page.note { say(note) }
                }
            case .failure(let error):
                if link.isTrack { lost += 1; songProblem = error.localizedDescription } else { say(error.localizedDescription) }
            case nil:
                break
            }
        }
        if !songs.isEmpty {
            out.lists.insert((ImportedPlaylist(name: "Pasted songs", songs: songs), songsFrom), at: place)
            if lost > 0 { say("\(lost) song link\(lost == 1 ? " could not be read and was" : "s could not be read and were") left out.") }
        } else if let songProblem {
            say(songProblem)
        }
        if songLinks > maxSongLinks { say("Only the first \(maxSongLinks) song links were read.") }
        return out
    }
}

/// HTTPS to the two services only, no cookies, and no answer larger than `PlaylistLinks.maxBytes`.
final class LinkSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = LinkSession()
    private struct Waiting { let done: CheckedContinuation<LinkAnswer, Error>; var data = Data(); var tooLarge = false }
    private let lock = NSLock()
    private var waiting: [Int: Waiting] = [:]
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20; c.timeoutIntervalForResource = 20
        c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.urlCache = nil; c.urlCredentialStorage = nil
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    func get(_ url: URL) async throws -> LinkAnswer {
        var request = URLRequest(url: url)
        request.setValue("Aureon/1.0", forHTTPHeaderField: "User-Agent")
        let task = locked { session }.dataTask(with: request)
        let id = task.taskIdentifier
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                locked { waiting[id] = Waiting(done: done) }
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            // before it is registered there is nobody to tell; the check after resume covers that
            if locked({ waiting[id] != nil }) { task.cancel() }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(PlaylistLinks.mayFetch) == true ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let tooLarge = response.expectedContentLength > Int64(PlaylistLinks.maxBytes)
        if tooLarge { locked { waiting[dataTask.taskIdentifier]?.tooLarge = true } }
        completionHandler(tooLarge ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let tooLarge = locked { () -> Bool in
            let id = dataTask.taskIdentifier
            waiting[id]?.data.append(data)
            guard (waiting[id]?.data.count ?? 0) > PlaylistLinks.maxBytes else { return false }
            waiting[id]?.tooLarge = true; waiting[id]?.data = Data()
            return true
        }
        if tooLarge { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let got = locked({ waiting.removeValue(forKey: task.taskIdentifier) }) else { return }
        if got.tooLarge { got.done.resume(throwing: AureonError.message("The page is too large to read.")) }
        else if let error { got.done.resume(throwing: error) }
        else if let response = task.response as? HTTPURLResponse, let url = response.url {
            let wait = (response.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init)
            got.done.resume(returning: LinkAnswer(data: got.data, status: response.statusCode, url: url, retryAfter: wait))
        } else {
            got.done.resume(throwing: URLError(.badServerResponse))
        }
    }
}
