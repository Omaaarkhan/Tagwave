import AppKit
import Foundation

enum CoverImageFormat: String, CaseIterable, Sendable, Identifiable {
    case original = "Original"
    case jpeg = "JPEG"
    case png = "PNG"
    var id: String { rawValue }
}

enum AudioConversionFormat: String, CaseIterable, Sendable, Identifiable {
    case mp3 = "MP3"
    case wav = "WAV"
    case m4a = "M4A"
    case flac = "FLAC"
    case aiff = "AIFF"
    case ogg = "OGG"
    case opus = "OPUS"

    var id: String { rawValue }
    var fileExtension: String { rawValue.lowercased() }

    var ffmpegCodecArguments: [String] {
        switch self {
        case .mp3: return ["-codec:a", "libmp3lame", "-b:a", "320k"]
        case .wav: return ["-codec:a", "pcm_s16le"]
        case .m4a: return ["-codec:a", "aac", "-b:a", "256k"]
        case .flac: return ["-codec:a", "flac"]
        case .aiff: return ["-codec:a", "pcm_s16be"]
        case .ogg: return ["-codec:a", "libvorbis", "-q:a", "5"]
        case .opus: return ["-codec:a", "libopus", "-b:a", "160k"]
        }
    }
}

/// MP4 files, whose tags need help beyond ffmpeg. See `MP4Tags`.
let mp4Extensions: Set<String> = ["m4a", "m4b", "m4v", "mp4"]
/// Formats that can hold a real video stream as well as artwork.
private let videoExtensions: Set<String> = ["mp4", "m4v", "mkv", "webm"]

enum MediaTools {
    static let ffmpegPathKey = "ffmpegPath"
    static let ffprobePathKey = "ffprobePath"

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String] = [:]

    /// Standard install locations, searched after any configured path and $PATH.
    /// Apps launched from Finder get a minimal PATH, so Homebrew and MacPorts prefixes are listed explicitly.
    static let searchDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin", "/bin"]

    static func resetToolCache() {
        cacheLock.lock(); cache.removeAll(); cacheLock.unlock()
    }

    static func find(_ name: String) throws -> String {
        cacheLock.lock()
        if let cached = cache[name] { cacheLock.unlock(); return cached }
        cacheLock.unlock()

        let path = try locate(name)
        cacheLock.lock(); cache[name] = path; cacheLock.unlock()
        return path
    }

    /// Finds a tool without caching. Used by Settings to show what was detected.
    static func locate(_ name: String) throws -> String {
        let key = name == "ffmpeg" ? ffmpegPathKey : ffprobePathKey
        if let configured = UserDefaults.standard.string(forKey: key)?.trimmingCharacters(in: .whitespaces), !configured.isEmpty {
            let expanded = (configured as NSString).expandingTildeInPath
            if FileManager.default.isExecutableFile(atPath: expanded) { return expanded }
        }
        var folders: [String] = []
        if let pathValue = ProcessInfo.processInfo.environment["PATH"] {
            folders += pathValue.split(separator: ":").map(String.init)
        }
        folders += searchDirectories
        for folder in folders {
            let path = (folder as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        throw ToolError.missingTool(name)
    }

    static func ffprobeJSON(_ url: URL, includeFormat: Bool = true) throws -> [String: Any] {
        var args = ["-v", "error", "-print_format", "json"]
        if includeFormat { args.append("-show_format") }
        args += ["-show_streams", url.path]
        let data = try ProcessRunner.check(try find("ffprobe"), args)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ToolError.badData("ffprobe returned invalid JSON for \(url.lastPathComponent)")
        }
        return json
    }

    static func read(_ url: URL, id: UUID = UUID(), sourceID: UUID? = nil) -> AudioItem {
        do {
            let json = try ffprobeJSON(url)
            let format = json["format"] as? [String: Any] ?? [:]
            let streams = json["streams"] as? [[String: Any]] ?? []
            var rawTags = format["tags"] as? [String: Any] ?? [:]
            // Ogg/Opus/FLAC-in-Ogg keep tags on the audio stream rather than the container.
            let audio = streams.first { ($0["codec_type"] as? String) == "audio" } ?? [:]
            if rawTags.isEmpty, let streamTags = audio["tags"] as? [String: Any] {
                rawTags = streamTags
            }
            var tags: [String: String] = [:]
            // Two tags can mean the same field, such as DATE and YEAR. The one with the field's own name wins.
            for (key, value) in rawTags.sorted(by: { $0.key < $1.key }) {
                let field = fieldName(forTag: key)
                let hasOwnName = key.lowercased() == field
                if hasOwnName || tags[field] == nil { tags[field] = "\(value)" }
            }
            if mp4Extensions.contains(url.pathExtension.lowercased()), tags["bpm"] == nil,
               let file = try? Data(contentsOf: url, options: .mappedIfSafe) {
                tags["bpm"] = MP4Tags.bpm(in: file)
            }
            for field in commonFields where tags[field] == nil {
                tags[field] = ""
            }

            let duration = Double((format["duration"] as? String) ?? (audio["duration"] as? String) ?? "0") ?? 0
            let bitrate = Int((format["bit_rate"] as? String) ?? (audio["bit_rate"] as? String) ?? "0") ?? 0
            let cover = streams.first { stream in
                let disposition = stream["disposition"] as? [String: Any] ?? [:]
                return (disposition["attached_pic"] as? Int) == 1
            }
            var technical: [String: String] = [
                "duration": formatDuration(duration),
                "duration_seconds": String(Int(duration.rounded())),
                "bitrate": bitrate > 0 ? "\(bitrate / 1000) kbps" : "",
                "sample_rate": (audio["sample_rate"] as? String).map { "\($0) Hz" } ?? "",
                "codec": audio["codec_name"] as? String ?? format["format_name"] as? String ?? "",
                "format": format["format_name"] as? String ?? "",
                "channels": (audio["channels"] as? Int).map(channelName) ?? "",
                "cover": cover == nil ? "" : "yes"
            ]
            if let cover {
                let w = cover["width"] as? Int ?? 0
                let h = cover["height"] as? Int ?? 0
                let codec = (cover["codec_name"] as? String ?? "").replacingOccurrences(of: "mjpeg", with: "jpeg").uppercased()
                technical["cover_info"] = w > 0 ? "\(w) × \(h) \(codec)" : codec
                if w > 0, h > 0 { technical["cover_px"] = String(min(w, h)) }
            }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
                if let size = attrs[.size] as? Int64 {
                    technical["file_bytes"] = String(size)
                    technical["file_size"] = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
                }
                if let date = attrs[.modificationDate] as? Date {
                    technical["modified"] = date.formatted(date: .abbreviated, time: .shortened)
                }
            }
            return AudioItem(id: id, url: url, tags: tags, technical: technical, hasCover: cover != nil, sourceID: sourceID)
        } catch {
            return AudioItem(id: id, url: url, tags: Dictionary(uniqueKeysWithValues: commonFields.map { ($0, "") }), technical: [:], hasCover: false, error: error.localizedDescription, sourceID: sourceID)
        }
    }

    static func channelName(_ count: Int) -> String {
        switch count {
        case 1: return "Mono"
        case 2: return "Stereo"
        default: return "\(count) channels"
        }
    }

    static func formatDuration(_ duration: Double) -> String {
        guard duration > 0 else { return "" }
        let seconds = Int(duration.rounded())
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Returns the embedded cover's original encoded bytes (JPEG or PNG).
    static func coverData(from url: URL) throws -> Data {
        var stream = "0:v:0"
        if videoExtensions.contains(url.pathExtension.lowercased()), let cover = try MediaProbe(url).coverStreams.first {
            stream = "0:\(cover.index)"
        }
        let data = try pictureData(from: url, stream: stream)
        guard !data.isEmpty else { throw ToolError.badData("No artwork in \(url.lastPathComponent).") }
        return data
    }

    static func pictureData(from url: URL, stream: String) throws -> Data {
        try ProcessRunner.check(try find("ffmpeg"), [
            "-v", "error", "-i", url.path, "-map", stream, "-frames:v", "1", "-c", "copy", "-f", "image2pipe", "-"
        ])
    }
}

private func isAudioFile(_ url: URL) -> Bool {
    guard supportedExtensions.contains(url.pathExtension.lowercased()) else { return false }
    return (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
}

/// Finds the audio files in files and folders. Links are followed to the real file. Apps and project packages
/// (GarageBand, Logic) are skipped, because the sounds inside them belong to the package.
func scanAudioFiles(urls: [URL], recursive: Bool) -> [URL] {
    var result: [URL] = []
    for link in urls {
        let url = link.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
        if !isDir.boolValue {
            if isAudioFile(url) { result.append(url) }
            continue
        }
        if recursive {
            if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                for case let fileURL as URL in enumerator {
                    let target = fileURL.resolvingSymlinksInPath()
                    if isAudioFile(target) { result.append(target) }
                }
            }
        } else if let children = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for child in children {
                let target = child.resolvingSymlinksInPath()
                if isAudioFile(target) { result.append(target) }
            }
        }
    }
    return Array(Set(result.map(\.standardizedFileURL))).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
}

/// The audio files a playlist (M3U or M3U8) lists. Streams and paths on a Windows drive are left out.
func readPlaylist(_ url: URL) -> [URL] {
    guard let data = try? Data(contentsOf: url), let text = playlistText(data) else { return [] }
    var result: [URL] = []
    for rawLine in text.split(whereSeparator: \.isNewline) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("#") else { continue }
        guard let entry = playlistEntry(line, folder: url.deletingLastPathComponent()) else { continue }
        if supportedExtensions.contains(entry.pathExtension.lowercased()) { result.append(entry.standardizedFileURL) }
    }
    return result
}

private func playlistText(_ data: Data) -> String? {
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
    let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    return text?.replacingOccurrences(of: "\u{FEFF}", with: "")
}

private func playlistEntry(_ line: String, folder: URL) -> URL? {
    if line.lowercased().hasPrefix("file:") {
        guard let link = URL(string: line), !link.path.isEmpty else { return nil }
        return URL(fileURLWithPath: link.path)
    }
    let isOnWindowsDrive = line.range(of: "^[A-Za-z]:[\\\\/]", options: .regularExpression) != nil
    guard !line.contains("://"), !isOnWindowsDrive else { return nil }

    func resolve(_ path: String) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        return expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : folder.appendingPathComponent(expanded)
    }
    // Some apps percent-encode paths, and Windows apps use backslashes. Both are also legal in file names,
    // so the path as written is tried first.
    let spellings = [line, line.removingPercentEncoding ?? line, line.replacingOccurrences(of: "\\", with: "/")]
    for spelling in spellings {
        let candidate = resolve(spelling)
        if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
    }
    return resolve(line)
}

func writeImage(_ image: NSImage, to url: URL, format: CoverImageFormat, quality: Int) throws {
    let bitmap: NSBitmapImageRep
    if let existing = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first {
        bitmap = existing
    } else if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
        bitmap = rep
    } else {
        throw ToolError.badData("Could not encode the artwork.")
    }
    let fileType: NSBitmapImageRep.FileType = format == .png ? .png : .jpeg
    let clamped = max(1, min(100, quality))
    let properties: [NSBitmapImageRep.PropertyKey: Any] = fileType == .jpeg ? [.compressionFactor: NSNumber(value: Double(clamped) / 100.0)] : [:]
    guard let data = bitmap.representation(using: fileType, properties: properties) else {
        throw ToolError.badData("Could not write the adjusted artwork.")
    }
    try data.write(to: url, options: .atomic)
}
