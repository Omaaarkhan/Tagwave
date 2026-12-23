import Foundation

enum LookupSource: String, CaseIterable, Identifiable, Sendable {
    case musicBrainz = "MusicBrainz"
    case discogs = "Discogs"
    var id: String { rawValue }
}

struct ReleaseSummary: Identifiable, Hashable, Sendable {
    var id: String
    var source: LookupSource
    var title: String
    var artist: String
    var date: String
    var country: String
    var format: String
    var label: String
    var trackCount: Int?
    var score: Int?
    var resourceURL: String?
}

struct ReleaseTrack: Hashable, Sendable {
    var disc: Int
    var number: Int
    var title: String
    var artist: String
    var seconds: Int?
}

struct ReleaseDetail: Sendable {
    var summary: ReleaseSummary
    var albumArtist: String
    var date: String
    var label: String
    var genre: String
    var tracks: [ReleaseTrack]
    var coverURL: URL?

    var discCount: Int { Set(tracks.map(\.disc)).count }
    func trackCount(onDisc disc: Int) -> Int { tracks.filter { $0.disc == disc }.count }
}

enum OnlineLookup {
    static let userAgent = "\(appName)/\(appVersion) (+https://github.com/Omaaarkhan/Tagwave)"

    static func fetchJSON(_ url: URL, token: String? = nil) async throws -> Any {
        await RequestPacer.shared.wait(for: url)
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty {
            request.setValue("Discogs token=\(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ToolError.badData("\(url.host ?? "Server") returned HTTP \(http.statusCode).")
        }
        return try JSONSerialization.jsonObject(with: data)
    }

    static func fetchData(_ url: URL, token: String? = nil) async throws -> Data {
        await RequestPacer.shared.wait(for: url)
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        // The address comes from a server's answer, so the token only goes to Discogs itself.
        let host = url.host ?? ""
        let isDiscogs = host == "discogs.com" || host.hasSuffix(".discogs.com")
        if let token, !token.isEmpty, isDiscogs, url.scheme == "https" {
            request.setValue("Discogs token=\(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ToolError.badData("Artwork download returned HTTP \(http.statusCode).")
        }
        return data
    }

    // MARK: Search

    static func search(_ source: LookupSource, artist: String, album: String, token: String?) async throws -> [ReleaseSummary] {
        switch source {
        case .musicBrainz: return try await searchMusicBrainz(artist: artist, album: album)
        case .discogs: return try await searchDiscogs(artist: artist, album: album, token: token ?? "")
        }
    }

    static func release(_ summary: ReleaseSummary, token: String?) async throws -> ReleaseDetail {
        switch summary.source {
        case .musicBrainz: return try await musicBrainzRelease(summary)
        case .discogs: return try await discogsRelease(summary, token: token ?? "")
        }
    }

    private static func artistCredit(_ value: Any?) -> String {
        guard let credits = value as? [[String: Any]] else { return "" }
        return credits.map { ($0["name"] as? String ?? "") + ($0["joinphrase"] as? String ?? "") }.joined()
    }

    private static func escapeLucene(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func searchMusicBrainz(artist: String, album: String) async throws -> [ReleaseSummary] {
        var terms: [String] = []
        if !artist.isEmpty { terms.append("artist:\"\(escapeLucene(artist))\"") }
        if !album.isEmpty { terms.append("release:\"\(escapeLucene(album))\"") }
        guard !terms.isEmpty else { return [] }
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/")!
        components.queryItems = [
            URLQueryItem(name: "query", value: terms.joined(separator: " AND ")),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "25")
        ]
        let json = try await fetchJSON(components.urlEscapingPlus) as? [String: Any] ?? [:]
        let releases = json["releases"] as? [[String: Any]] ?? []
        return releases.compactMap { release in
            guard let id = release["id"] as? String else { return nil }
            let media = release["media"] as? [[String: Any]] ?? []
            let formats = media.compactMap { $0["format"] as? String }
            let formatText = formats.isEmpty ? "" : (Set(formats).count == 1 && formats.count > 1 ? "\(formats.count)×\(formats[0])" : formats.joined(separator: " + "))
            let labels = (release["label-info"] as? [[String: Any]] ?? []).compactMap { ($0["label"] as? [String: Any])?["name"] as? String }
            return ReleaseSummary(id: id, source: .musicBrainz,
                                  title: release["title"] as? String ?? "",
                                  artist: artistCredit(release["artist-credit"]),
                                  date: release["date"] as? String ?? "",
                                  country: release["country"] as? String ?? "",
                                  format: formatText,
                                  label: labels.first ?? "",
                                  trackCount: release["track-count"] as? Int,
                                  score: release["score"] as? Int)
        }
    }

    static func musicBrainzRelease(_ summary: ReleaseSummary) async throws -> ReleaseDetail {
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/\(summary.id)")!
        components.queryItems = [
            URLQueryItem(name: "inc", value: "recordings+artist-credits+labels+genres"),
            URLQueryItem(name: "fmt", value: "json")
        ]
        let release = try await fetchJSON(components.url!) as? [String: Any] ?? [:]
        let albumArtist = artistCredit(release["artist-credit"])
        var tracks: [ReleaseTrack] = []
        for (index, medium) in (release["media"] as? [[String: Any]] ?? []).enumerated() {
            let disc = medium["position"] as? Int ?? index + 1
            for (trackIndex, track) in (medium["tracks"] as? [[String: Any]] ?? []).enumerated() {
                let credit = artistCredit(track["artist-credit"])
                let length = (track["length"] as? Int) ?? ((track["recording"] as? [String: Any])?["length"] as? Int)
                tracks.append(ReleaseTrack(disc: disc,
                                           number: track["position"] as? Int ?? trackIndex + 1,
                                           title: track["title"] as? String ?? "",
                                           artist: credit.isEmpty ? albumArtist : credit,
                                           seconds: length.map { Int((Double($0) / 1000).rounded()) }))
            }
        }
        let labels = (release["label-info"] as? [[String: Any]] ?? []).compactMap { ($0["label"] as? [String: Any])?["name"] as? String }
        let genres = (release["genres"] as? [[String: Any]] ?? []).sorted { ($0["count"] as? Int ?? 0) > ($1["count"] as? Int ?? 0) }
        let hasFront = ((release["cover-art-archive"] as? [String: Any])?["front"] as? Bool) ?? false
        return ReleaseDetail(summary: summary,
                             albumArtist: albumArtist,
                             date: release["date"] as? String ?? summary.date,
                             label: labels.first ?? "",
                             genre: (genres.first?["name"] as? String).map(smartTitleCase) ?? "",
                             tracks: tracks,
                             coverURL: hasFront ? URL(string: "https://coverartarchive.org/release/\(summary.id)/front-1200") : nil)
    }

    static func searchDiscogs(artist: String, album: String, token: String) async throws -> [ReleaseSummary] {
        guard !token.isEmpty else { throw ToolError.badData("Add a Discogs personal access token in Settings to search Discogs.") }
        var components = URLComponents(string: "https://api.discogs.com/database/search")!
        components.queryItems = [
            URLQueryItem(name: "type", value: "release"),
            URLQueryItem(name: "per_page", value: "25")
        ]
        if !artist.isEmpty { components.queryItems?.append(URLQueryItem(name: "artist", value: artist)) }
        if !album.isEmpty { components.queryItems?.append(URLQueryItem(name: "release_title", value: album)) }
        let json = try await fetchJSON(components.urlEscapingPlus, token: token) as? [String: Any] ?? [:]
        let results = json["results"] as? [[String: Any]] ?? []
        return results.compactMap { result in
            guard let id = result["id"] as? Int else { return nil }
            let full = result["title"] as? String ?? ""
            let parts = full.components(separatedBy: " - ")
            let artistName = parts.count > 1 ? parts[0] : ""
            let title = parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : full
            return ReleaseSummary(id: String(id), source: .discogs,
                                  title: title, artist: artistName,
                                  date: "\(result["year"] ?? "")",
                                  country: result["country"] as? String ?? "",
                                  format: (result["format"] as? [String] ?? []).prefix(2).joined(separator: ", "),
                                  label: (result["label"] as? [String])?.first ?? "",
                                  trackCount: nil, score: nil,
                                  resourceURL: result["resource_url"] as? String)
        }
    }

    /// Discogs gives an unknown year as 0.
    private static func discogsYear(_ value: Any?) -> String? {
        guard let value, let year = Int("\(value)"), year > 0 else { return nil }
        return String(year)
    }

    static func discogsRelease(_ summary: ReleaseSummary, token: String) async throws -> ReleaseDetail {
        guard let resource = summary.resourceURL ?? Optional("https://api.discogs.com/releases/\(summary.id)"),
              let url = URL(string: resource) else { throw ToolError.badData("Invalid Discogs release.") }
        let release = try await fetchJSON(url, token: token) as? [String: Any] ?? [:]
        func names(_ value: Any?) -> String {
            // Discogs disambiguates artists as "Name (2)"; strip that suffix.
            (value as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                .map { $0.replacingOccurrences(of: " \\(\\d+\\)$", with: "", options: .regularExpression) }
                .joined(separator: ", ")
        }
        let albumArtist = names(release["artists"])
        var tracks: [ReleaseTrack] = []
        var counters: [Int: Int] = [:]
        for track in release["tracklist"] as? [[String: Any]] ?? [] where (track["type_"] as? String ?? "track") == "track" {
            let position = track["position"] as? String ?? ""
            var disc = 1
            if let dash = position.firstIndex(where: { $0 == "-" || $0 == "." }), let d = Int(position[..<dash].filter(\.isNumber)) {
                disc = d
            }
            counters[disc, default: 0] += 1
            let duration = (track["duration"] as? String ?? "").split(separator: ":").compactMap { Int($0) }
            let seconds = duration.count == 2 ? duration[0] * 60 + duration[1] : (duration.count == 3 ? duration[0] * 3600 + duration[1] * 60 + duration[2] : nil)
            let credit = names(track["artists"])
            tracks.append(ReleaseTrack(disc: disc, number: counters[disc]!, title: track["title"] as? String ?? "",
                                       artist: credit.isEmpty ? albumArtist : credit, seconds: seconds))
        }
        let images = release["images"] as? [[String: Any]] ?? []
        let primary = images.first { ($0["type"] as? String) == "primary" } ?? images.first
        return ReleaseDetail(summary: summary,
                             albumArtist: albumArtist,
                             date: discogsYear(release["year"]) ?? discogsYear(summary.date) ?? "",
                             label: ((release["labels"] as? [[String: Any]])?.first?["name"] as? String ?? "")
                                .replacingOccurrences(of: " \\(\\d+\\)$", with: "", options: .regularExpression),
                             genre: (release["styles"] as? [String])?.first ?? (release["genres"] as? [String])?.first ?? "",
                             tracks: tracks,
                             coverURL: (primary?["uri"] as? String).flatMap(URL.init(string:)))
    }
}

// MARK: Matching files to release tracks

enum MatchQuality: Sendable {
    case strong, weak, none
}

struct TrackMatch: Sendable {
    var trackIndex: Int?
    var quality: MatchQuality
    var reason: String
}

private func normalizedTitle(_ value: String) -> String {
    value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
}

/// Similarity between two titles in 0...1 (1 = identical after normalising).
func titleSimilarity(_ a: String, _ b: String) -> Double {
    let x = Array(normalizedTitle(a)), y = Array(normalizedTitle(b))
    if x.isEmpty || y.isEmpty { return 0 }
    if x == y { return 1 }
    var previous = Array(0...y.count)
    for i in 1...x.count {
        var current = [i] + Array(repeating: 0, count: y.count)
        for j in 1...y.count {
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
        }
        previous = current
    }
    return 1 - Double(previous[y.count]) / Double(max(x.count, y.count))
}

/// Pairs files with release tracks: by disc/track number where the title agrees, then by title, then by
/// number alone, then by remaining position. Returns one match per file, in the order given.
func matchFilesToTracks(files: [AudioItem], tracks: [ReleaseTrack]) -> [TrackMatch] {
    var result = Array(repeating: TrackMatch(trackIndex: nil, quality: .none, reason: "No matching track"), count: files.count)
    var usedTracks = Set<Int>()

    let numbered = files.allSatisfy { $0.trackNumber != nil }
    func trackWithSameNumber(as file: AudioItem) -> Int? {
        guard numbered else { return nil }
        let index = tracks.firstIndex { $0.disc == file.discNumber ?? 1 && $0.number == file.trackNumber }
        return index.flatMap { usedTracks.contains($0) ? nil : $0 }
    }

    // 1. Disc + track numbers, unless the title says otherwise: one extra intro on the release shifts every number.
    for (fi, file) in files.enumerated() {
        guard let ti = trackWithSameNumber(as: file) else { continue }
        let title = file.tags["title"] ?? ""
        guard title.isEmpty || titleSimilarity(title, tracks[ti].title) > 0.5 else { continue }
        result[fi] = TrackMatch(trackIndex: ti, quality: .strong, reason: "Matched by track number")
        usedTracks.insert(ti)
    }

    // 2. Titles.
    for (fi, file) in files.enumerated() where result[fi].trackIndex == nil {
        let title = file.tags["title"] ?? ""
        guard !title.isEmpty else { continue }
        var best: (Int, Double)?
        for (ti, track) in tracks.enumerated() where !usedTracks.contains(ti) {
            let s = titleSimilarity(title, track.title)
            if s > (best?.1 ?? 0) { best = (ti, s) }
        }
        if let (ti, s) = best, s >= 0.75 {
            result[fi] = TrackMatch(trackIndex: ti, quality: s >= 0.9 ? .strong : .weak, reason: "Matched by title")
            usedTracks.insert(ti)
        }
    }

    // 3. The number alone.
    for (fi, file) in files.enumerated() where result[fi].trackIndex == nil {
        guard let ti = trackWithSameNumber(as: file) else { continue }
        result[fi] = TrackMatch(trackIndex: ti, quality: .weak, reason: "Track number matches, title differs")
        usedTracks.insert(ti)
    }

    // 4. Remaining files take remaining tracks in order.
    var remaining = tracks.indices.filter { !usedTracks.contains($0) }.makeIterator()
    for fi in files.indices where result[fi].trackIndex == nil {
        guard let ti = remaining.next() else { break }
        let fileSeconds = Int(files[fi].technical["duration_seconds"] ?? "")
        let close = fileSeconds != nil && tracks[ti].seconds != nil && abs(fileSeconds! - tracks[ti].seconds!) <= 3
        result[fi] = TrackMatch(trackIndex: ti, quality: .weak, reason: close ? "Matched by position and length" : "Matched by position")
    }
    return result
}
