import Foundation

struct AudioItem: Identifiable, Equatable, Sendable {
    let id: UUID
    var url: URL
    /// Current (possibly unsaved) tags.
    var tags: [String: String]
    /// Tags as last read from disk. An item is dirty when `tags` differs from this.
    var diskTags: [String: String]
    var technical: [String: String]
    var hasCover: Bool
    var error: String = ""
    var sourceID: UUID?
    /// Bumped whenever the file is re-read, so cached artwork reloads.
    var artworkRevision = 0

    init(id: UUID = UUID(), url: URL, tags: [String: String], technical: [String: String], hasCover: Bool, error: String = "", sourceID: UUID? = nil) {
        self.id = id
        self.url = url
        self.tags = tags
        self.diskTags = tags
        self.technical = technical
        self.hasCover = hasCover
        self.error = error
        self.sourceID = sourceID
    }

    var isDirty: Bool { tags != diskTags }
    var hasError: Bool { !error.isEmpty }

    var trackNumber: Int? { leadingInt(tags["track"] ?? "") }
    var discNumber: Int? { leadingInt(tags["disc"] ?? "") }
    /// Shorter side of the embedded artwork in pixels, when known.
    var coverPixels: Int? { hasCover ? Int(technical["cover_px"] ?? "") : nil }

    func value(_ field: String) -> String {
        switch field {
        case "filename": return url.lastPathComponent
        case "path": return url.path
        case "folder": return url.deletingLastPathComponent().lastPathComponent
        case "extension": return url.pathExtension.lowercased()
        default: return tags[field] ?? technical[field] ?? ""
        }
    }

    /// Replaces file-derived state with a fresh read, keeping identity, source and location. The file may have been
    /// renamed since the read, so the location is never taken from it.
    mutating func absorb(_ fresh: AudioItem) {
        tags = fresh.tags
        diskTags = fresh.tags
        technical = fresh.technical
        hasCover = fresh.hasCover
        error = fresh.error
    }
}

/// A value shown for a field across a selection: one shared value, or several different ones.
enum FieldValue: Equatable {
    case value(String)
    case mixed

    var text: String {
        if case .value(let v) = self { return v }
        return ""
    }

    var isMixed: Bool { self == .mixed }

    static func combine<S: Sequence>(_ values: S) -> FieldValue where S.Element == String {
        var first: String?
        for v in values {
            if let f = first {
                if f != v { return .mixed }
            } else {
                first = v
            }
        }
        return .value(first ?? "")
    }
}

enum ToolError: Error, LocalizedError {
    case missingTool(String)
    case processFailed(String)
    case badData(String)

    var errorDescription: String? {
        switch self {
        case .missingTool(let name):
            return "Could not find \(name). Install ffmpeg (for example with Homebrew: brew install ffmpeg) or set its location in Settings."
        case .processFailed(let detail):
            return detail.trimmingCharacters(in: .whitespacesAndNewlines)
        case .badData(let detail):
            return detail
        }
    }
}
