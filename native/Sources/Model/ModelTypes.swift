import Foundation
import SwiftUI

struct LibrarySource: Identifiable, Equatable {
    enum Kind: Equatable { case folder, files, playlist }
    let id = UUID()
    var name: String
    var kind: Kind
    var urls: [URL]

    var symbol: String {
        switch kind {
        case .folder: return "folder"
        case .files: return "doc.on.doc"
        case .playlist: return "music.note.list"
        }
    }
}

enum SmartFilter: String, CaseIterable, Identifiable, Hashable {
    case unsaved, missingArtwork, noTrackNumber, unreadable
    var id: String { rawValue }

    var title: String {
        switch self {
        case .unsaved: return "Unsaved Changes"
        case .missingArtwork: return "Missing Artwork"
        case .noTrackNumber: return "No Track Number"
        case .unreadable: return "Couldn't Read"
        }
    }

    var symbol: String {
        switch self {
        case .unsaved: return "pencil.circle"
        case .missingArtwork: return "photo.badge.exclamationmark"
        case .noTrackNumber: return "number"
        case .unreadable: return "exclamationmark.triangle"
        }
    }

    func matches(_ item: AudioItem) -> Bool {
        switch self {
        case .unsaved: return item.isDirty
        case .missingArtwork: return !item.hasCover && !item.hasError
        case .noTrackNumber: return item.trackNumber == nil && !item.hasError
        case .unreadable: return item.hasError
        }
    }
}

enum SidebarItem: Hashable {
    case all
    case source(UUID)
    case filter(SmartFilter)
}

enum ViewMode: String, CaseIterable, Identifiable {
    case files = "Files"
    case albums = "Albums"
    var id: String { rawValue }
    var symbol: String { self == .files ? "list.bullet" : "square.grid.2x2" }
}

enum InspectorTab: String, CaseIterable, Identifiable {
    case tags = "Tags"
    case artwork = "Artwork"
    case file = "File"
    var id: String { rawValue }
}

struct LogEntry: Identifiable {
    let id = UUID()
    let date = Date()
    var message: String
    var isError: Bool
}

struct CellRef: Equatable {
    var id: UUID
    var field: String
}

struct AlertInfo: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

/// A destructive disk operation waiting for the user to confirm.
struct PendingConfirmation: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var actionTitle: String
    var isDestructive: Bool = true
    var action: @MainActor () -> Void
}

enum ActiveSheet: Identifiable {
    case renameFromTags
    case tagsFromFilename
    case replace(regex: Bool)
    case caseConversion
    case autoNumber
    case tagToTag
    case adjustArtwork
    case artworkDescription
    case lookup(LookupSource, ids: [UUID])
    case findArtwork(ids: [UUID])
    case batchArtwork

    var id: String {
        switch self {
        case .renameFromTags: return "rename"
        case .tagsFromFilename: return "tagsFromFilename"
        case .replace(let regex): return regex ? "regex" : "replace"
        case .caseConversion: return "case"
        case .autoNumber: return "autoNumber"
        case .tagToTag: return "tagToTag"
        case .adjustArtwork: return "adjustArtwork"
        case .artworkDescription: return "artworkDescription"
        case .lookup(let source, _): return "lookup-\(source.rawValue)"
        case .findArtwork: return "findArtwork"
        case .batchArtwork: return "batchArtwork"
        }
    }
}

/// Sorts table rows by a field, numerically where that makes sense.
struct FieldComparator: SortComparator, Hashable, Codable {
    var field: String
    var order: SortOrder = .forward

    init(field: String, order: SortOrder = .forward) {
        self.field = field
        self.order = order
    }

    private static let numericFields: Set<String> = ["track", "track.number", "disc", "disc.number", "bpm", "duration", "date"]

    func compare(_ a: AudioItem, _ b: AudioItem) -> ComparisonResult {
        var result: ComparisonResult
        if Self.numericFields.contains(field) {
            let x = numericValue(a), y = numericValue(b)
            result = x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
        } else {
            result = a.value(field).localizedStandardCompare(b.value(field))
        }
        if result == .orderedSame {
            // Stable, album-friendly tie-break.
            if field != "path" { result = a.url.path.localizedStandardCompare(b.url.path) }
        }
        if order == .reverse {
            switch result {
            case .orderedAscending: return .orderedDescending
            case .orderedDescending: return .orderedAscending
            case .orderedSame: return .orderedSame
            }
        }
        return result
    }

    private func numericValue(_ item: AudioItem) -> Int {
        switch field {
        case "track", "track.number": return (item.discNumber ?? 1) * 10_000 + (item.trackNumber ?? 9_999)
        case "disc", "disc.number": return item.discNumber ?? Int.max
        case "duration": return Int(item.technical["duration_seconds"] ?? "") ?? Int.max
        default: return leadingInt(item.value(field)) ?? Int.max
        }
    }
}

/// Lets SwiftUI persist Table column customisation in @AppStorage.
extension TableColumnCustomization: @retroactive RawRepresentable {
    public init?(rawValue: String) {
        guard let data = rawValue.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = decoded
    }

    public var rawValue: String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
