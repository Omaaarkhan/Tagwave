import Foundation

/// What ffprobe says about a file, as needed to rewrite it without losing anything.
struct MediaProbe {
    struct CoverStream {
        var index: Int
        var type: String
        var description: String
    }

    var formatName = ""
    var duration = 0.0
    /// Tags under the names the file uses.
    var rawTags: [String: String] = [:]
    var coverStreams: [CoverStream] = []
    var hasVideo = false
    var attachmentCount = 0
    var bitDepth = 0

    init(_ url: URL) throws {
        let json = try MediaTools.ffprobeJSON(url)
        let format = json["format"] as? [String: Any] ?? [:]
        formatName = format["format_name"] as? String ?? ""
        duration = Double(format["duration"] as? String ?? "") ?? 0
        var tags = format["tags"] as? [String: Any] ?? [:]

        for stream in json["streams"] as? [[String: Any]] ?? [] {
            let streamTags = stream["tags"] as? [String: Any] ?? [:]
            switch stream["codec_type"] as? String {
            case "audio":
                if tags.isEmpty { tags = streamTags }
                let depth = stream["bits_per_raw_sample"] as? String ?? ""
                bitDepth = max(bitDepth, Int(depth) ?? 0, stream["bits_per_sample"] as? Int ?? 0)
            case "video":
                let disposition = stream["disposition"] as? [String: Any] ?? [:]
                if (disposition["attached_pic"] as? Int) == 1 {
                    coverStreams.append(CoverStream(index: stream["index"] as? Int ?? 0,
                                                    type: streamTags["comment"] as? String ?? "",
                                                    description: streamTags["title"] as? String ?? ""))
                } else {
                    hasVideo = true
                }
            case "attachment":
                attachmentCount += 1
            default:
                break
            }
        }
        for (key, value) in tags { rawTags[key] = "\(value)" }
    }
}

/// Changing files. Every change is written to a temporary copy, which is read back and compared with the
/// original before it takes the original's place.
extension MediaTools {
    /// How a format's tags and artwork have to be written.
    private enum Container {
        case id3, ogg, mp4, matroska, flac
        /// Text only: ffmpeg can't write artwork to these.
        case textOnly

        init(_ url: URL) {
            switch url.pathExtension.lowercased() {
            case "mp3", "aif", "aiff", "wav": self = .id3
            case "ogg", "oga", "opus": self = .ogg
            case "m4a", "m4b", "m4v", "mp4": self = .mp4
            case "mka", "mkv": self = .matroska
            case "flac": self = .flac
            default: self = .textOnly
            }
        }
    }

    // MARK: Tags

    /// Writes the fields that differ from `item.diskTags` and leaves every other tag in the file alone.
    /// Returns the fields the format couldn't store.
    @discardableResult
    static func save(_ item: AudioItem) throws -> [String] {
        let changes = changedTags(item)
        guard !changes.isEmpty else { return [] }
        let written = try rewrite(item.url, changes: changes, pictures: nil)
        var dropped: [String] = []
        for (field, value) in changes where !value.isEmpty && (written.tags[field] ?? "").isEmpty {
            dropped.append(field)
        }
        return dropped.sorted()
    }

    /// Changed fields and their new values. An empty value removes the field.
    static func changedTags(_ item: AudioItem) -> [String: String] {
        var changes: [String: String] = [:]
        for field in Set(item.tags.keys).union(item.diskTags.keys) {
            let value = item.tags[field] ?? ""
            if value != item.diskTags[field] ?? "" { changes[field] = value }
        }
        return changes
    }

    // MARK: Artwork

    /// Every picture in the file, in order. The first is the one shown as its artwork.
    static func pictures(in url: URL) throws -> [EmbeddedPicture] {
        try pictures(in: url, probe: MediaProbe(url))
    }

    private static func pictures(in url: URL, probe: MediaProbe) throws -> [EmbeddedPicture] {
        var result: [EmbeddedPicture] = []
        for stream in probe.coverStreams {
            let data = try pictureData(from: url, stream: "0:\(stream.index)")
            guard !data.isEmpty else { throw ToolError.badData("The artwork in \(url.lastPathComponent) couldn't be read.") }
            result.append(EmbeddedPicture(data: data, type: EmbeddedPicture.typeNumber(named: stream.type), description: stream.description))
        }
        return result
    }

    /// Replaces every picture in the file.
    static func setPictures(_ pictures: [EmbeddedPicture], on url: URL) throws {
        let written = try rewrite(url, changes: [:], pictures: pictures)
        guard written.hasCover == !pictures.isEmpty else {
            throw ToolError.processFailed("The artwork couldn't be stored in this \(url.pathExtension.uppercased()) file.")
        }
    }

    // MARK: Rewriting

    /// Writes a changed copy, checks it and moves it into place. `pictures` is nil when the artwork stays as it is.
    private static func rewrite(_ link: URL, changes: [String: String], pictures: [EmbeddedPicture]?) throws -> AudioItem {
        let url = link.resolvingSymlinksInPath()
        let kind = url.pathExtension.uppercased()
        guard !readOnlyExtensions.contains(url.pathExtension.lowercased()) else {
            throw ToolError.processFailed("\(appName) can read \(kind) files, but ffmpeg can't write them.")
        }
        let probe = try MediaProbe(url)
        if pictures != nil, probe.hasVideo {
            throw ToolError.processFailed("Refusing to change artwork on \(url.lastPathComponent) because it contains a video stream.")
        }

        // The name is short because the original's may already be as long as the file system allows.
        let output = url.deletingLastPathComponent().appendingPathComponent(".tagwave.\(UUID().uuidString).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at: output) }

        let container = Container(url)
        let isDone = container == .id3 ? try editID3(url, probe: probe, to: output, changes: changes, pictures: pictures) : false
        if !isDone {
            try remux(url, probe: probe, container: container, to: output, changes: changes, pictures: pictures)
        }

        let written = read(output)
        let writtenDuration = try MediaProbe(output).duration
        guard !written.hasError, abs(writtenDuration - probe.duration) <= max(2, probe.duration * 0.02) else {
            throw ToolError.processFailed("The rewritten copy didn't match the original, so the file was left as it was.")
        }
        // Replacing a file that's gone would bring it back under its old name.
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ToolError.processFailed("\(url.lastPathComponent) was moved or deleted while it was being saved.")
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: output)
        return written
    }

    // MARK: MP3, AIFF and WAV

    /// Edits the ID3 tag directly. Returns false when the file is built in a way that needs ffmpeg after all.
    private static func editID3(_ url: URL, probe: MediaProbe, to output: URL, changes: [String: String],
                                pictures: [EmbeddedPicture]?) throws -> Bool {
        let file = try Data(contentsOf: url, options: .mappedIfSafe)

        func edited(_ original: ID3Tag) -> ID3Tag {
            var tag = original
            if tag.isEmpty {
                // Start from what the file has in older kinds of tag, since players stop looking there once there's an ID3v2 tag.
                for (key, value) in probe.rawTags.sorted(by: { $0.key < $1.key }) where key.lowercased() != "encoder" {
                    tag.set(fieldName(forTag: key), to: value)
                }
            }
            for (field, value) in changes.sorted(by: { $0.key < $1.key }) { tag.set(field, to: value) }
            if let pictures { tag.setPictures(pictures) }
            return tag
        }

        var pieces: [Data]?
        if probe.formatName == "mp3" {
            var length = 0
            guard let tag = ID3Tag(at: file, length: &length) else { return false }
            var audio = file[length...]
            // An ID3v1 tag at the end would keep the old values.
            if audio.count >= 128, audio.suffix(128).starts(with: Data("TAG".utf8)) { audio = audio.dropLast(128) }
            pieces = [edited(tag).encoded(), audio]
        } else if probe.formatName == "wav" || probe.formatName == "aiff" {
            guard var chunked = ChunkedAudio(file), let tag = chunked.id3Tag() else { return false }
            chunked.setID3Tag(edited(tag))
            chunked.updateNativeText(changes)
            pieces = chunked.pieces()
        }
        guard let pieces else { return false }

        guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
            throw ToolError.processFailed("Couldn't write to the folder \(output.deletingLastPathComponent().lastPathComponent).")
        }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        for piece in pieces { try handle.write(contentsOf: piece) }
        return true
    }

    // MARK: ffmpeg

    /// Copies the audio into a new file with ffmpeg, changing tags and artwork on the way.
    private static func remux(_ url: URL, probe: MediaProbe, container: Container, to output: URL, changes: [String: String],
                              pictures: [EmbeddedPicture]?) throws {
        let kind = url.pathExtension.uppercased()
        let isWAV = url.pathExtension.lowercased() == "wav"
        if container == .textOnly || isWAV, !(pictures ?? []).isEmpty {
            throw ToolError.processFailed("ffmpeg can't store artwork in \(kind) files.")
        }
        if container == .textOnly || isWAV, pictures == nil, !probe.coverStreams.isEmpty {
            throw ToolError.processFailed("ffmpeg can't save this \(kind) file without losing its artwork, so it was left as it was.")
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tagwave-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // Ogg and Matroska store artwork in ways ffmpeg doesn't copy, so it's taken out and put back.
        var newPictures = pictures
        if newPictures == nil, container == .ogg || container == .matroska {
            newPictures = try self.pictures(in: url, probe: probe)
        }

        var inputs = ["-i", url.path]
        var maps = ["-map", "0"]
        var options: [String] = []
        if newPictures != nil {
            for stream in probe.coverStreams { maps += ["-map", "-0:\(stream.index)"] }
        }

        switch container {
        case .ogg:
            let metadata = folder.appendingPathComponent("tags.txt")
            try oggMetadata(probe: probe, changes: changes, pictures: newPictures ?? []).write(to: metadata, atomically: true, encoding: .utf8)
            inputs += ["-f", "ffmetadata", "-i", metadata.path]
            options += ["-map_metadata", "-1", "-map_metadata:s:a:0", "1:s:0"]
        case .matroska:
            for (index, picture) in (newPictures ?? []).enumerated() {
                let file = folder.appendingPathComponent("cover\(index).\(picture.fileExtension)")
                try picture.data.write(to: file)
                let stream = "-metadata:s:t:\(probe.attachmentCount + index)"
                let name = index == 0 ? "cover.\(picture.fileExtension)" : file.lastPathComponent
                options += ["-attach", file.path, stream, "mimetype=\(picture.mimeType)", stream, "filename=\(name)"]
                options += [stream, "title=\(picture.description)"]
            }
            options += metadataArguments(probe: probe, changes: changes)
        case .id3, .flac, .mp4, .textOnly:
            for (index, picture) in (newPictures ?? []).enumerated() {
                let file = folder.appendingPathComponent("cover\(index).\(picture.fileExtension)")
                try picture.data.write(to: file)
                inputs += ["-i", file.path]
                maps += ["-map", "\(index + 1):v:0"]
                options += ["-disposition:v:\(index)", "attached_pic"]
                options += ["-metadata:s:v:\(index)", "title=\(picture.description)", "-metadata:s:v:\(index)", "comment=\(picture.typeName)"]
            }
            options += metadataArguments(probe: probe, changes: changes)
        }

        switch url.pathExtension.lowercased() {
        case "mp3":
            options += ["-id3v2_version", "3"]
        case "aif", "aiff":
            options += ["-write_id3v2", "1", "-id3v2_version", "3"]
        case "m4a", "m4b", "m4v":
            // Chapters are stored twice, once as a text track that ffmpeg can't copy but does rebuild.
            maps += ["-map", "-0:d"]
        default:
            break
        }

        let copyAll = container == .ogg ? [] : ["-map_metadata", "0"]
        _ = try ProcessRunner.check(try find("ffmpeg"), ["-v", "error", "-y"] + inputs + maps + copyAll + ["-c", "copy"] + options + [output.path])

        if container == .mp4 { try restoreMP4Tags(from: url, in: output, changes: changes) }
        if container == .ogg { try OggPages.restoreEnd(of: output, from: url) }
    }

    /// Arguments that set or clear the changed fields, including under any other name the file has them.
    private static func metadataArguments(probe: MediaProbe, changes: [String: String]) -> [String] {
        var arguments: [String] = []
        for (field, value) in changes.sorted(by: { $0.key < $1.key }) {
            for key in probe.rawTags.keys.sorted() where fieldName(forTag: key) == field && key.lowercased() != field {
                arguments += ["-metadata", "\(key)="]
            }
            arguments += ["-metadata", "\(field)=\(value)"]
        }
        return arguments
    }

    /// All of an Ogg file's tags in ffmpeg's metadata file format. Artwork is a tag here too, and one that's
    /// too long to pass as an argument.
    private static func oggMetadata(probe: MediaProbe, changes: [String: String], pictures: [EmbeddedPicture]) throws -> String {
        guard pictures.count <= 1 else {
            throw ToolError.processFailed("This file has \(pictures.count) pictures, and ffmpeg can only keep one in an Ogg file, so it was left as it was.")
        }
        func escape(_ text: String) -> String {
            var result = ""
            for character in text {
                if "=;#\\\n".contains(character) { result.append("\\") }
                result.append(character)
            }
            return result
        }
        var lines = [";FFMETADATA1", "[STREAM]"]
        for (key, value) in probe.rawTags.sorted(by: { $0.key < $1.key }) where changes[fieldName(forTag: key)] == nil {
            lines.append("\(escape(key))=\(escape(value))")
        }
        for (field, value) in changes.sorted(by: { $0.key < $1.key }) where !value.isEmpty {
            lines.append("\(escape(field))=\(escape(value))")
        }
        for picture in pictures {
            lines.append("METADATA_BLOCK_PICTURE=\(escape(picture.flacBlock.base64EncodedString()))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func restoreMP4Tags(from original: URL, in output: URL, changes: [String: String]) throws {
        let originalFile = try Data(contentsOf: original, options: .mappedIfSafe)
        let end = MP4Tags.patchedEnd(of: try Data(contentsOf: output, options: .mappedIfSafe), original: originalFile, changes: changes)
        guard let end else {
            throw ToolError.processFailed("The tags in \(original.lastPathComponent) are stored in a way that can't be changed safely, so it was left as it was.")
        }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(end.offset))
        try handle.write(contentsOf: end.data)
    }

    // MARK: Converting

    /// Tags that describe the original file rather than the music.
    private static let containerTags: Set<String> = [
        "encoder", "major_brand", "minor_version", "compatible_brands", "creation_time", "itunsmpb", "itunnorm"
    ]

    /// Converts a file next to the original, with its tags (unsaved changes included) and artwork.
    static func convert(_ item: AudioItem, to format: AudioConversionFormat) throws -> URL {
        let probe = try MediaProbe(item.url)
        let output = try reserveConversionOutput(for: item.url, format: format)
        do {
            var arguments = ["-v", "error", "-y", "-i", item.url.path, "-map", "0:a:0", "-map_metadata", "-1"]
            arguments += codecArguments(for: format, bitDepth: probe.bitDepth)
            _ = try ProcessRunner.check(try find("ffmpeg"), arguments + [output.path])

            var converted = read(output)
            for (field, value) in item.tags where !containerTags.contains(field) { converted.tags[field] = value }
            try save(converted)
            // The conversion is still good without artwork, so artwork that can't be read doesn't stop it.
            if !probe.coverStreams.isEmpty, !probe.hasVideo, let found = try? pictures(in: item.url, probe: probe) {
                try setPictures(Container(output) == .ogg ? Array(found.prefix(1)) : found, on: output)
            }
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private static func codecArguments(for format: AudioConversionFormat, bitDepth: Int) -> [String] {
        switch format {
        case .wav where bitDepth > 16: return ["-codec:a", "pcm_s24le"]
        case .aiff where bitDepth > 16: return ["-codec:a", "pcm_s24be"]
        case .ogg where !hasEncoder("libvorbis"):
            // Homebrew's ffmpeg comes without libvorbis. The built-in encoder needs a higher setting for similar quality.
            return ["-codec:a", "vorbis", "-strict", "experimental", "-ac", "2", "-q:a", "8"]
        default: return format.ffmpegCodecArguments
        }
    }

    private static func hasEncoder(_ name: String) -> Bool {
        guard let ffmpeg = try? find("ffmpeg"),
              let help = try? ProcessRunner.run(ffmpeg, ["-v", "quiet", "-h", "encoder=\(name)"]) else { return false }
        return String(decoding: help.stdout, as: UTF8.self).contains("Encoder \(name)")
    }

    /// Picks a free name next to the original and creates an empty file there, so that converting "Song.wav" and
    /// "Song.flac" at the same time can't pick the same one.
    static func reserveConversionOutput(for url: URL, format: AudioConversionFormat) throws -> URL {
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        var attempt = url.pathExtension.lowercased() == format.fileExtension ? 1 : 0
        while true {
            let suffix = attempt == 0 ? "" : attempt == 1 ? " (converted)" : " (converted \(attempt))"
            let candidate = folder.appendingPathComponent("\(stem)\(suffix).\(format.fileExtension)")
            // O_EXCL makes this fail when the file exists.
            let descriptor = open(candidate.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if descriptor >= 0 {
                close(descriptor)
                return candidate
            }
            guard errno == EEXIST else {
                throw ToolError.processFailed("Couldn't create \(candidate.lastPathComponent): \(String(cString: strerror(errno)))")
            }
            attempt += 1
        }
    }
}
