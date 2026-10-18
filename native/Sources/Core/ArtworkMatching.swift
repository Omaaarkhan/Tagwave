import Foundation

/// What to search for. Album searches use album artist + album; singles and unreleased tracks fall back to artist + title.
struct ArtworkQuery: Equatable, Sendable {
    var artist: String
    var album: String
    var title: String = ""

    /// True when there's no album to search for, so providers should look up the track instead.
    var isTrackSearch: Bool { album.isEmpty && !title.isEmpty }
    var isEmpty: Bool { artist.isEmpty && album.isEmpty && title.isEmpty }

    /// Text shown in the sheet and used for display: "Artist – Album" or "Artist – Title".
    var summary: String {
        [artist, isTrackSearch ? title : album].filter { !$0.isEmpty }.joined(separator: " – ")
    }

    /// Builds a query from the tags of the tracks the artwork is for.
    static func from(tags: [[String: String]]) -> ArtworkQuery {
        func majority(_ field: String) -> String {
            let values = tags.map { ($0[field] ?? "").trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let counts = Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +)
            return counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key ?? ""
        }
        let albumArtist = majority("album_artist")
        let trackArtist = majority("artist")
        let artist = (albumArtist.isEmpty || albumArtist.lowercased() == "various artists") && !trackArtist.isEmpty && tags.count == 1
            ? trackArtist
            : (albumArtist.isEmpty ? trackArtist : albumArtist)
        let album = cleanArtworkTitle(majority("album"))
        let title = tags.count == 1 ? cleanArtworkTitle(majority("title")) : ""
        return ArtworkQuery(artist: cleanArtworkArtist(artist), album: album, title: title)
    }
}

// MARK: Normalizing

private let noisePatterns: [NSRegularExpression] = [
    // (feat. X), [ft X], (with X)
    #"\s*[\(\[](feat\.?|ft\.?|featuring|with)\s[^\)\]]*[\)\]]"#,
    // trailing "feat. X" without brackets
    #"\s+(feat\.?|ft\.?|featuring)\s.*$"#,
    // [Explicit], (Clean), (Explicit Version)
    #"\s*[\(\[](explicit|clean|dirty)( version)?[\)\]]"#,
    // - Single, - EP, (Single)
    #"\s*-\s*(single|ep)$"#,
    #"\s*[\(\[](single|ep)[\)\]]"#,
    // Remasters and editions: (2011 Remaster), [Remastered 2009], - Remastered, (Deluxe Edition), (Super Deluxe)
    #"\s*[\(\[][^\)\]]*\b(remaster(ed)?|deluxe|expanded|anniversary|bonus track|special edition|edition)\b[^\)\]]*[\)\]]"#,
    #"\s*-\s*(\d{4}\s+)?remaster(ed)?(\s+\d{4})?(\s+version)?$"#
].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

/// Removes featuring credits, explicit/clean markers, single/EP suffixes and remaster/edition tags from a title.
func cleanArtworkTitle(_ value: String) -> String {
    var result = value.trimmingCharacters(in: .whitespaces)
    var changed = true
    while changed {
        changed = false
        for pattern in noisePatterns {
            let range = NSRange(result.startIndex..., in: result)
            let replaced = pattern.stringByReplacingMatches(in: result, range: range, withTemplate: "")
            if replaced != result {
                result = replaced.trimmingCharacters(in: .whitespaces)
                changed = true
            }
        }
    }
    return result.isEmpty ? value.trimmingCharacters(in: .whitespaces) : result
}

/// Keeps the main artist: drops "feat. X" and anything after it.
func cleanArtworkArtist(_ value: String) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespaces)
    let pattern = try! NSRegularExpression(pattern: #"\s+(feat\.?|ft\.?|featuring)\s.*$"#, options: [.caseInsensitive])
    let result = pattern.stringByReplacingMatches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed), withTemplate: "")
    return result.isEmpty ? trimmed : result
}

/// Lowercase, no diacritics, "&" as "and", punctuation removed, single spaces, no leading "the".
func matchKey(_ value: String) -> String {
    var s = cleanArtworkTitle(value)
        .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        .lowercased()
    for (letter, plain) in ["æ": "ae", "œ": "oe", "ø": "o", "ß": "ss", "ł": "l", "đ": "d", "þ": "th", "&": " and "] {
        s = s.replacingOccurrences(of: letter, with: plain)
    }
    s = String(s.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
    var words = s.split(separator: " ").map(String.init)
    if words.count > 1, words.first == "the", words != ["the", "the"] { words.removeFirst() }
    return words.joined(separator: " ")
}

/// 0…1 similarity of two names after normalizing: 1 for equal keys, otherwise the better of
/// word overlap and character-bigram overlap, so "Sgt Pepper" ≈ "Sgt. Pepper's Lonely Hearts…" scores partially.
func nameSimilarity(_ a: String, _ b: String) -> Double {
    let x = matchKey(a), y = matchKey(b)
    if x.isEmpty || y.isEmpty { return 0 }
    if x == y { return 1 }
    let wordsX = Set(x.split(separator: " ")), wordsY = Set(y.split(separator: " "))
    let words = Double(2 * wordsX.intersection(wordsY).count) / Double(wordsX.count + wordsY.count)
    func bigrams(_ s: String) -> [String: Int] {
        let chars = Array(s.replacingOccurrences(of: " ", with: ""))
        guard chars.count > 1 else { return [String(chars): 1] }
        var result: [String: Int] = [:]
        for i in 0..<(chars.count - 1) { result[String(chars[i...i + 1]), default: 0] += 1 }
        return result
    }
    let bx = bigrams(x), by = bigrams(y)
    let shared = bx.reduce(0) { $0 + min($1.value, by[$1.key] ?? 0) }
    let dice = Double(2 * shared) / Double(bx.values.reduce(0, +) + by.values.reduce(0, +))
    return min(0.99, max(words, dice))
}

// MARK: Candidates and ranking

enum ArtworkSourceKind: String, CaseIterable, Sendable, Identifiable, Codable {
    case iTunes = "Apple Music"
    case deezer = "Deezer"
    case coverArtArchive = "Cover Art Archive"
    case lastFM = "Last.fm"
    case discogs = "Discogs"

    var id: String { rawValue }

    /// How much a source's images are trusted to be the official front cover.
    var trust: Double {
        switch self {
        case .coverArtArchive: return 1.0
        case .iTunes: return 0.95
        case .deezer: return 0.9
        case .discogs: return 0.75
        case .lastFM: return 0.6
        }
    }
}

struct ArtworkCandidate: Identifiable, Hashable, Sendable {
    var id: String { fullURL.absoluteString }
    var source: ArtworkSourceKind
    var artist: String
    var album: String
    /// Extra context shown under the title: the parent album of a track, a release type or year.
    var note: String = ""
    /// Small image for the grid.
    var thumbnailURL: URL
    /// Largest image the source offers.
    var fullURL: URL
    /// Tried in order when `fullURL` fails (for example a smaller size of the same image).
    var fallbackURLs: [URL] = []
    var width: Int?
    var height: Int?
    /// 0…1, how well the release matches the query. Set by `rankArtwork`.
    var match: Double = 0
    var score: Double = 0
    /// 64-bit average hash of the thumbnail, once it has loaded.
    var perceptualHash: UInt64?

    var shortSide: Int? { width.flatMap { w in height.map { min(w, $0) } } }
    var sizeText: String {
        guard let width, let height else { return "Size unknown" }
        return "\(width) × \(height)"
    }
    var isExactMatch: Bool { match >= 0.97 }
    var confidenceText: String {
        match >= 0.97 ? "Exact" : match >= 0.8 ? "High" : match >= 0.55 ? "Medium" : "Low"
    }
}

/// How well a candidate's artist and album match the query, 0…1.
/// The release title carries the score; a weak artist match scales it down sharply, so a tribute act
/// with the same album title doesn't look like a confident match.
func artworkMatchScore(_ candidate: ArtworkCandidate, query: ArtworkQuery) -> Double {
    let target = query.isTrackSearch ? query.title : query.album
    var release = target.isEmpty ? 0.5 : nameSimilarity(candidate.album, target)
    // A single is often named after the track; an album search may also hit a track's parent album.
    if query.isTrackSearch, release < 1, !query.album.isEmpty {
        release = max(release, nameSimilarity(candidate.album, query.album))
    }
    guard !query.artist.isEmpty else { return release * 0.85 }
    let artist = nameSimilarity(candidate.artist, query.artist)
    let artistFactor = artist >= 0.9 ? 1 : 0.4 + 0.6 * artist * artist
    return release * artistFactor
}

/// Scores and sorts candidates: match first, then resolution, squareness and source trust.
func rankArtwork(_ candidates: [ArtworkCandidate], query: ArtworkQuery) -> [ArtworkCandidate] {
    candidates.map { candidate in
        var c = candidate
        c.match = artworkMatchScore(c, query: query)
        let side = Double(c.shortSide ?? 600)
        let resolution = min(side, 3000) / 3000
        var squareness = 1.0
        if let w = c.width, let h = c.height, max(w, h) > 0 {
            squareness = 1 - Double(abs(w - h)) / Double(max(w, h))
        }
        c.score = 0.6 * c.match + 0.2 * resolution + 0.1 * squareness + 0.1 * c.source.trust
        return c
    }
    .sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
}

/// Removes candidates that point at the same image, keeping the first (highest-ranked) one.
func dedupeArtworkURLs(_ candidates: [ArtworkCandidate]) -> [ArtworkCandidate] {
    var seen = Set<String>()
    return candidates.filter { seen.insert($0.fullURL.absoluteString).inserted }
}

/// Picks the candidate a batch run may apply without review: one high-confidence match that's big enough.
/// Several strong matches only count as one when their thumbnails show the same picture.
func autoPickArtwork(_ ranked: [ArtworkCandidate], minimumSize: Int) -> ArtworkCandidate? {
    let strong = ranked.filter { $0.match >= 0.9 && ($0.shortSide ?? 0) >= minimumSize }
    guard let best = strong.first else { return nil }
    let sameImage = strong.allSatisfy { other in
        other.id == best.id || (other.perceptualHash.flatMap { a in best.perceptualHash.map { hammingDistance(a, $0) <= 10 } } ?? false)
    }
    return sameImage ? best : nil
}

// MARK: Perceptual duplicates

func hammingDistance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

/// Groups candidates whose thumbnails look the same and keeps the largest of each group.
func collapseVisualDuplicates(_ ranked: [ArtworkCandidate], threshold: Int = 6) -> [ArtworkCandidate] {
    var kept: [ArtworkCandidate] = []
    for candidate in ranked {
        guard let hash = candidate.perceptualHash else { kept.append(candidate); continue }
        if let index = kept.firstIndex(where: { other in
            other.perceptualHash.map { hammingDistance($0, hash) <= threshold } ?? false
        }) {
            // Same picture: keep whichever is larger, in the better-ranked slot.
            if (candidate.shortSide ?? 0) > (kept[index].shortSide ?? 0) {
                var replacement = candidate
                replacement.match = max(candidate.match, kept[index].match)
                kept[index] = replacement
            }
        } else {
            kept.append(candidate)
        }
    }
    return kept
}
