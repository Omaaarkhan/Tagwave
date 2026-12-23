import Foundation

// MARK: HTTP

/// Network access for artwork search, behind a protocol so tests can supply canned responses.
protocol ArtworkHTTP: Sendable {
    func get(_ url: URL, headers: [String: String]) async throws -> Data
    /// Pixel size of a remote image, read from the first bytes of the file only.
    func imageSize(_ url: URL) async -> (width: Int, height: Int)?
}

extension ArtworkHTTP {
    func json(_ url: URL, headers: [String: String] = [:]) async throws -> [String: Any] {
        let data = try await get(url, headers: headers.merging(["Accept": "application/json"]) { a, _ in a })
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }
}

/// Spaces out requests to each API host so searches stay inside the services' published rate limits.
actor RequestPacer {
    static let shared = RequestPacer()

    /// Minimum seconds between requests, per host. Image CDNs aren't paced.
    static let intervals: [String: TimeInterval] = [
        "musicbrainz.org": 1.1,           // 1 request per second
        "api.discogs.com": 1.1,           // 60 per minute with a token
        "itunes.apple.com": 3.0,          // about 20 per minute
        "api.deezer.com": 0.15,           // 50 per 5 seconds
        "ws.audioscrobbler.com": 0.25,    // 5 per second
        "coverartarchive.org": 0.2
    ]

    private var nextSlot: [String: Date] = [:]

    func wait(for url: URL) async {
        guard let host = url.host, let interval = Self.intervals[host] else { return }
        let now = Date()
        let slot = max(now, nextSlot[host] ?? now)
        nextSlot[host] = slot.addingTimeInterval(interval)
        let delay = slot.timeIntervalSince(now)
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
    }
}

struct LiveArtworkHTTP: ArtworkHTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 60
        config.httpAdditionalHeaders = ["User-Agent": OnlineLookup.userAgent]
        config.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 0)
        return URLSession(configuration: config)
    }()

    func get(_ url: URL, headers: [String: String]) async throws -> Data {
        await RequestPacer.shared.wait(for: url)
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await Self.session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ArtworkSearchError.http(host: url.host ?? "Server", status: http.statusCode)
        }
        return data
    }

    func imageSize(_ url: URL) async -> (width: Int, height: Int)? {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-131071", forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await Self.session.bytes(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        var data = Data()
        data.reserveCapacity(16_384)
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count % 2048 == 0 {
                    if let size = imagePixelSize(data) { return size }
                    if data.count >= 131_072 { break }
                }
            }
        } catch {
            return imagePixelSize(data)
        }
        return imagePixelSize(data)
    }
}

enum ArtworkSearchError: LocalizedError {
    case http(host: String, status: Int)
    case service(String)

    var errorDescription: String? {
        switch self {
        case .http(let host, 429), .http(let host, 503): return "\(host) is rate limiting requests. Try again in a minute."
        case .http(let host, let status): return "\(host) returned HTTP \(status)."
        case .service(let message): return message
        }
    }
}

// MARK: Providers

protocol ArtworkProvider: Sendable {
    var kind: ArtworkSourceKind { get }
    func search(_ query: ArtworkQuery, http: ArtworkHTTP) async throws -> [ArtworkCandidate]
}

private func url(_ base: String, _ items: [(String, String)]) -> URL {
    var components = URLComponents(string: base)!
    components.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
    return components.urlEscapingPlus
}

extension URLComponents {
    /// URLComponents leaves "+" alone, which servers read as a space.
    var urlEscapingPlus: URL {
        var copy = self
        copy.percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return copy.url!
    }
}

private func https(_ string: String?) -> URL? {
    guard let string, !string.isEmpty else { return nil }
    return URL(string: string.hasPrefix("http://") ? "https://" + string.dropFirst(7) : string)
}

/// Apple's iTunes Search API. No key. Artwork URLs can be resized up to 3000 × 3000 by editing the path.
struct ITunesArtworkProvider: ArtworkProvider {
    let kind = ArtworkSourceKind.iTunes

    func search(_ query: ArtworkQuery, http: ArtworkHTTP) async throws -> [ArtworkCandidate] {
        let term = [query.artist, query.isTrackSearch ? query.title : query.album].filter { !$0.isEmpty }.joined(separator: " ")
        guard !term.isEmpty else { return [] }
        let json = try await http.json(url("https://itunes.apple.com/search", [
            ("term", term), ("media", "music"), ("entity", query.isTrackSearch ? "song" : "album"), ("limit", "15")
        ]))
        return (json["results"] as? [[String: Any]] ?? []).compactMap { result in
            guard let small = result["artworkUrl100"] as? String, small.contains("100x100") else { return nil }
            let sized = { (size: String) in URL(string: small.replacingOccurrences(of: "100x100bb", with: "\(size)x\(size)bb")) }
            guard let full = sized("3000"), let thumb = sized("300") else { return nil }
            let collection = result["collectionName"] as? String ?? ""
            return ArtworkCandidate(source: kind,
                                    artist: result["artistName"] as? String ?? "",
                                    album: query.isTrackSearch ? (result["trackName"] as? String ?? collection) : collection,
                                    note: query.isTrackSearch ? collection : "",
                                    thumbnailURL: thumb, fullURL: full,
                                    fallbackURLs: [sized("1400"), sized("1000")].compactMap { $0 })
        }
    }
}

/// Deezer's public search API. No key. `cover_xl` is 1000 × 1000.
struct DeezerArtworkProvider: ArtworkProvider {
    let kind = ArtworkSourceKind.deezer

    func search(_ query: ArtworkQuery, http: ArtworkHTTP) async throws -> [ArtworkCandidate] {
        func quoted(_ s: String) -> String { "\"\(s.replacingOccurrences(of: "\"", with: ""))\"" }
        var parts: [String] = []
        if !query.artist.isEmpty { parts.append("artist:\(quoted(query.artist))") }
        if query.isTrackSearch {
            parts.append("track:\(quoted(query.title))")
        } else if !query.album.isEmpty {
            parts.append("album:\(quoted(query.album))")
        }
        guard !parts.isEmpty else { return [] }
        let endpoint = query.isTrackSearch ? "https://api.deezer.com/search/track" : "https://api.deezer.com/search/album"
        func fetch(_ q: String) async throws -> [[String: Any]] {
            let json = try await http.json(url(endpoint, [("q", q), ("limit", "15")]))
            if let error = json["error"] as? [String: Any] {
                throw ArtworkSearchError.service("Deezer: \(error["message"] as? String ?? "error")")
            }
            return json["data"] as? [[String: Any]] ?? []
        }
        // Field-qualified search is precise but misses some tracks; plain text catches those.
        var rows = try await fetch(parts.joined(separator: " "))
        if rows.isEmpty {
            rows = try await fetch([query.artist, query.isTrackSearch ? query.title : query.album].filter { !$0.isEmpty }.joined(separator: " "))
        }
        return rows.compactMap { result in
            let album = query.isTrackSearch ? (result["album"] as? [String: Any] ?? [:]) : result
            guard let full = https(album["cover_xl"] as? String), let thumb = https(album["cover_medium"] as? String) else { return nil }
            let artist = (result["artist"] as? [String: Any])?["name"] as? String ?? ""
            let albumTitle = album["title"] as? String ?? ""
            return ArtworkCandidate(source: kind, artist: artist,
                                    album: query.isTrackSearch ? (result["title"] as? String ?? albumTitle) : albumTitle,
                                    note: query.isTrackSearch ? albumTitle : "",
                                    thumbnailURL: thumb, fullURL: full, width: 1000, height: 1000)
        }
    }
}

/// MusicBrainz release-group search, then the Cover Art Archive's front image for the best few. No key.
struct CoverArtArchiveProvider: ArtworkProvider {
    let kind = ArtworkSourceKind.coverArtArchive

    func search(_ query: ArtworkQuery, http: ArtworkHTTP) async throws -> [ArtworkCandidate] {
        func escape(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let release = query.isTrackSearch ? query.title : query.album
        guard !release.isEmpty else { return [] }
        var lucene = "releasegroup:\"\(escape(release))\""
        if !query.artist.isEmpty { lucene += " AND artist:\"\(escape(query.artist))\"" }
        let json = try await http.json(url("https://musicbrainz.org/ws/2/release-group/", [("query", lucene), ("fmt", "json"), ("limit", "6")]))
        let groups = (json["release-groups"] as? [[String: Any]] ?? [])
            .filter { ($0["score"] as? Int ?? 100) >= 70 }
            .prefix(4)
        var candidates: [ArtworkCandidate] = []
        for group in groups {
            guard let id = group["id"] as? String else { continue }
            let artist = (group["artist-credit"] as? [[String: Any]] ?? [])
                .map { ($0["name"] as? String ?? "") + ($0["joinphrase"] as? String ?? "") }.joined()
            // 404 means the release group has no artwork; skip it rather than failing the whole source.
            guard let art = try? await http.json(URL(string: "https://coverartarchive.org/release-group/\(id)")!) else { continue }
            let images = art["images"] as? [[String: Any]] ?? []
            guard let front = images.first(where: { $0["front"] as? Bool == true }) ?? images.first,
                  let full = https(front["image"] as? String) else { continue }
            let thumbs = front["thumbnails"] as? [String: Any] ?? [:]
            let thumb = https(thumbs["500"] as? String ?? thumbs["large"] as? String) ?? full
            let fallback = https(thumbs["1200"] as? String)
            candidates.append(ArtworkCandidate(source: kind, artist: artist, album: group["title"] as? String ?? "",
                                               note: group["primary-type"] as? String ?? "",
                                               thumbnailURL: thumb, fullURL: full, fallbackURLs: [fallback].compactMap { $0 }))
        }
        return candidates
    }
}

/// Last.fm album.getInfo / track.getInfo. Needs the user's own API key. Image URLs without the size segment
/// return the originally uploaded file.
struct LastFMArtworkProvider: ArtworkProvider {
    let kind = ArtworkSourceKind.lastFM
    let apiKey: String
    /// Last.fm's grey star placeholder, returned when there's no real artwork.
    static let placeholderID = "2a96cbd8b46e442fc41c2b86b821562f"

    func search(_ query: ArtworkQuery, http: ArtworkHTTP) async throws -> [ArtworkCandidate] {
        guard !query.artist.isEmpty else { return [] }
        let json: [String: Any]
        if query.isTrackSearch {
            json = try await http.json(url("https://ws.audioscrobbler.com/2.0/", [
                ("method", "track.getInfo"), ("artist", query.artist), ("track", query.title),
                ("autocorrect", "1"), ("api_key", apiKey), ("format", "json")
            ]))
        } else {
            guard !query.album.isEmpty else { return [] }
            json = try await http.json(url("https://ws.audioscrobbler.com/2.0/", [
                ("method", "album.getInfo"), ("artist", query.artist), ("album", query.album),
                ("autocorrect", "1"), ("api_key", apiKey), ("format", "json")
            ]))
        }
        if let code = json["error"] as? Int {
            // 6 = not found; anything else (bad key, suspended, rate limit) is worth showing.
            if code == 6 { return [] }
            throw ArtworkSearchError.service("Last.fm: \(json["message"] as? String ?? "error \(code)")")
        }
        let album: [String: Any]
        let artist: String
        let title: String
        var note = ""
        if query.isTrackSearch {
            let track = json["track"] as? [String: Any] ?? [:]
            album = track["album"] as? [String: Any] ?? [:]
            artist = (track["artist"] as? [String: Any])?["name"] as? String ?? query.artist
            title = track["name"] as? String ?? query.title
            note = album["title"] as? String ?? ""
        } else {
            album = json["album"] as? [String: Any] ?? [:]
            artist = album["artist"] as? String ?? query.artist
            title = album["name"] as? String ?? query.album
        }
        let images = (album["image"] as? [[String: Any]] ?? []).compactMap { $0["#text"] as? String }.filter { !$0.isEmpty }
        guard let largest = images.last, !largest.contains(Self.placeholderID), let sized = URL(string: largest) else { return [] }
        let original = Self.originalURL(sized)
        return [ArtworkCandidate(source: kind, artist: artist, album: title, note: note,
                                 thumbnailURL: sized, fullURL: original, fallbackURLs: original == sized ? [] : [sized])]
    }

    /// `…/i/u/300x300/abc.jpg` → `…/i/u/abc.jpg`.
    static func originalURL(_ url: URL) -> URL {
        var parts = url.pathComponents
        guard parts.count >= 2, parts[parts.count - 2].range(of: #"^(\d+x\d+|ar0|\d+s)$"#, options: .regularExpression) != nil else { return url }
        parts.remove(at: parts.count - 2)
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.path = parts.joined(separator: "/").replacingOccurrences(of: "//", with: "/")
        return components.url ?? url
    }
}

/// Discogs database search. Needs the user's personal access token. One result per master release.
struct DiscogsArtworkProvider: ArtworkProvider {
    let kind = ArtworkSourceKind.discogs
    let token: String

    func search(_ query: ArtworkQuery, http: ArtworkHTTP) async throws -> [ArtworkCandidate] {
        var items: [(String, String)] = [("type", "release"), ("per_page", "15")]
        if !query.artist.isEmpty { items.append(("artist", query.artist)) }
        if query.isTrackSearch {
            items.append(("track", query.title))
        } else if !query.album.isEmpty {
            items.append(("release_title", query.album))
        } else {
            return []
        }
        let json = try await http.json(url("https://api.discogs.com/database/search", items),
                                       headers: ["Authorization": "Discogs token=\(token)"])
        var seenMasters = Set<Int>()
        return (json["results"] as? [[String: Any]] ?? []).compactMap { result in
            if let master = result["master_id"] as? Int, master != 0, !seenMasters.insert(master).inserted { return nil }
            guard let full = https(result["cover_image"] as? String), !full.lastPathComponent.hasSuffix(".gif"),
                  let thumb = https(result["thumb"] as? String) ?? Optional(full) else { return nil }
            // Discogs titles are "Artist - Release".
            let title = result["title"] as? String ?? ""
            let parts = title.components(separatedBy: " - ")
            let artist = parts.count > 1 ? parts[0].replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression) : query.artist
            let release = parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : title
            let note = [result["year"] as? String, (result["format"] as? [String])?.first].compactMap { $0 }.joined(separator: " · ")
            return ArtworkCandidate(source: kind, artist: artist, album: query.isTrackSearch ? query.title : release,
                                    note: note, thumbnailURL: thumb, fullURL: full)
        }
    }
}

// MARK: Search

struct ArtworkSourceResult: Sendable {
    var source: ArtworkSourceKind
    var candidates: [ArtworkCandidate]
    var error: String?
}

enum ArtworkSearch {
    /// The providers that can run with the keys the user has set up.
    static func providers(lastFMKey: String?, discogsToken: String?) -> [ArtworkProvider] {
        var list: [ArtworkProvider] = [ITunesArtworkProvider(), DeezerArtworkProvider(), CoverArtArchiveProvider()]
        if let lastFMKey, !lastFMKey.isEmpty { list.append(LastFMArtworkProvider(apiKey: lastFMKey)) }
        if let discogsToken, !discogsToken.isEmpty { list.append(DiscogsArtworkProvider(token: discogsToken)) }
        return list
    }

    /// Queries every provider at once and yields each one's results as it finishes.
    static func run(_ query: ArtworkQuery, providers: [ArtworkProvider], http: ArtworkHTTP) -> AsyncStream<ArtworkSourceResult> {
        AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: ArtworkSourceResult.self) { group in
                    for provider in providers {
                        group.addTask {
                            do {
                                let found = try await provider.search(query, http: http)
                                return ArtworkSourceResult(source: provider.kind, candidates: found)
                            } catch is CancellationError {
                                return ArtworkSourceResult(source: provider.kind, candidates: [], error: nil)
                            } catch {
                                return ArtworkSourceResult(source: provider.kind, candidates: [], error: error.localizedDescription)
                            }
                        }
                    }
                    for await result in group { continuation.yield(result) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Fills in pixel sizes the providers didn't report by reading each image's header, a few at a time.
    static func probeSizes(_ candidates: [ArtworkCandidate], http: ArtworkHTTP, width: Int = 6) async -> [ArtworkCandidate] {
        var result = candidates
        let missing = candidates.indices.filter { candidates[$0].width == nil }
        await withTaskGroup(of: (Int, (width: Int, height: Int)?).self) { group in
            var iterator = missing.makeIterator()
            func addNext(_ group: inout TaskGroup<(Int, (width: Int, height: Int)?)>) {
                guard let index = iterator.next() else { return }
                let url = candidates[index].fullURL
                group.addTask { (index, await http.imageSize(url)) }
            }
            for _ in 0..<width { addNext(&group) }
            for await (index, size) in group {
                if let size {
                    result[index].width = size.width
                    result[index].height = size.height
                }
                addNext(&group)
            }
        }
        return result
    }

    /// Downloads the full image, trying fallbacks in order.
    static func download(_ candidate: ArtworkCandidate, http: ArtworkHTTP) async throws -> Data {
        var lastError: Error = ArtworkSearchError.service("No image URL.")
        for url in [candidate.fullURL] + candidate.fallbackURLs {
            do {
                let data = try await http.get(url, headers: [:])
                if imagePixelSize(data) != nil { return data }
                lastError = ArtworkSearchError.service("\(url.host ?? "The server") didn't return an image.")
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
