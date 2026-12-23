import Foundation

let appName = "Tagwave"
/// Keep in step with CFBundleShortVersionString in scripts/build_app.sh.
let appVersion = "1.0.0"

let supportedExtensions: Set<String> = [
    "mp3", "mp4", "m4a", "m4b", "m4v", "mka", "mkv", "flac", "ogg", "oga", "opus",
    "aif", "aiff", "dsf", "mpc", "wv", "wav", "webm", "wma"
]

/// Fields every item carries (empty string when absent), in inspector order.
let commonFields = [
    "title", "artist", "album", "album_artist", "date", "genre", "track", "disc",
    "composer", "comment", "bpm", "grouping", "copyright", "publisher", "encoded_by"
]

/// Fields shown at the top of the inspector. The rest live under "More fields".
let primaryFields = ["title", "artist", "album", "album_artist", "date", "genre"]
let secondaryFields = ["composer", "comment", "bpm", "grouping", "copyright", "publisher", "encoded_by"]

/// Fields offered in tool sheets (replace, case conversion, tag to tag).
let editableTextFields = ["title", "artist", "album", "album_artist", "genre", "composer", "comment", "grouping", "publisher", "copyright"]

/// Formats ffmpeg can read but has no way to write.
let readOnlyExtensions: Set<String> = ["dsf", "mpc"]

/// ID3v2 picture types by number, with the names ffmpeg uses for them.
let ffmpegCoverTypes = [
    "Other", "32x32 pixels 'file icon'", "Other file icon", "Cover (front)", "Cover (back)",
    "Leaflet page", "Media (e.g. label side of CD)", "Lead artist/lead performer/soloist", "Artist/performer",
    "Conductor", "Band/Orchestra", "Composer", "Lyricist/text writer", "Recording Location", "During recording",
    "During performance", "Movie/video screen capture", "A bright coloured fish", "Illustration",
    "Band/artist logotype", "Publisher/Studio logotype"
]

/// The same types with names for menus.
let coverTypeNames = [
    "Other", "32x32 pixels file icon", "Other file icon", "Cover (front)", "Cover (back)",
    "Leaflet page", "Media", "Lead artist", "Artist", "Conductor", "Band", "Composer",
    "Lyricist", "Recording location", "During recording", "During performance",
    "Movie/video screen capture", "A bright coloured fish", "Illustration", "Band/artist logotype", "Publisher/studio logotype"
]

func displayName(_ field: String) -> String {
    switch field {
    case "album_artist": return "Album artist"
    case "date": return "Year"
    case "track": return "Track"
    case "track.number": return "Track number"
    case "track.total": return "Total tracks"
    case "disc.number": return "Disc number"
    case "disc.total": return "Total discs"
    case "disc": return "Disc"
    case "bpm": return "BPM"
    case "encoded_by": return "Encoded by"
    case "sample_rate": return "Sample rate"
    case "filename": return "Filename"
    case "duration": return "Time"
    default:
        let spaced = field.replacingOccurrences(of: "_", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }
}

func normalizeKey(_ key: String) -> String {
    let lowered = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let collapsed = lowered.replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
    switch collapsed {
    case "albumartist", "album_artist": return "album_artist"
    case "tracknumber": return "track"
    case "discnumber", "disk": return "disc"
    case "year": return "date"
    case "description", "comments": return "comment"
    case "encodedby": return "encoded_by"
    case "tbpm": return "bpm"
    case "tit1", "contentgroup": return "grouping"
    default: return collapsed
    }
}

/// The field a tag read from a file belongs to. Unlike in text the user types, "description" isn't taken to mean
/// the comment, because podcasts and audiobooks have both.
func fieldName(forTag key: String) -> String {
    let name = nameOfID3Comment(key.trimmingCharacters(in: .whitespaces))
    return name.lowercased() == "description" ? "description" : normalizeKey(name)
}

/// ffmpeg 9 adds the language to an ID3 comment's name, and the comment's own name if it has one: "comment-eng",
/// "comment-iTunNORM-eng". Older versions report those as "comment" and "iTunNORM", which this returns for both.
private func nameOfID3Comment(_ key: String) -> String {
    var parts = key.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
    guard parts.count > 1, parts[0].lowercased() == "comment" else { return key }
    if let language = parts.last, language.count == 3, language.allSatisfy(\.isLetter) { parts.removeLast() }
    return parts.count == 1 ? parts[0] : parts.dropFirst().joined(separator: "-")
}

/// Splits "3/12" into ("3", "12"). Either side may be empty.
func splitNumberPair(_ value: String) -> (number: String, total: String) {
    let parts = value.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    let number = parts.first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    let total = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
    return (number, total)
}

func joinNumberPair(number: String, total: String) -> String {
    let n = number.trimmingCharacters(in: .whitespaces)
    let t = total.trimmingCharacters(in: .whitespaces)
    if t.isEmpty { return n }
    return "\(n)/\(t)"
}

/// Leading integer of a value such as "03/12" or "A1". Returns nil when there is none.
func leadingInt(_ value: String) -> Int? {
    let digits = value.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }
    return Int(digits)
}
