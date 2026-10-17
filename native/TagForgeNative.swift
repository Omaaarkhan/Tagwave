import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

let appName = "TagForge"
let supportedExtensions: Set<String> = [
    "mp3", "mp4", "m4a", "m4b", "m4v", "mka", "mkv", "flac", "ogg", "oga", "opus",
    "aif", "aiff", "dsf", "mpc", "wv", "wav", "webm", "wma"
]
let commonFields = [
    "title", "artist", "album", "album_artist", "date", "genre", "track", "disc",
    "composer", "comment", "bpm", "grouping", "copyright", "publisher", "encoded_by"
]

let coverTypeNames = [
    "Other",
    "32x32 pixels file icon",
    "Other file icon",
    "Cover (front)",
    "Cover (back)",
    "Leaflet page",
    "Media",
    "Lead artist",
    "Artist",
    "Conductor",
    "Band",
    "Composer",
    "Lyricist",
    "Recording location",
    "During recording",
    "During performance",
    "Movie/video screen capture",
    "Illustration",
    "Band/artist logotype",
    "Publisher/studio logotype"
]

enum CoverImageFormat: String, CaseIterable, Sendable {
    case original = "Original"
    case jpeg = "JPEG"
    case png = "PNG"
}

enum CoverResizeStrategy: String, CaseIterable, Sendable {
    case maxSize = "Max size"
    case minSize = "Min size"
    case scaleToSquare = "Scale to square"
    case cropToSquare = "Crop to square"
}

enum AudioConversionFormat: String, CaseIterable, Sendable {
    case mp3 = "MP3"
    case wav = "WAV"
    case m4a = "M4A"
    case flac = "FLAC"
    case aiff = "AIFF"
    case ogg = "OGG"
    case opus = "OPUS"

    var fileExtension: String {
        rawValue.lowercased()
    }

    var ffmpegCodecArguments: [String] {
        switch self {
        case .mp3:
            return ["-codec:a", "libmp3lame", "-b:a", "320k"]
        case .wav:
            return ["-codec:a", "pcm_s16le"]
        case .m4a:
            return ["-codec:a", "aac", "-b:a", "256k"]
        case .flac:
            return ["-codec:a", "flac"]
        case .aiff:
            return ["-codec:a", "pcm_s16be"]
        case .ogg:
            return ["-codec:a", "libvorbis", "-q:a", "5"]
        case .opus:
            return ["-codec:a", "libopus", "-b:a", "160k"]
        }
    }
}

struct CoverAdjustment: Sendable {
    var format: CoverImageFormat
    var quality: Int
    var resize: Bool
    var size: Int
    var strategy: CoverResizeStrategy
}

func displayName(_ field: String) -> String {
    field.replacingOccurrences(of: "_", with: " ").capitalized
}

func normalizeKey(_ key: String) -> String {
    let lowered = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let collapsed = lowered.replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
    switch collapsed {
    case "albumartist", "album_artist":
        return "album_artist"
    case "tracknumber":
        return "track"
    case "discnumber", "disk":
        return "disc"
    case "year":
        return "date"
    case "description", "comments":
        return "comment"
    case "encodedby":
        return "encoded_by"
    case "tbpm":
        return "bpm"
    default:
        return collapsed
    }
}

func shellEscape(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

struct StreamInfo {
    var codecType: String
    var codecName: String
    var sampleRate: String
    var bitRate: String
    var attachedPicture: Bool
}

struct AudioItem: Identifiable, Hashable {
    let id = UUID()
    var url: URL
    var tags: [String: String]
    var technical: [String: String]
    var hasCover: Bool
    var dirty: Bool = false
    var error: String = ""

    func value(_ field: String) -> String {
        switch field {
        case "filename":
            return url.lastPathComponent
        case "path":
            return url.path
        default:
            return tags[field] ?? technical[field] ?? ""
        }
    }
}

enum ToolError: Error, LocalizedError {
    case missingTool(String)
    case processFailed(String)
    case badData(String)

    var errorDescription: String? {
        switch self {
        case .missingTool(let name):
            return "Could not find \(name). Install ffmpeg or add it to PATH."
        case .processFailed(let detail):
            return detail
        case .badData(let detail):
            return detail
        }
    }
}

final class MediaTools {
    static func find(_ name: String) throws -> String {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)",
            "/bin/\(name)"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        if let pathValue = ProcessInfo.processInfo.environment["PATH"] {
            for folder in pathValue.split(separator: ":") {
                let path = "\(folder)/\(name)"
                if FileManager.default.isExecutableFile(atPath: path) {
                    return path
                }
            }
        }
        throw ToolError.missingTool(name)
    }

    static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        let output = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let error = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw ToolError.processFailed(error.isEmpty ? output : error)
        }
        return output
    }

    static func ffprobeJSON(_ url: URL, includeFormat: Bool = true) throws -> [String: Any] {
        var args = ["-v", "quiet", "-print_format", "json"]
        if includeFormat {
            args.append("-show_format")
        }
        args.append("-show_streams")
        args.append(url.path)
        let output = try run(try find("ffprobe"), args)
        let data = Data(output.utf8)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ToolError.badData("ffprobe returned invalid JSON for \(url.lastPathComponent)")
        }
        return json
    }

    static func read(_ url: URL) -> AudioItem {
        do {
            let json = try ffprobeJSON(url)
            let format = json["format"] as? [String: Any] ?? [:]
            let rawTags = format["tags"] as? [String: Any] ?? [:]
            var tags: [String: String] = [:]
            for (key, value) in rawTags {
                tags[normalizeKey(key)] = "\(value)"
            }
            for field in commonFields where tags[field] == nil {
                tags[field] = ""
            }

            let streams = json["streams"] as? [[String: Any]] ?? []
            let audio = streams.first { ($0["codec_type"] as? String) == "audio" } ?? [:]
            let duration = Double((format["duration"] as? String) ?? (audio["duration"] as? String) ?? "0") ?? 0
            let bitrate = Int((format["bit_rate"] as? String) ?? (audio["bit_rate"] as? String) ?? "0") ?? 0
            let hasCover = streams.contains { stream in
                let disposition = stream["disposition"] as? [String: Any] ?? [:]
                return (disposition["attached_pic"] as? Int) == 1
            }
            let technical: [String: String] = [
                "duration": formatDuration(duration),
                "duration_seconds": String(Int(duration)),
                "bitrate": bitrate > 0 ? "\(bitrate / 1000) kbps" : "",
                "sample_rate": audio["sample_rate"] as? String ?? "",
                "codec": audio["codec_name"] as? String ?? format["format_name"] as? String ?? "",
                "format": format["format_name"] as? String ?? "",
                "cover": hasCover ? "yes" : ""
            ]
            return AudioItem(url: url, tags: tags, technical: technical, hasCover: hasCover)
        } catch {
            return AudioItem(url: url, tags: [:], technical: [:], hasCover: false, error: error.localizedDescription)
        }
    }

    static func formatDuration(_ duration: Double) -> String {
        guard duration > 0 else { return "" }
        let seconds = Int(duration.rounded())
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    static func tempOutput(for url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        let name = ".\(url.deletingPathExtension().lastPathComponent).tagforge.\(UUID().uuidString).\(url.pathExtension)"
        return folder.appendingPathComponent(name)
    }

    static func uniqueConversionOutput(for url: URL, format: AudioConversionFormat) -> URL {
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let targetExtension = format.fileExtension
        let direct = folder.appendingPathComponent(stem).appendingPathExtension(targetExtension)
        let sameExtension = url.pathExtension.lowercased() == targetExtension
        if !sameExtension && !FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }

        var counter = 1
        while true {
            let suffix = counter == 1 ? "converted" : "converted \(counter)"
            let candidate = folder.appendingPathComponent("\(stem) (\(suffix))").appendingPathExtension(targetExtension)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
    }

    static func save(_ item: AudioItem) throws {
        let output = tempOutput(for: item.url)
        var args = [
            "-v", "error", "-y",
            "-i", item.url.path,
            "-map", "0",
            "-map_metadata", "0",
            "-c", "copy"
        ]
        let keys = Set(item.tags.keys).union(commonFields)
        for key in keys.sorted() {
            args += ["-metadata", "\(key)=\(item.tags[key] ?? "")"]
        }
        if item.url.pathExtension.lowercased() == "mp3" {
            args += ["-id3v2_version", "3"]
        }
        args.append(output.path)
        do {
            _ = try run(try find("ffmpeg"), args)
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: output.path)
            if FileManager.default.fileExists(atPath: item.url.path) {
                try FileManager.default.replaceItemAt(item.url, withItemAt: output)
            }
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    static func convert(_ item: AudioItem, to format: AudioConversionFormat) throws -> URL {
        let output = uniqueConversionOutput(for: item.url, format: format)
        var args = [
            "-v", "error", "-y",
            "-i", item.url.path,
            "-map", "0:a:0",
            "-map_metadata", "0",
            "-vn"
        ]
        args += format.ffmpegCodecArguments
        if format == .mp3 {
            args += ["-id3v2_version", "3"]
        } else if format == .m4a {
            args += ["-movflags", "use_metadata_tags"]
        }
        args.append(output.path)

        do {
            _ = try run(try find("ffmpeg"), args)
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    static func streams(_ url: URL) throws -> [[String: Any]] {
        let json = try ffprobeJSON(url, includeFormat: false)
        return json["streams"] as? [[String: Any]] ?? []
    }

    static func ensureCoverSafe(_ url: URL) throws {
        for stream in try streams(url) {
            if (stream["codec_type"] as? String) == "video" {
                let disposition = stream["disposition"] as? [String: Any] ?? [:]
                if (disposition["attached_pic"] as? Int) != 1 {
                    throw ToolError.processFailed("Refusing cover operation on \(url.lastPathComponent) because it contains a normal video stream.")
                }
            }
        }
    }

    static func extractCover(from url: URL, to destination: URL) throws {
        _ = try run(try find("ffmpeg"), [
            "-v", "error", "-y", "-i", url.path,
            "-map", "0:v:0", "-frames:v", "1", destination.path
        ])
    }

    static func removeCover(from url: URL) throws {
        try ensureCoverSafe(url)
        let output = tempOutput(for: url)
        do {
            _ = try run(try find("ffmpeg"), [
                "-v", "error", "-y", "-i", url.path,
                "-map", "0", "-map", "-0:v", "-map_metadata", "0", "-c", "copy", output.path
            ])
            try FileManager.default.replaceItemAt(url, withItemAt: output)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    static func replaceCover(on url: URL, image: URL) throws {
        try ensureCoverSafe(url)
        let stripped = tempOutput(for: url)
        let output = tempOutput(for: url)
        do {
            _ = try run(try find("ffmpeg"), [
                "-v", "error", "-y", "-i", url.path,
                "-map", "0", "-map", "-0:v", "-map_metadata", "0", "-c", "copy", stripped.path
            ])
            _ = try run(try find("ffmpeg"), [
                "-v", "error", "-y", "-i", stripped.path, "-i", image.path,
                "-map", "0", "-map", "1:v:0", "-map_metadata", "0", "-c", "copy",
                "-disposition:v:0", "attached_pic",
                "-metadata:s:v", "title=Album cover",
                "-metadata:s:v", "comment=Cover (front)",
                output.path
            ])
            try FileManager.default.replaceItemAt(url, withItemAt: output)
        } catch {
            try? FileManager.default.removeItem(at: stripped)
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        try? FileManager.default.removeItem(at: stripped)
    }

    static func setCoverProperties(on url: URL, type: String?, description: String?) throws {
        try ensureCoverSafe(url)
        let output = tempOutput(for: url)
        var args = [
            "-v", "error", "-y",
            "-i", url.path,
            "-map", "0",
            "-map_metadata", "0",
            "-c", "copy",
            "-disposition:v", "attached_pic"
        ]
        if let description {
            args += ["-metadata:s:v", "title=\(description)"]
        }
        if let type {
            args += ["-metadata:s:v", "comment=\(type)"]
        }
        args.append(output.path)
        do {
            _ = try run(try find("ffmpeg"), args)
            try FileManager.default.replaceItemAt(url, withItemAt: output)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    static func adjustCover(on url: URL, options: CoverAdjustment) throws {
        try ensureCoverSafe(url)
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("tagforge-cover-source-\(UUID().uuidString).png")
        let adjustedExtension = options.format == .jpeg ? "jpg" : "png"
        let adjusted = FileManager.default.temporaryDirectory
            .appendingPathComponent("tagforge-cover-adjusted-\(UUID().uuidString).\(adjustedExtension)")
        do {
            try extractCover(from: url, to: source)
            guard let image = NSImage(contentsOf: source) else {
                throw ToolError.badData("Could not read extracted cover image.")
            }
            let result = adjustedImage(image, options: options)
            try writeImage(result, to: adjusted, format: options.format, quality: options.quality)
            try replaceCover(on: url, image: adjusted)
        } catch {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: adjusted)
            throw error
        }
        try? FileManager.default.removeItem(at: source)
        try? FileManager.default.removeItem(at: adjusted)
    }
}

func scanAudioFiles(urls: [URL], recursive: Bool) -> [URL] {
    var result: [URL] = []
    for url in urls {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
        if !isDir.boolValue {
            if supportedExtensions.contains(url.pathExtension.lowercased()) {
                result.append(url)
            }
            continue
        }
        if recursive {
            if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) {
                for case let fileURL as URL in enumerator where supportedExtensions.contains(fileURL.pathExtension.lowercased()) {
                    result.append(fileURL)
                }
            }
        } else if let children = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            result += children.filter { supportedExtensions.contains($0.pathExtension.lowercased()) }
        }
    }
    return Array(Set(result)).sorted { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }
}

func safeFilename(_ value: String) -> String {
    var output = ""
    let invalid = CharacterSet(charactersIn: "/:\\*?\"<>|").union(.controlCharacters)
    for scalar in value.unicodeScalars {
        output.append(invalid.contains(scalar) ? "_" : Character(scalar))
    }
    let collapsed = output.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    return trimmed.isEmpty ? "untitled" : trimmed
}

func renderFormat(_ format: String, tags: [String: String], url: URL? = nil) -> String {
    var context = tags
    if let url {
        context["filename"] = url.lastPathComponent
        context["_filename"] = url.deletingPathExtension().lastPathComponent
        context["_extension"] = url.pathExtension
        context["_path"] = url.path
        context["_directory"] = url.deletingLastPathComponent().path
    }
    func placeholders(_ input: String) -> String {
        var value = input
        let regex = try! NSRegularExpression(pattern: "%([A-Za-z0-9_ .-]+)%")
        let matches = regex.matches(in: input, range: NSRange(input.startIndex..., in: input)).reversed()
        for match in matches {
            guard let range = Range(match.range(at: 0), in: value), let keyRange = Range(match.range(at: 1), in: value) else { continue }
            value.replaceSubrange(range, with: context[normalizeKey(String(value[keyRange]))] ?? "")
        }
        return value
    }
    func splitArgs(_ input: String) -> [String] {
        var args: [String] = []
        var current = ""
        var quote: Character?
        for char in input {
            if let active = quote {
                if char == active { quote = nil } else { current.append(char) }
            } else if char == "'" || char == "\"" {
                quote = char
            } else if char == "," {
                args.append(placeholders(current.trimmingCharacters(in: .whitespacesAndNewlines)))
                current = ""
            } else {
                current.append(char)
            }
        }
        args.append(placeholders(current.trimmingCharacters(in: .whitespacesAndNewlines)))
        return args
    }
    var value = placeholders(format)
    let regex = try! NSRegularExpression(pattern: "\\$(upper|lower|title|num|replace)\\(([^()]*)\\)")
    var guardCount = 0
    while guardCount < 20 {
        guardCount += 1
        let before = value
        let matches = regex.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed()
        for match in matches {
            guard let fullRange = Range(match.range(at: 0), in: value),
                  let funcRange = Range(match.range(at: 1), in: value),
                  let argRange = Range(match.range(at: 2), in: value) else { continue }
            let function = String(value[funcRange])
            let args = splitArgs(String(value[argRange]))
            let replacement: String
            switch function {
            case "upper":
                replacement = args.first?.uppercased() ?? ""
            case "lower":
                replacement = args.first?.lowercased() ?? ""
            case "title":
                replacement = args.first?.capitalized ?? ""
            case "num":
                let width = args.count > 1 ? (Int(args[1]) ?? 2) : 2
                let source = args.first ?? ""
                let match = source.range(of: "\\d+", options: .regularExpression)
                let digits = match.map { String(source[$0]) } ?? ""
                replacement = String(format: "%0\(width)d", Int(digits) ?? 0)
            case "replace":
                replacement = args.count >= 3 ? args[0].replacingOccurrences(of: args[1], with: args[2]) : ""
            default:
                replacement = ""
            }
            value.replaceSubrange(fullRange, with: replacement)
        }
        if value == before { break }
    }
    return value
}

func filenameForTags(item: AudioItem, format: String) -> URL {
    let parts = format.split(separator: "/", omittingEmptySubsequences: true).map {
        safeFilename(renderFormat(String($0), tags: item.tags, url: item.url))
    }
    var relative = parts.isEmpty ? safeFilename(item.url.deletingPathExtension().lastPathComponent) : parts.joined(separator: "/")
    if URL(fileURLWithPath: relative).pathExtension.isEmpty {
        relative += ".\(item.url.pathExtension)"
    }
    return item.url.deletingLastPathComponent().appendingPathComponent(relative)
}

func tagsFromFilename(stem: String, pattern: String) -> [String: String] {
    let regex = try! NSRegularExpression(pattern: "%([A-Za-z0-9_ .-]+)%")
    let nsPattern = pattern as NSString
    let matches = regex.matches(in: pattern, range: NSRange(location: 0, length: nsPattern.length))
    guard !matches.isEmpty else { return [:] }
    var tokens: [(literal: String?, field: String?)] = []
    var cursor = 0
    for match in matches {
        if match.range.location > cursor {
            tokens.append((nsPattern.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), nil))
        }
        tokens.append((nil, normalizeKey(nsPattern.substring(with: match.range(at: 1)))))
        cursor = match.range.location + match.range.length
    }
    if cursor < nsPattern.length {
        tokens.append((nsPattern.substring(from: cursor), nil))
    }
    var index = stem.startIndex
    var result: [String: String] = [:]
    for tokenIndex in tokens.indices {
        let token = tokens[tokenIndex]
        if let literal = token.literal {
            guard stem[index...].hasPrefix(literal) else { return [:] }
            index = stem.index(index, offsetBy: literal.count)
        } else if let field = token.field {
            let nextLiteral = tokens.dropFirst(tokenIndex + 1).first { $0.literal != nil }?.literal ?? ""
            let end: String.Index
            if nextLiteral.isEmpty {
                end = stem.endIndex
            } else if let range = stem[index...].range(of: nextLiteral) {
                end = range.lowerBound
            } else {
                return [:]
            }
            result[field] = String(stem[index..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            index = end
        }
    }
    return result
}

func readPlaylist(_ url: URL) -> [URL] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(whereSeparator: \.isNewline).compactMap { raw in
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        let candidate = URL(fileURLWithPath: line)
        let resolved = candidate.path.hasPrefix("/") ? candidate : url.deletingLastPathComponent().appendingPathComponent(line)
        return supportedExtensions.contains(resolved.pathExtension.lowercased()) ? resolved : nil
    }
}

func csvEscape(_ value: String) -> String {
    if value.contains(",") || value.contains("\"") || value.contains("\n") {
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    return value
}

func parseKeyValueText(_ text: String) -> [String: String] {
    var updates: [String: String] = [:]
    for rawLine in text.components(separatedBy: .newlines) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("#") else { continue }
        let separator = line.firstIndex(of: "=") ?? line.firstIndex(of: ":")
        guard let separator else { continue }
        let key = normalizeKey(String(line[..<separator]))
        let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { continue }
        updates[key] = value
    }
    return updates
}

func tagsToKeyValueText(_ tags: [String: String]) -> String {
    tags.keys.sorted().map { "\($0)=\(tags[$0] ?? "")" }.joined(separator: "\n")
}

func adjustedImage(_ image: NSImage, options: CoverAdjustment) -> NSImage {
    guard options.resize, options.size > 0, image.size.width > 0, image.size.height > 0 else {
        return image
    }

    let sourceSize = image.size
    let requested = CGFloat(max(1, options.size))
    let sourceRect: NSRect
    let targetSize: NSSize

    switch options.strategy {
    case .maxSize:
        let largest = max(sourceSize.width, sourceSize.height)
        guard largest > requested else { return image }
        let scale = requested / largest
        targetSize = NSSize(width: max(1, round(sourceSize.width * scale)), height: max(1, round(sourceSize.height * scale)))
        sourceRect = NSRect(origin: .zero, size: sourceSize)
    case .minSize:
        let smallest = min(sourceSize.width, sourceSize.height)
        guard smallest < requested else { return image }
        let scale = requested / smallest
        targetSize = NSSize(width: max(1, round(sourceSize.width * scale)), height: max(1, round(sourceSize.height * scale)))
        sourceRect = NSRect(origin: .zero, size: sourceSize)
    case .scaleToSquare:
        targetSize = NSSize(width: requested, height: requested)
        sourceRect = NSRect(origin: .zero, size: sourceSize)
    case .cropToSquare:
        targetSize = NSSize(width: requested, height: requested)
        let edge = min(sourceSize.width, sourceSize.height)
        sourceRect = NSRect(
            x: (sourceSize.width - edge) / 2,
            y: (sourceSize.height - edge) / 2,
            width: edge,
            height: edge
        )
    }

    let output = NSImage(size: targetSize)
    output.lockFocus()
    NSColor.clear.setFill()
    NSRect(origin: .zero, size: targetSize).fill()
    image.draw(in: NSRect(origin: .zero, size: targetSize), from: sourceRect, operation: .copy, fraction: 1.0)
    output.unlockFocus()
    return output
}

func writeImage(_ image: NSImage, to url: URL, format: CoverImageFormat, quality: Int) throws {
    guard let tiff = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff) else {
        throw ToolError.badData("Could not encode cover image.")
    }
    let fileType: NSBitmapImageRep.FileType = format == .jpeg ? .jpeg : .png
    let clampedQuality = max(1, min(100, quality))
    let properties: [NSBitmapImageRep.PropertyKey: Any] = fileType == .jpeg
        ? [.compressionFactor: NSNumber(value: Double(clampedQuality) / 100.0)]
        : [:]
    guard let data = bitmap.representation(using: fileType, properties: properties) else {
        throw ToolError.badData("Could not write adjusted cover image.")
    }
    try data.write(to: url, options: .atomic)
}

@MainActor
final class LibraryModel: ObservableObject {
    @Published var items: [AudioItem] = []
    @Published var selection: Set<AudioItem.ID> = []
    @Published var filter = ""
    @Published var recursive = true
    @Published var status = "Ready"
    @Published var log = ""
    @Published var panelValues: [String: String] = [:]
    @Published var discogsToken = ""
    @Published var coverPreviewImage: NSImage?
    @Published var coverPreviewText = "Select one file"
    @Published var correctCoverAspectRatio = true
    private var coverPreviewID: AudioItem.ID?

    var filteredItems: [AudioItem] {
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return items }
        return items.filter { item in
            ["filename", "title", "artist", "album", "album_artist", "track", "disc", "date", "genre", "duration", "codec", "path"]
                .map { item.value($0).lowercased() }
                .joined(separator: " ")
                .contains(needle)
        }
    }

    var selectedItems: [AudioItem] {
        items.filter { selection.contains($0.id) }
    }

    func appendLog(_ text: String) {
        log += text + "\n"
    }

    func showError(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.runModal()
        appendLog("Error: \(error.localizedDescription)")
    }

    func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            load(urls: scanAudioFiles(urls: [url], recursive: recursive))
        }
    }

    func openFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            load(urls: scanAudioFiles(urls: panel.urls, recursive: false))
        }
    }

    func openPlaylist() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.mpeg4Movie, .audio, .plainText]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            load(urls: readPlaylist(url))
        }
    }

    func load(urls: [URL]) {
        guard !urls.isEmpty else {
            status = "No supported audio files found"
            return
        }
        status = "Loading \(urls.count) files..."
        appendLog("Loading \(urls.count) files")
        Task.detached {
            let loaded = urls.map { MediaTools.read($0) }
            await MainActor.run {
                self.items = loaded
                self.selection.removeAll()
                self.updateSelectionState()
                self.status = "\(loaded.count) files loaded"
                let warnings = loaded.filter { !$0.error.isEmpty }
                warnings.prefix(8).forEach { self.appendLog("Read warning: \($0.url.lastPathComponent): \($0.error)") }
            }
        }
    }

    func updateSelectionState() {
        refreshPanel()
        loadCoverPreview()
    }

    func refreshPanel() {
        let selected = selectedItems
        var values: [String: String] = [:]
        for field in commonFields {
            let unique = Set(selected.map { $0.tags[field] ?? "" })
            values[field] = unique.count <= 1 ? (unique.first ?? "") : "<keep>"
        }
        panelValues = values
    }

    func loadCoverPreview() {
        let selected = selectedItems
        coverPreviewImage = nil
        guard selected.count == 1 else {
            coverPreviewID = nil
            coverPreviewText = selected.isEmpty ? "Select one file" : "Multiple files selected"
            return
        }
        let item = selected[0]
        coverPreviewID = item.id
        guard item.hasCover else {
            coverPreviewText = "No cover art"
            return
        }
        coverPreviewText = "Loading cover..."
        Task.detached {
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("tagforge-cover-\(item.id.uuidString).png")
            do {
                try MediaTools.extractCover(from: item.url, to: destination)
                let imageData = try? Data(contentsOf: destination)
                try? FileManager.default.removeItem(at: destination)
                await MainActor.run {
                    guard self.coverPreviewID == item.id else { return }
                    let image = imageData.flatMap { NSImage(data: $0) }
                    self.coverPreviewImage = image
                    self.coverPreviewText = image == nil ? "Cover preview unavailable" : ""
                }
            } catch {
                await MainActor.run {
                    guard self.coverPreviewID == item.id else { return }
                    self.coverPreviewImage = nil
                    self.coverPreviewText = "Cover preview unavailable"
                    self.appendLog("Cover preview failed for \(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
    }

    func applyPanel() {
        let ids = selection
        guard !ids.isEmpty else { return }
        for index in items.indices where ids.contains(items[index].id) {
            for field in commonFields {
                let value = panelValues[field] ?? ""
                if value == "<keep>" { continue }
                items[index].tags[field] = value
            }
            items[index].dirty = true
        }
        appendLog("Applied tag panel updates to \(ids.count) files")
    }

    func tagValue(_ id: AudioItem.ID, field: String) -> String {
        guard let item = items.first(where: { $0.id == id }) else { return "" }
        return item.tags[field] ?? ""
    }

    func updateTagValue(_ id: AudioItem.ID, field: String, value: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let normalized = normalizeKey(field)
        guard commonFields.contains(normalized) else { return }
        if items[index].tags[normalized] != value {
            items[index].tags[normalized] = value
            items[index].dirty = true
            refreshPanel()
        }
    }

    func editExtendedTags() {
        let files = targets()
        guard !files.isEmpty else {
            alert(title: "Extended Tags", message: "Select one or more files first.")
            return
        }

        var seed: [String: String] = [:]
        if files.count == 1 {
            seed = files[0].tags
        } else {
            let keys = Set(files.flatMap { $0.tags.keys }).union(commonFields)
            for key in keys {
                let values = Set(files.map { $0.tags[key] ?? "" })
                seed[key] = values.count <= 1 ? (values.first ?? "") : "<keep>"
            }
        }

        guard let edited = askMultiline(
            "Extended Tags",
            message: "Edit tags as key=value lines.",
            value: tagsToKeyValueText(seed)
        ) else { return }
        let parsed = parseKeyValueText(edited)
        guard !parsed.isEmpty || files.count == 1 else { return }

        let ids = Set(files.map(\.id))
        for index in items.indices where ids.contains(items[index].id) {
            if files.count == 1 {
                items[index].tags = parsed
                for field in commonFields where items[index].tags[field] == nil {
                    items[index].tags[field] = ""
                }
            } else {
                for (key, value) in parsed where value != "<keep>" {
                    if value.isEmpty {
                        items[index].tags.removeValue(forKey: key)
                    } else {
                        items[index].tags[key] = value
                    }
                }
            }
            items[index].dirty = true
        }
        refreshPanel()
        appendLog("Updated extended tags for \(ids.count) files")
    }

    func save() {
        applyPanel()
        let targets = items.filter { selection.isEmpty ? $0.dirty : selection.contains($0.id) && $0.dirty }
        guard !targets.isEmpty else {
            status = "No dirty files to save"
            return
        }
        status = "Saving \(targets.count) files..."
        Task.detached {
            var savedIDs: Set<AudioItem.ID> = []
            var failures: [String] = []
            for item in targets {
                do {
                    try MediaTools.save(item)
                    savedIDs.insert(item.id)
                } catch {
                    failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            await MainActor.run {
                for index in self.items.indices where savedIDs.contains(self.items[index].id) {
                    let refreshed = MediaTools.read(self.items[index].url)
                    self.items[index].tags = refreshed.tags
                    self.items[index].technical = refreshed.technical
                    self.items[index].hasCover = refreshed.hasCover
                    self.items[index].dirty = false
                }
                self.status = "Saved \(savedIDs.count) files"
                self.appendLog("Saved \(savedIDs.count) files")
                if !failures.isEmpty {
                    self.alert(title: "Save warnings", message: failures.prefix(8).joined(separator: "\n"))
                }
            }
        }
    }

    func targets(requireSelection: Bool = true) -> [AudioItem] {
        let selected = selectedItems
        if !selected.isEmpty { return selected }
        return requireSelection ? [] : filteredItems
    }

    func alert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    func ask(_ title: String, message: String, value: String = "") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 420, height: 24))
        input.stringValue = value
        alert.accessoryView = input
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        return response == .alertFirstButtonReturn ? input.stringValue : nil
    }

    func askTwo(_ title: String, firstLabel: String, secondLabel: String, first: String = "", second: String = "") -> (String, String)? {
        let alert = NSAlert()
        alert.messageText = title
        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 440, height: 64))
        stack.orientation = .vertical
        let firstField = NSTextField(string: first)
        let secondField = NSTextField(string: second)
        stack.addArrangedSubview(NSTextField(labelWithString: firstLabel))
        stack.addArrangedSubview(firstField)
        stack.addArrangedSubview(NSTextField(labelWithString: secondLabel))
        stack.addArrangedSubview(secondField)
        alert.accessoryView = stack
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? (firstField.stringValue, secondField.stringValue) : nil
    }

    func askMultiline(_ title: String, message: String, value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 300))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: scroll.bounds)
        textView.isRichText = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.string = value
        textView.minSize = NSSize(width: 0, height: 300)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: 560, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        alert.accessoryView = scroll
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? textView.string : nil
    }

    func choose(_ title: String, rows: [String]) -> Int? {
        guard !rows.isEmpty else { return nil }
        let alert = NSAlert()
        alert.messageText = title
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 680, height: 32))
        popup.addItems(withTitles: rows)
        alert.accessoryView = popup
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? popup.indexOfSelectedItem : nil
    }

    func chooseCoverAction(_ title: String, actions: [String]) -> String? {
        guard !actions.isEmpty else { return nil }
        let alert = NSAlert()
        alert.messageText = title
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 32))
        popup.addItems(withTitles: actions)
        alert.accessoryView = popup
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? popup.titleOfSelectedItem : nil
    }

    func askCoverAdjustment() -> CoverAdjustment? {
        let alert = NSAlert()
        alert.messageText = "Adjust Cover"
        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 420, height: 150))
        stack.orientation = .vertical
        stack.spacing = 8

        let format = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 28))
        format.addItems(withTitles: CoverImageFormat.allCases.map(\.rawValue))
        let quality = NSTextField(string: "90")
        let resize = NSButton(checkboxWithTitle: "Resize", target: nil, action: nil)
        resize.state = .on
        let size = NSTextField(string: "1000")
        let strategy = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 28))
        strategy.addItems(withTitles: CoverResizeStrategy.allCases.map(\.rawValue))

        func row(_ label: String, _ view: NSView) -> NSStackView {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 8
            let labelView = NSTextField(labelWithString: label)
            labelView.frame.size.width = 90
            row.addArrangedSubview(labelView)
            row.addArrangedSubview(view)
            return row
        }

        stack.addArrangedSubview(row("Format", format))
        stack.addArrangedSubview(row("Quality", quality))
        stack.addArrangedSubview(resize)
        stack.addArrangedSubview(row("Size", size))
        stack.addArrangedSubview(row("Strategy", strategy))
        alert.accessoryView = stack
        alert.addButton(withTitle: "Adjust")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return CoverAdjustment(
            format: CoverImageFormat(rawValue: format.titleOfSelectedItem ?? "") ?? .original,
            quality: Int(quality.stringValue) ?? 90,
            resize: resize.state == .on,
            size: Int(size.stringValue) ?? 1000,
            strategy: CoverResizeStrategy(rawValue: strategy.titleOfSelectedItem ?? "") ?? .maxSize
        )
    }

    func tagToFilename() {
        guard let format = ask("Tag -> Filename", message: "Format string", value: "%artist%/%album%/$num(%track%,2) - %title%") else { return }
        let ids = selection
        for index in items.indices where ids.contains(items[index].id) {
            let destination = filenameForTags(item: items[index], format: format)
            do {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: destination.path), destination != items[index].url {
                    throw ToolError.processFailed("Destination exists: \(destination.path)")
                }
                try FileManager.default.moveItem(at: items[index].url, to: destination)
                appendLog("Renamed \(items[index].url.lastPathComponent) -> \(destination.path)")
                items[index].url = destination
            } catch {
                showError(error)
            }
        }
    }

    func filenameToTag() {
        guard let pattern = ask("Filename -> Tag", message: "Filename pattern", value: "%artist% - %album% - %track% - %title%") else { return }
        let ids = selection
        for index in items.indices where ids.contains(items[index].id) {
            let parsed = tagsFromFilename(stem: items[index].url.deletingPathExtension().lastPathComponent, pattern: pattern)
            guard !parsed.isEmpty else { continue }
            for (key, value) in parsed {
                items[index].tags[key] = value
            }
            items[index].dirty = true
        }
        refreshPanel()
    }

    func tagToTag() {
        guard let input = askTwo("Tag -> Tag", firstLabel: "Destination field", secondLabel: "Format string", first: "comment", second: "%artist% - %album%") else { return }
        let field = normalizeKey(input.0)
        let ids = selection
        for index in items.indices where ids.contains(items[index].id) {
            items[index].tags[field] = renderFormat(input.1, tags: items[index].tags, url: items[index].url)
            items[index].dirty = true
        }
        refreshPanel()
    }

    func autoNumber() {
        guard let startText = ask("Auto Numbering", message: "Start number", value: "1") else { return }
        let start = Int(startText) ?? 1
        let ids = selection
        var offset = 0
        for index in items.indices where ids.contains(items[index].id) {
            items[index].tags["track"] = String(format: "%02d", start + offset)
            items[index].dirty = true
            offset += 1
        }
        refreshPanel()
    }

    func replaceText(regex: Bool = false) {
        guard let fieldsAndFind = askTwo("Replace Text", firstLabel: "Fields (comma separated)", secondLabel: "Find", first: "title,artist,album", second: "") else { return }
        guard let replacement = ask("Replace Text", message: "Replace with", value: "") else { return }
        let fields = fieldsAndFind.0.split(separator: ",").map { normalizeKey(String($0)) }
        let find = fieldsAndFind.1
        let ids = selection
        for index in items.indices where ids.contains(items[index].id) {
            for field in fields {
                let old = items[index].tags[field] ?? ""
                let newValue: String
                if regex {
                    newValue = old.replacingOccurrences(of: find, with: replacement, options: .regularExpression)
                } else {
                    newValue = old.replacingOccurrences(of: find, with: replacement)
                }
                if newValue != old {
                    items[index].tags[field] = newValue
                    items[index].dirty = true
                }
            }
        }
        refreshPanel()
    }

    func caseConversion(mode: String) {
        guard let fieldText = ask("Case Conversion", message: "Fields (comma separated)", value: "title,artist,album") else { return }
        let fields = fieldText.split(separator: ",").map { normalizeKey(String($0)) }
        let ids = selection
        for index in items.indices where ids.contains(items[index].id) {
            for field in fields {
                let old = items[index].tags[field] ?? ""
                let newValue: String
                switch mode {
                case "Upper":
                    newValue = old.uppercased()
                case "Lower":
                    newValue = old.lowercased()
                default:
                    newValue = old.capitalized
                }
                if newValue != old {
                    items[index].tags[field] = newValue
                    items[index].dirty = true
                }
            }
        }
        refreshPanel()
    }

    func convertAudio(to format: AudioConversionFormat) {
        let files = targets()
        guard !files.isEmpty else {
            alert(title: "Convert Audio", message: "Select one or more files first.")
            return
        }
        status = "Converting \(files.count) file\(files.count == 1 ? "" : "s") to \(format.rawValue)..."
        Task.detached {
            var converted: [AudioItem] = []
            var failures: [String] = []
            for item in files {
                do {
                    let output = try MediaTools.convert(item, to: format)
                    converted.append(MediaTools.read(output))
                } catch {
                    failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let convertedItems = converted
            let failureMessages = failures
            await MainActor.run {
                self.items += convertedItems
                self.selection = Set(convertedItems.map(\.id))
                self.updateSelectionState()
                self.status = "Converted \(convertedItems.count) file\(convertedItems.count == 1 ? "" : "s") to \(format.rawValue)"
                self.appendLog("Converted \(convertedItems.count) file\(convertedItems.count == 1 ? "" : "s") to \(format.rawValue)")
                for item in convertedItems {
                    self.appendLog("Created \(item.url.lastPathComponent)")
                }
                if !failureMessages.isEmpty {
                    self.alert(title: "Conversion warnings", message: failureMessages.prefix(8).joined(separator: "\n"))
                }
            }
        }
    }

    func export(kind: String) {
        let files = targets(requireSelection: false)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "tagforge-export.\(kind)"
        if panel.runModal() != .OK || panel.url == nil { return }
        guard let destination = panel.url else { return }
        let columns = ["filename", "title", "artist", "album", "album_artist", "track", "disc", "date", "genre", "duration", "codec", "path"]
        var text = ""
        switch kind {
        case "json":
            let rows = files.map { item in Dictionary(uniqueKeysWithValues: columns.map { ($0, item.value($0)) }) }
            if let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted]),
               let json = String(data: data, encoding: .utf8) {
                text = json
            }
        case "html":
            text = "<!doctype html><meta charset='utf-8'><table><thead><tr>"
            text += columns.map { "<th>\(displayName($0))</th>" }.joined()
            text += "</tr></thead><tbody>"
            for item in files {
                text += "<tr>" + columns.map { "<td>\(item.value($0))</td>" }.joined() + "</tr>"
            }
            text += "</tbody></table>"
        default:
            text = columns.map(csvEscape).joined(separator: ",") + "\n"
            for item in files {
                text += columns.map { csvEscape(item.value($0)) }.joined(separator: ",") + "\n"
            }
        }
        do {
            try text.write(to: destination, atomically: true, encoding: .utf8)
            appendLog("Exported \(files.count) rows to \(destination.path)")
        } catch {
            showError(error)
        }
    }

    func generatePlaylist() {
        let files = targets(requireSelection: false)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "playlist.m3u"
        if panel.runModal() != .OK || panel.url == nil { return }
        guard let destination = panel.url else { return }
        var text = "#EXTM3U\n"
        for item in files {
            let duration = item.technical["duration_seconds"] ?? "0"
            let title = item.tags["title"]?.isEmpty == false ? item.tags["title"]! : item.url.deletingPathExtension().lastPathComponent
            let artist = item.tags["artist"] ?? ""
            text += "#EXTINF:\(duration),\(artist.isEmpty ? title : "\(artist) - \(title)")\n"
            text += item.url.path + "\n"
        }
        do {
            try text.write(to: destination, atomically: true, encoding: .utf8)
            appendLog("Generated playlist with \(files.count) entries")
        } catch {
            showError(error)
        }
    }

    func addCover() {
        chooseCoverAndApply(title: "Add cover", verb: "Added cover")
    }

    func replaceCover() {
        chooseCoverAndApply(title: "Replace cover", verb: "Replaced cover")
    }

    func chooseCoverAndApply(title: String, verb: String) {
        let files = targets()
        guard !files.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.message = title
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.png, .jpeg, .webP]
        if panel.runModal() != .OK || panel.url == nil { return }
        guard let image = panel.url else { return }
        Task.detached {
            var changed: Set<AudioItem.ID> = []
            var failures: [String] = []
            for item in files {
                do {
                    try MediaTools.replaceCover(on: item.url, image: image)
                    changed.insert(item.id)
                } catch {
                    failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            await MainActor.run {
                self.refresh(ids: changed)
                self.appendLog("\(verb) on \(changed.count) files")
                if !failures.isEmpty { self.alert(title: "Cover warnings", message: failures.prefix(8).joined(separator: "\n")) }
            }
        }
    }

    func extractCover() {
        let files = targets()
        guard !files.isEmpty else { return }
        if files.count == 1 {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(files[0].url.deletingPathExtension().lastPathComponent)-cover.png"
            if panel.runModal() != .OK || panel.url == nil { return }
            guard let destination = panel.url else { return }
            do {
                try MediaTools.extractCover(from: files[0].url, to: destination)
                appendLog("Extracted cover to \(destination.path)")
            } catch {
                showError(error)
            }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            if panel.runModal() != .OK || panel.url == nil { return }
            guard let folder = panel.url else { return }
            for item in files {
                do {
                    let destination = folder.appendingPathComponent("\(item.url.deletingPathExtension().lastPathComponent)-cover.png")
                    try MediaTools.extractCover(from: item.url, to: destination)
                } catch {
                    appendLog("Cover extract failed for \(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
    }

    func removeCover() {
        let files = targets()
        guard !files.isEmpty else { return }
        Task.detached {
            var changed: Set<AudioItem.ID> = []
            var failures: [String] = []
            for item in files {
                do {
                    try MediaTools.removeCover(from: item.url)
                    changed.insert(item.id)
                } catch {
                    failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            await MainActor.run {
                self.refresh(ids: changed)
                self.appendLog("Removed covers from \(changed.count) files")
                if !failures.isEmpty { self.alert(title: "Cover warnings", message: failures.prefix(8).joined(separator: "\n")) }
            }
        }
    }

    func copyCover() -> Bool {
        guard let item = selectedItems.first, item.hasCover else {
            alert(title: "Copy Cover", message: "Select a file with embedded cover art.")
            return false
        }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("tagforge-copy-cover-\(UUID().uuidString).png")
        do {
            try MediaTools.extractCover(from: item.url, to: destination)
            guard let image = NSImage(contentsOf: destination) else {
                throw ToolError.badData("Could not read extracted cover image.")
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
            appendLog("Copied cover from \(item.url.lastPathComponent)")
            try? FileManager.default.removeItem(at: destination)
            return true
        } catch {
            try? FileManager.default.removeItem(at: destination)
            showError(error)
            return false
        }
    }

    func cutCover() {
        if copyCover() {
            removeCover()
        }
    }

    func pasteCover() {
        let files = targets()
        guard !files.isEmpty else { return }
        guard let image = NSPasteboard.general.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage else {
            alert(title: "Paste Cover", message: "The clipboard does not contain an image.")
            return
        }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("tagforge-paste-cover-\(UUID().uuidString).png")
        do {
            try writeImage(image, to: destination, format: .png, quality: 100)
        } catch {
            showError(error)
            return
        }
        Task.detached {
            var changed: Set<AudioItem.ID> = []
            var failures: [String] = []
            for item in files {
                do {
                    try MediaTools.replaceCover(on: item.url, image: destination)
                    changed.insert(item.id)
                } catch {
                    failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            try? FileManager.default.removeItem(at: destination)
            await MainActor.run {
                self.refresh(ids: changed)
                self.appendLog("Pasted cover on \(changed.count) files")
                if !failures.isEmpty { self.alert(title: "Cover warnings", message: failures.prefix(8).joined(separator: "\n")) }
            }
        }
    }

    func setCoverType(_ type: String) {
        applyCoverProperties(type: type, description: nil)
    }

    func setCoverDescription() {
        guard let description = ask("Set cover description", message: "Description", value: "") else { return }
        applyCoverProperties(type: nil, description: description)
    }

    func applyCoverProperties(type: String?, description: String?) {
        let files = targets().filter(\.hasCover)
        guard !files.isEmpty else {
            alert(title: "Cover Properties", message: "Select one or more files with embedded cover art.")
            return
        }
        Task.detached {
            var changed: Set<AudioItem.ID> = []
            var failures: [String] = []
            for item in files {
                do {
                    try MediaTools.setCoverProperties(on: item.url, type: type, description: description)
                    changed.insert(item.id)
                } catch {
                    failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            await MainActor.run {
                self.refresh(ids: changed)
                self.appendLog("Updated cover properties on \(changed.count) files")
                if !failures.isEmpty { self.alert(title: "Cover warnings", message: failures.prefix(8).joined(separator: "\n")) }
            }
        }
    }

    func adjustCover() {
        let files = targets().filter(\.hasCover)
        guard !files.isEmpty else {
            alert(title: "Adjust Cover", message: "Select one or more files with embedded cover art.")
            return
        }
        guard let options = askCoverAdjustment() else { return }
        Task.detached {
            var changed: Set<AudioItem.ID> = []
            var failures: [String] = []
            for item in files {
                do {
                    try MediaTools.adjustCover(on: item.url, options: options)
                    changed.insert(item.id)
                } catch {
                    failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            await MainActor.run {
                self.refresh(ids: changed)
                self.appendLog("Adjusted covers on \(changed.count) files")
                if !failures.isEmpty { self.alert(title: "Cover warnings", message: failures.prefix(8).joined(separator: "\n")) }
            }
        }
    }

    func manageCovers() {
        let actions = [
            "Add cover...",
            "Remove cover",
            "Replace cover",
            "Extract cover...",
            "Adjust cover",
            "Set cover type",
            "Set cover description..."
        ]
        guard let action = chooseCoverAction("Manage Covers", actions: actions) else { return }
        switch action {
        case "Add cover...":
            addCover()
        case "Remove cover":
            removeCover()
        case "Replace cover":
            replaceCover()
        case "Extract cover...":
            extractCover()
        case "Adjust cover":
            adjustCover()
        case "Set cover type":
            guard let type = chooseCoverAction("Set Cover Type", actions: coverTypeNames) else { return }
            setCoverType(type)
        case "Set cover description...":
            setCoverDescription()
        default:
            break
        }
    }

    func refresh(ids: Set<AudioItem.ID>) {
        for index in items.indices where ids.contains(items[index].id) {
            let refreshed = MediaTools.read(items[index].url)
            items[index].tags = refreshed.tags
            items[index].technical = refreshed.technical
            items[index].hasCover = refreshed.hasCover
            items[index].dirty = refreshed.dirty
        }
        updateSelectionState()
    }

    func quickLook() {
        let urls = selectedItems.prefix(8).map { $0.url }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.open(urls, withApplicationAt: URL(fileURLWithPath: "/System/Applications/Quick Look.app"), configuration: NSWorkspace.OpenConfiguration())
    }

    func reveal() {
        guard let first = selectedItems.first else { return }
        NSWorkspace.shared.activateFileViewerSelecting([first.url])
    }

    func openSelected() {
        guard let first = selectedItems.first else { return }
        NSWorkspace.shared.open(first.url)
    }

    func fetchJSON(_ url: URL, headers: [String: String] = [:]) throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue("TagForge/1.0 local macOS tag editor", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let semaphore = DispatchSemaphore(value: 0)
        var dataResult: Data?
        var errorResult: Error?
        URLSession.shared.dataTask(with: request) { data, _, error in
            dataResult = data
            errorResult = error
            semaphore.signal()
        }.resume()
        semaphore.wait()
        if let errorResult { throw errorResult }
        guard let dataResult,
              let json = try JSONSerialization.jsonObject(with: dataResult) as? [String: Any] else {
            throw ToolError.badData("Invalid JSON response")
        }
        return json
    }

    func musicBrainz() {
        guard let query = askTwo("MusicBrainz", firstLabel: "Artist", secondLabel: "Album") else { return }
        let files = targets()
        guard !files.isEmpty else {
            alert(title: "MusicBrainz", message: "Select files to receive imported tags.")
            return
        }
        status = "Searching MusicBrainz..."
        Task.detached {
            do {
                var terms: [String] = []
                if !query.0.isEmpty { terms.append("artist:\"\(query.0)\"") }
                if !query.1.isEmpty { terms.append("release:\"\(query.1)\"") }
                var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/")!
                components.queryItems = [
                    URLQueryItem(name: "query", value: terms.joined(separator: " AND ")),
                    URLQueryItem(name: "fmt", value: "json"),
                    URLQueryItem(name: "limit", value: "20")
                ]
                let search = try await MainActor.run { try self.fetchJSON(components.url!) }
                let releases = search["releases"] as? [[String: Any]] ?? []
                let rows = releases.map {
                    "\($0["score"] ?? "")  \($0["artist-credit-phrase"] ?? "") - \($0["title"] ?? "") (\($0["date"] ?? ""))"
                }
                await MainActor.run {
                    self.status = "Ready"
                    guard let choice = self.choose("MusicBrainz Results", rows: rows),
                          let releaseID = releases[choice]["id"] as? String else { return }
                    self.importMusicBrainzRelease(releaseID, files: files)
                }
            } catch {
                await MainActor.run { self.showError(error) }
            }
        }
    }

    func importMusicBrainzRelease(_ releaseID: String, files: [AudioItem]) {
        Task.detached {
            do {
                var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/\(releaseID)")!
                components.queryItems = [
                    URLQueryItem(name: "inc", value: "recordings+artist-credits+labels"),
                    URLQueryItem(name: "fmt", value: "json")
                ]
                let release = try await MainActor.run { try self.fetchJSON(components.url!) }
                let album = release["title"] as? String ?? ""
                let albumArtist = release["artist-credit-phrase"] as? String ?? ""
                let date = release["date"] as? String ?? ""
                let media = release["media"] as? [[String: Any]] ?? []
                var tracks: [[String: Any]] = []
                for (discIndex, medium) in media.enumerated() {
                    let mediumTracks = medium["tracks"] as? [[String: Any]] ?? []
                    tracks += mediumTracks.map { track in
                        var copy = track
                        copy["disc"] = "\(discIndex + 1)"
                        return copy
                    }
                }
                await MainActor.run {
                    for (offset, item) in files.enumerated() {
                        guard let index = self.items.firstIndex(where: { $0.id == item.id }) else { continue }
                        self.items[index].tags["album"] = album
                        self.items[index].tags["album_artist"] = albumArtist
                        self.items[index].tags["date"] = date
                        if offset < tracks.count {
                            let track = tracks[offset]
                            self.items[index].tags["track"] = track["number"] as? String ?? "\(offset + 1)"
                            self.items[index].tags["disc"] = track["disc"] as? String ?? ""
                            self.items[index].tags["title"] = track["title"] as? String ?? ""
                            self.items[index].tags["artist"] = track["artist-credit-phrase"] as? String ?? albumArtist
                        }
                        self.items[index].dirty = true
                    }
                    self.refreshPanel()
                    self.appendLog("Imported MusicBrainz tags for \(files.count) files")
                }
            } catch {
                await MainActor.run { self.showError(error) }
            }
        }
    }

    func discogs() {
        guard let query = askTwo("Discogs", firstLabel: "Artist", secondLabel: "Album") else { return }
        if discogsToken.isEmpty {
            let encoded = "\(query.0) \(query.1)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            NSWorkspace.shared.open(URL(string: "https://www.discogs.com/search/?q=\(encoded)&type=all")!)
            alert(title: "Discogs", message: "Set a Discogs personal token in the token field for direct import. A browser search was opened.")
            return
        }
        let files = targets()
        guard !files.isEmpty else { return }
        Task.detached {
            do {
                var components = URLComponents(string: "https://api.discogs.com/database/search")!
                components.queryItems = [
                    URLQueryItem(name: "q", value: "\(query.0) \(query.1)"),
                    URLQueryItem(name: "type", value: "release"),
                    URLQueryItem(name: "per_page", value: "20"),
                    URLQueryItem(name: "token", value: await self.discogsToken)
                ]
                let search = try await MainActor.run { try self.fetchJSON(components.url!) }
                let results = search["results"] as? [[String: Any]] ?? []
                let rows = results.map { "\($0["title"] ?? "") (\($0["year"] ?? ""))" }
                await MainActor.run {
                    guard let choice = self.choose("Discogs Results", rows: rows),
                          let resource = results[choice]["resource_url"] as? String,
                          let url = URL(string: "\(resource)?token=\(self.discogsToken)") else { return }
                    self.importDiscogsRelease(url, files: files)
                }
            } catch {
                await MainActor.run { self.showError(error) }
            }
        }
    }

    func importDiscogsRelease(_ url: URL, files: [AudioItem]) {
        Task.detached {
            do {
                let release = try await MainActor.run { try self.fetchJSON(url) }
                let album = release["title"] as? String ?? ""
                let artistsArray = release["artists"] as? [[String: Any]] ?? []
                let artists = artistsArray.compactMap { $0["name"] as? String }.joined(separator: ", ")
                let year = "\(release["year"] ?? "")"
                let tracks = release["tracklist"] as? [[String: Any]] ?? []
                await MainActor.run {
                    for (offset, item) in files.enumerated() {
                        guard let index = self.items.firstIndex(where: { $0.id == item.id }) else { continue }
                        self.items[index].tags["album"] = album
                        self.items[index].tags["album_artist"] = artists
                        self.items[index].tags["artist"] = artists
                        self.items[index].tags["date"] = year
                        if offset < tracks.count {
                            self.items[index].tags["track"] = tracks[offset]["position"] as? String ?? "\(offset + 1)"
                            self.items[index].tags["title"] = tracks[offset]["title"] as? String ?? ""
                        }
                        self.items[index].dirty = true
                    }
                    self.refreshPanel()
                    self.appendLog("Imported Discogs tags for \(files.count) files")
                }
            } catch {
                await MainActor.run { self.showError(error) }
            }
        }
    }
}

struct ContentView: View {
    @StateObject private var model = LibraryModel()

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HSplitView {
                sidebar
                    .frame(minWidth: 285, idealWidth: 320, maxWidth: 380)
                mainTable
                    .frame(minWidth: 720)
            }
            Divider()
            HStack {
                Text(model.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(model.filteredItems.count) of \(model.items.count) files")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .frame(minWidth: 1050, minHeight: 680)
        .onChange(of: model.selection) { _, _ in
            model.updateSelectionState()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button("Open Folder") { model.openFolder() }
            Button("Open Files") { model.openFiles() }
            Button("Open Playlist") { model.openPlaylist() }
            Button("Save") { model.save() }
                .keyboardShortcut("s", modifiers: .command)
            Divider().frame(height: 22)
            Button("Tag -> Filename") { model.tagToFilename() }
            Button("Filename -> Tag") { model.filenameToTag() }
            Button("Tag -> Tag") { model.tagToTag() }
            Button("Auto Number") { model.autoNumber() }
            Button("Extended Tags") { model.editExtendedTags() }
            Menu("Actions") {
                Button("Replace") { model.replaceText() }
                Button("Regex Replace") { model.replaceText(regex: true) }
                Button("Title Case") { model.caseConversion(mode: "Title") }
                Button("Uppercase") { model.caseConversion(mode: "Upper") }
                Button("Lowercase") { model.caseConversion(mode: "Lower") }
            }
            Menu("Covers") {
                coverArtMenu
            }
            Menu("Export") {
                Button("CSV") { model.export(kind: "csv") }
                Button("JSON") { model.export(kind: "json") }
                Button("HTML") { model.export(kind: "html") }
                Button("M3U Playlist") { model.generatePlaylist() }
            }
            Menu("Tag Sources") {
                Button("MusicBrainz") { model.musicBrainz() }
                Button("Discogs") { model.discogs() }
            }
            Spacer()
            Toggle("Subfolders", isOn: $model.recursive)
                .toggleStyle(.checkbox)
            TextField("Filter", text: $model.filter)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
        }
        .padding(10)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Cover Art")
                .font(.headline)
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
                if let image = model.coverPreviewImage {
                    if model.correctCoverAspectRatio {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .padding(8)
                    } else {
                        Image(nsImage: image)
                            .resizable()
                            .padding(8)
                    }
                } else {
                    Text(model.coverPreviewText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(12)
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .contextMenu {
                coverArtMenu
            }
            HStack {
                Button("Add") { model.addCover() }
                Button("Replace") { model.replaceCover() }
                Button("Remove") { model.removeCover() }
            }
            .buttonStyle(.bordered)
            Divider()
            Text("Tag Panel")
                .font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(commonFields, id: \.self) { field in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayName(field))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField(displayName(field), text: binding(for: field))
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    Button("Apply to Selection") {
                        model.applyPanel()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
                }
            }
            Divider()
            Text("Discogs Token")
                .font(.caption)
                .foregroundStyle(.secondary)
            SecureField("optional token", text: $model.discogsToken)
                .textFieldStyle(.roundedBorder)
            Divider()
            Text("Log")
                .font(.headline)
            ScrollView {
                Text(model.log.isEmpty ? "No activity yet." : model.log)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(minHeight: 120)
        }
        .padding(12)
    }

    @ViewBuilder
    private var coverArtMenu: some View {
        Button("Add cover...") { model.addCover() }
        Button("Remove cover") { model.removeCover() }
        Button("Replace cover") { model.replaceCover() }
        Button("Extract cover...") { model.extractCover() }
        Button("Adjust cover") { model.adjustCover() }
        Button("Manage covers...") { model.manageCovers() }
        Divider()
        Menu("Set cover type") {
            ForEach(coverTypeNames, id: \.self) { type in
                Button(type) { model.setCoverType(type) }
            }
        }
        Button("Set cover description...") { model.setCoverDescription() }
        Divider()
        Button("Cut cover") { model.cutCover() }
        Button("Copy cover") { _ = model.copyCover() }
        Button("Paste cover") { model.pasteCover() }
        Divider()
        Toggle("Correct aspect ratio", isOn: $model.correctCoverAspectRatio)
    }

    private var mainTable: some View {
        Table(model.filteredItems, selection: $model.selection) {
            TableColumn("File") { item in
                HStack {
                    Text(item.dirty ? "*" : "")
                        .foregroundStyle(.orange)
                        .frame(width: 10)
                    Text(item.url.lastPathComponent)
                }
            }
            TableColumn("Title") { item in editableTagField(item, field: "title", title: "Title") }
            TableColumn("Artist") { item in editableTagField(item, field: "artist", title: "Artist") }
            TableColumn("Album") { item in editableTagField(item, field: "album", title: "Album") }
            TableColumn("Track") { item in editableTagField(item, field: "track", title: "Track") }
            TableColumn("Disc") { item in editableTagField(item, field: "disc", title: "Disc") }
            TableColumn("Date") { item in editableTagField(item, field: "date", title: "Date") }
            TableColumn("Duration") { Text($0.technical["duration"] ?? "") }
            TableColumn("Codec") { Text($0.technical["codec"] ?? "") }
            TableColumn("Path") { Text($0.url.path) }
        }
        .contextMenu {
            Button("Save") { model.save() }
            Button("Reveal in Finder") { model.reveal() }
            Button("Open File") { model.openSelected() }
            Button("Quick Look") { model.quickLook() }
            Divider()
            Menu("Convert Audio To") {
                ForEach(AudioConversionFormat.allCases, id: \.self) { format in
                    Button(format.rawValue) { model.convertAudio(to: format) }
                }
            }
            Divider()
            Button("Extended Tags") { model.editExtendedTags() }
            Divider()
            coverArtMenu
        }
    }

    private func editableTagField(_ item: AudioItem, field: String, title: String) -> some View {
        TextField(title, text: Binding {
            model.tagValue(item.id, field: field)
        } set: { value in
            model.updateTagValue(item.id, field: field, value: value)
        })
        .textFieldStyle(.plain)
    }

    private func binding(for field: String) -> Binding<String> {
        Binding {
            model.panelValues[field] ?? ""
        } set: { value in
            model.panelValues[field] = value
        }
    }
}

@main
struct TagForgeNativeApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
