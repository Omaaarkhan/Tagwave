import Foundation

struct AlbumGroup: Identifiable, Equatable {
    let id: String
    var title: String
    var artist: String
    var folder: URL
    /// Tracks sorted by disc, track number, then filename.
    var items: [AudioItem]
    var hasAlbumTag: Bool

    var itemIDs: [UUID] { items.map(\.id) }
    var coverItem: AudioItem? { items.first { $0.hasCover } }
    var totalSeconds: Int { items.reduce(0) { $0 + (Int($1.technical["duration_seconds"] ?? "") ?? 0) } }
    var isDirty: Bool { items.contains { $0.isDirty } }
}

private let discFolderRegex = try! NSRegularExpression(pattern: "^(cd|disc|disk)\\s*\\d+$", options: [.caseInsensitive])

/// The folder an album lives in, treating "CD1"/"Disc 2" subfolders as part of their parent.
func albumRootFolder(for url: URL) -> URL {
    let folder = url.deletingLastPathComponent()
    let name = folder.lastPathComponent
    if discFolderRegex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil {
        return folder.deletingLastPathComponent()
    }
    return folder
}

func mostCommon(_ values: [String]) -> (value: String, count: Int)? {
    var counts: [String: Int] = [:]
    var order: [String] = []
    for v in values where !v.isEmpty {
        if counts[v] == nil { order.append(v) }
        counts[v, default: 0] += 1
    }
    guard let best = order.max(by: { counts[$0]! < counts[$1]! }) else { return nil }
    return (best, counts[best]!)
}

func sortAlbumTracks(_ items: [AudioItem]) -> [AudioItem] {
    items.sorted { a, b in
        let da = a.discNumber ?? 1, db = b.discNumber ?? 1
        if da != db { return da < db }
        switch (a.trackNumber, b.trackNumber) {
        case let (x?, y?) where x != y: return x < y
        case (.some, nil): return true
        case (nil, .some): return false
        default: return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }
    }
}

/// Groups items into albums by album title within the same album folder. Items without an album group by folder.
/// Album artist is deliberately not part of the key, so a track with a stray album artist still lands in its album
/// and shows up as a health issue.
func groupAlbums(_ items: [AudioItem]) -> [AlbumGroup] {
    var buckets: [String: [AudioItem]] = [:]
    var order: [String] = []
    for item in items {
        let album = (item.tags["album"] ?? "").trimmingCharacters(in: .whitespaces)
        let root = albumRootFolder(for: item.url)
        let key = album.isEmpty ? "folder|\(root.path)" : "album|\(album.lowercased())|\(root.path)"
        if buckets[key] == nil { order.append(key) }
        buckets[key, default: []].append(item)
    }
    let groups = order.map { key -> AlbumGroup in
        let members = sortAlbumTracks(buckets[key]!)
        let album = mostCommon(members.map { ($0.tags["album"] ?? "").trimmingCharacters(in: .whitespaces) })?.value ?? ""
        let artist = mostCommon(members.map { $0.tags["album_artist"] ?? "" })?.value
            ?? mostCommon(members.map { $0.tags["artist"] ?? "" })?.value ?? ""
        let root = albumRootFolder(for: members[0].url)
        return AlbumGroup(id: key, title: album.isEmpty ? root.lastPathComponent : album, artist: artist,
                          folder: root, items: members, hasAlbumTag: !album.isEmpty)
    }
    return groups.sorted {
        let a = $0.artist.localizedStandardCompare($1.artist)
        if a != .orderedSame { return a == .orderedAscending }
        return $0.title.localizedStandardCompare($1.title) == .orderedAscending
    }
}

struct HealthIssue: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Tracks disagree on a field; `suggested` is the majority value, `count` how many tracks differ from it.
        case inconsistentField(field: String, suggested: String, count: Int)
        case missingAlbumArtist(suggested: String)
        case missingArtwork(sourceID: UUID?, missing: Int)
        /// The smallest embedded artwork is below the minimum size; `pixels` is its shorter side.
        case lowResArtwork(pixels: Int)
        case trackNumbering(String)
        case missingTotals
        case unreadable(Int)
    }

    var kind: Kind
    var message: String
    var fixTitle: String?

    var id: String { message }
}

func albumHealth(_ album: AlbumGroup, minimumArtworkSize: Int = 1000) -> [HealthIssue] {
    var issues: [HealthIssue] = []
    let items = album.items
    let total = items.count
    guard total > 0 else { return [] }

    let unreadable = items.filter(\.hasError).count
    if unreadable > 0 {
        issues.append(HealthIssue(kind: .unreadable(unreadable),
                                  message: "\(unreadable) \(unreadable == 1 ? "file" : "files") couldn't be read.", fixTitle: nil))
    }

    if album.hasAlbumTag {
        let albumArtists = items.map { $0.tags["album_artist"] ?? "" }
        if albumArtists.allSatisfy(\.isEmpty) {
            let artists = Set(items.map { $0.tags["artist"] ?? "" }.filter { !$0.isEmpty })
            let suggested = artists.count == 1 ? artists.first! : (artists.isEmpty ? "" : "Various Artists")
            if !suggested.isEmpty {
                issues.append(HealthIssue(kind: .missingAlbumArtist(suggested: suggested),
                                          message: "No album artist is set.", fixTitle: "Use \"\(suggested)\""))
            }
        }
    }

    for field in ["album", "album_artist", "date", "genre"] {
        let values = items.map { ($0.tags[field] ?? "").trimmingCharacters(in: .whitespaces) }
        let distinct = Set(values)
        guard distinct.count > 1, let (suggested, count) = mostCommon(values) else { continue }
        if field == "album_artist" && values.allSatisfy(\.isEmpty) { continue }
        let differing = total - count
        let label = displayName(field).lowercased()
        let message: String
        if differing == 1, let odd = items.first(where: { ($0.tags[field] ?? "").trimmingCharacters(in: .whitespaces) != suggested }) {
            let oddValue = (odd.tags[field] ?? "").trimmingCharacters(in: .whitespaces)
            let name = odd.trackNumber.map { "Track \($0)" } ?? odd.url.lastPathComponent
            message = oddValue.isEmpty
                ? "\(name) has no \(label). The other \(count) say \"\(suggested)\"."
                : "\(name) has a different \(label): \"\(oddValue)\". The other \(count) say \"\(suggested)\"."
        } else {
            message = "\(differing) tracks have a different \(label) from the other \(count) (\"\(suggested)\")."
        }
        issues.append(HealthIssue(kind: .inconsistentField(field: field, suggested: suggested, count: differing),
                                  message: message, fixTitle: "Use \"\(suggested)\""))
    }

    let missingArt = items.filter { !$0.hasCover }.count
    if missingArt > 0 {
        let source = album.coverItem?.id
        let message = missingArt == total ? "No artwork." : "\(missingArt) of \(total) tracks have no artwork."
        let fix = source == nil ? "Find Artwork…" : "Copy artwork to \(missingArt)"
        issues.append(HealthIssue(kind: .missingArtwork(sourceID: source, missing: missingArt), message: message, fixTitle: fix))
    } else if minimumArtworkSize > 0, let smallest = items.compactMap(\.coverPixels).min(), smallest < minimumArtworkSize {
        issues.append(HealthIssue(kind: .lowResArtwork(pixels: smallest),
                                  message: "Artwork is only \(smallest) px, below the \(minimumArtworkSize) px minimum.",
                                  fixTitle: "Find Artwork…"))
    }

    var numberingProblem: String?
    let byDisc = Dictionary(grouping: items) { $0.discNumber ?? 1 }
    for disc in byDisc.keys.sorted() {
        let tracks = byDisc[disc]!
        let numbers = tracks.compactMap(\.trackNumber)
        let prefix = byDisc.count > 1 ? "Disc \(disc): " : ""
        if numbers.count < tracks.count {
            let missing = tracks.count - numbers.count
            numberingProblem = "\(prefix)\(missing) \(missing == 1 ? "track has" : "tracks have") no track number."
        } else if Set(numbers).count < numbers.count {
            numberingProblem = "\(prefix)Some tracks share the same number."
        } else if let maxNumber = numbers.max(), maxNumber != numbers.count || numbers.min() != 1 {
            // Only the first few are shown, and a track number can be huge (some podcasts use the date).
            let present = Set(numbers)
            let missing = Array((1...max(maxNumber, 1)).lazy.filter { !present.contains($0) }.prefix(5))
            numberingProblem = missing.isEmpty
                ? "\(prefix)Track numbers don't start at 1."
                : "\(prefix)Track numbers skip \(missing.prefix(4).map(String.init).joined(separator: ", "))\(missing.count > 4 ? "…" : "")."
        }
        if numberingProblem != nil { break }
    }
    if let numberingProblem {
        issues.append(HealthIssue(kind: .trackNumbering(numberingProblem), message: numberingProblem, fixTitle: "Number by filename order"))
    } else if items.contains(where: { splitNumberPair($0.tags["track"] ?? "").total.isEmpty }) {
        issues.append(HealthIssue(kind: .missingTotals, message: "Track totals are missing.", fixTitle: "Add totals"))
    }

    return issues
}
