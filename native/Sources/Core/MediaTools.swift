import AppKit
import Foundation

enum CoverImageFormat: String, CaseIterable, Sendable, Identifiable {
    case original = "Original"
    case jpeg = "JPEG"
    case png = "PNG"
    var id: String { rawValue }
}

enum CoverResizeStrategy: String, CaseIterable, Sendable, Identifiable {
    case maxSize = "Shrink to fit"
    case minSize = "Enlarge to fill"
    case scaleToSquare = "Scale to square"
    case cropToSquare = "Crop to square"
    var id: String { rawValue }
}

struct CoverAdjustment: Sendable {
    var format: CoverImageFormat = .jpeg
    var quality: Int = 90
    var resize: Bool = true
    var size: Int = 1000
    var strategy: CoverResizeStrategy = .maxSize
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
        var args = ["-v", "quiet", "-print_format", "json"]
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
            for (key, value) in rawTags {
                tags[normalizeKey(key)] = "\(value)"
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

    static func tempOutput(for url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        let name = ".\(url.deletingPathExtension().lastPathComponent).tagwave.\(UUID().uuidString).\(url.pathExtension)"
        return folder.appendingPathComponent(name)
    }

    static func uniqueConversionOutput(for url: URL, format: AudioConversionFormat) -> URL {
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let targetExtension = format.fileExtension
        let direct = folder.appendingPathComponent(stem).appendingPathExtension(targetExtension)
        if url.pathExtension.lowercased() != targetExtension && !FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        var counter = 1
        while true {
            let suffix = counter == 1 ? "converted" : "converted \(counter)"
            let candidate = folder.appendingPathComponent("\(stem) (\(suffix))").appendingPathExtension(targetExtension)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            counter += 1
        }
    }

    /// Writes `item.tags` into the file through a temporary copy.
    /// Keys that existed on disk but were removed are written empty so ffmpeg drops them.
    static func save(_ item: AudioItem) throws {
        let output = tempOutput(for: item.url)
        var args = ["-v", "error", "-y", "-i", item.url.path, "-map", "0", "-map_metadata", "0", "-c", "copy"]
        let keys = Set(item.tags.keys).union(commonFields).union(item.diskTags.keys)
        for key in keys.sorted() {
            args += ["-metadata", "\(key)=\(item.tags[key] ?? "")"]
        }
        if item.url.pathExtension.lowercased() == "mp3" {
            args += ["-id3v2_version", "3"]
        }
        args.append(output.path)
        do {
            _ = try ProcessRunner.check(try find("ffmpeg"), args)
            if FileManager.default.fileExists(atPath: item.url.path) {
                _ = try FileManager.default.replaceItemAt(item.url, withItemAt: output)
            }
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    static func convert(_ item: AudioItem, to format: AudioConversionFormat) throws -> URL {
        let output = uniqueConversionOutput(for: item.url, format: format)
        var args = ["-v", "error", "-y", "-i", item.url.path, "-map", "0:a:0", "-map_metadata", "0", "-vn"]
        args += format.ffmpegCodecArguments
        if format == .mp3 {
            args += ["-id3v2_version", "3"]
        } else if format == .m4a {
            args += ["-movflags", "use_metadata_tags"]
        }
        args.append(output.path)
        do {
            _ = try ProcessRunner.check(try find("ffmpeg"), args)
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    static func ensureCoverSafe(_ url: URL) throws {
        let json = try ffprobeJSON(url, includeFormat: false)
        for stream in json["streams"] as? [[String: Any]] ?? [] where (stream["codec_type"] as? String) == "video" {
            let disposition = stream["disposition"] as? [String: Any] ?? [:]
            if (disposition["attached_pic"] as? Int) != 1 {
                throw ToolError.processFailed("Refusing to change artwork on \(url.lastPathComponent) because it contains a video stream.")
            }
        }
    }

    /// Returns the embedded cover's original encoded bytes (JPEG or PNG).
    static func coverData(from url: URL) throws -> Data {
        let data = try ProcessRunner.check(try find("ffmpeg"), [
            "-v", "error", "-i", url.path, "-map", "0:v:0", "-frames:v", "1", "-c", "copy", "-f", "image2pipe", "-"
        ])
        guard !data.isEmpty else { throw ToolError.badData("No artwork in \(url.lastPathComponent).") }
        return data
    }

    static func extractCover(from url: URL, to destination: URL) throws {
        _ = try ProcessRunner.check(try find("ffmpeg"), [
            "-v", "error", "-y", "-i", url.path, "-map", "0:v:0", "-frames:v", "1", destination.path
        ])
    }

    static func removeCover(from url: URL) throws {
        try ensureCoverSafe(url)
        let output = tempOutput(for: url)
        do {
            _ = try ProcessRunner.check(try find("ffmpeg"), [
                "-v", "error", "-y", "-i", url.path, "-map", "0", "-map", "-0:v", "-map_metadata", "0", "-c", "copy", output.path
            ])
            _ = try FileManager.default.replaceItemAt(url, withItemAt: output)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    static func replaceCover(on url: URL, image: URL) throws {
        try ensureCoverSafe(url)
        let output = tempOutput(for: url)
        var args = [
            "-v", "error", "-y", "-i", url.path, "-i", image.path,
            "-map", "0", "-map", "-0:v", "-map", "1:v:0", "-map_metadata", "0", "-c", "copy",
            "-disposition:v:0", "attached_pic",
            "-metadata:s:v", "title=Album cover",
            "-metadata:s:v", "comment=Cover (front)"
        ]
        if url.pathExtension.lowercased() == "mp3" { args += ["-id3v2_version", "3"] }
        args.append(output.path)
        do {
            _ = try ProcessRunner.check(try find("ffmpeg"), args)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: output)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    static func setCoverProperties(on url: URL, type: String?, description: String?) throws {
        try ensureCoverSafe(url)
        let output = tempOutput(for: url)
        var args = ["-v", "error", "-y", "-i", url.path, "-map", "0", "-map_metadata", "0", "-c", "copy", "-disposition:v", "attached_pic"]
        if let description { args += ["-metadata:s:v", "title=\(description)"] }
        if let type { args += ["-metadata:s:v", "comment=\(type)"] }
        args.append(output.path)
        do {
            _ = try ProcessRunner.check(try find("ffmpeg"), args)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: output)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    static func adjustCover(on url: URL, options: CoverAdjustment) throws {
        try ensureCoverSafe(url)
        let adjustedExtension = options.format == .png ? "png" : "jpg"
        let adjusted = FileManager.default.temporaryDirectory
            .appendingPathComponent("tagwave-cover-adjusted-\(UUID().uuidString).\(adjustedExtension)")
        defer { try? FileManager.default.removeItem(at: adjusted) }
        let data = try coverData(from: url)
        guard let image = NSImage(data: data) else {
            throw ToolError.badData("Could not read the embedded artwork.")
        }
        let result = adjustedImage(image, options: options)
        let format: CoverImageFormat = options.format == .original ? (data.starts(with: [0x89, 0x50]) ? .png : .jpeg) : options.format
        try writeImage(result, to: adjusted, format: format, quality: options.quality)
        try replaceCover(on: url, image: adjusted)
    }
}

func scanAudioFiles(urls: [URL], recursive: Bool) -> [URL] {
    var result: [URL] = []
    for url in urls {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
        if !isDir.boolValue {
            if supportedExtensions.contains(url.pathExtension.lowercased()) { result.append(url) }
            continue
        }
        if recursive {
            if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                for case let fileURL as URL in enumerator where supportedExtensions.contains(fileURL.pathExtension.lowercased()) {
                    result.append(fileURL)
                }
            }
        } else if let children = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            result += children.filter { supportedExtensions.contains($0.pathExtension.lowercased()) }
        }
    }
    return Array(Set(result.map(\.standardizedFileURL))).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
}

func readPlaylist(_ url: URL) -> [URL] {
    guard let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { return [] }
    return text.split(whereSeparator: \.isNewline).compactMap { raw in
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        let resolved = line.hasPrefix("/") ? URL(fileURLWithPath: line) : url.deletingLastPathComponent().appendingPathComponent(line)
        return supportedExtensions.contains(resolved.pathExtension.lowercased()) ? resolved.standardizedFileURL : nil
    }
}

func adjustedImage(_ image: NSImage, options: CoverAdjustment) -> NSImage {
    guard options.resize, options.size > 0 else { return image }
    let rep = image.representations.first
    let sourceSize = rep.map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? image.size
    guard sourceSize.width > 0, sourceSize.height > 0 else { return image }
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
        sourceRect = NSRect(x: (sourceSize.width - edge) / 2, y: (sourceSize.height - edge) / 2, width: edge, height: edge)
    }

    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(targetSize.width), pixelsHigh: Int(targetSize.height),
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return image }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    // Draw in pixel space: scale the source rect from pixels to the image's point size.
    let pointScaleX = image.size.width / sourceSize.width
    let pointScaleY = image.size.height / sourceSize.height
    let fromRect = NSRect(x: sourceRect.minX * pointScaleX, y: sourceRect.minY * pointScaleY,
                          width: sourceRect.width * pointScaleX, height: sourceRect.height * pointScaleY)
    image.draw(in: NSRect(origin: .zero, size: targetSize), from: fromRect, operation: .copy, fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()
    let output = NSImage(size: targetSize)
    output.addRepresentation(bitmap)
    return output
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
