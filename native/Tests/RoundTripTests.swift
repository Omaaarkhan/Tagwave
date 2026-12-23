import CoreGraphics
import Foundation

/// Writes tags and artwork with the real ffmpeg and reads them back, for every format Tagwave edits.
/// Test audio is generated on the fly. Skipped when ffmpeg isn't installed.
private struct RoundTripFormat {
    var fileExtension: String
    var codec: [String]
    var keepsArtwork = true
}

private let roundTripFormats = [
    RoundTripFormat(fileExtension: "mp3", codec: ["-c:a", "libmp3lame"]),
    RoundTripFormat(fileExtension: "m4a", codec: ["-c:a", "aac"]),
    RoundTripFormat(fileExtension: "flac", codec: ["-c:a", "flac"]),
    RoundTripFormat(fileExtension: "ogg", codec: ["-c:a", "vorbis", "-strict", "experimental", "-ac", "2"]),
    RoundTripFormat(fileExtension: "opus", codec: ["-c:a", "libopus"]),
    RoundTripFormat(fileExtension: "aiff", codec: ["-c:a", "pcm_s16be"]),
    RoundTripFormat(fileExtension: "wav", codec: ["-c:a", "pcm_s16le"]),
    RoundTripFormat(fileExtension: "mka", codec: ["-c:a", "flac"]),
    RoundTripFormat(fileExtension: "wv", codec: ["-c:a", "wavpack"], keepsArtwork: false),
    RoundTripFormat(fileExtension: "wma", codec: ["-c:a", "wmav2"], keepsArtwork: false)
]

private let editedTags = [
    "title": "New Title", "artist": "New Artist", "album": "New Album", "album_artist": "New Album Artist",
    "date": "2024", "genre": "Jazz", "track": "3/12", "disc": "1/2", "composer": "New Composer", "comment": "New comment",
    "bpm": "128", "grouping": "New Grouping", "copyright": "New Copyright", "publisher": "New Label", "encoded_by": "New Encoder"
]

func runRoundTripTests() {
    guard let ffmpeg = try? MediaTools.find("ffmpeg"), (try? MediaTools.find("ffprobe")) != nil else {
        print("ffmpeg isn't installed: skipped the round-trip tests")
        return
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tagwave-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let front = makeImage(700, in: folder, ffmpeg: ffmpeg)
    let back = makeImage(300, in: folder, ffmpeg: ffmpeg)

    let log = RoundTripLog()
    let checks: [() throws -> Void] = [
        { try checkUntouchedID3Frames(ffmpeg: ffmpeg, folder: folder, front: front, log: log) },
        { try checkUntouchedChunks(ffmpeg: ffmpeg, folder: folder, log: log) },
        { try checkUntouchedMP4Atoms(ffmpeg: ffmpeg, folder: folder, log: log) },
        { try checkChapters(ffmpeg: ffmpeg, folder: folder, front: front, log: log) },
        { try checkConversions(ffmpeg: ffmpeg, folder: folder, front: front, log: log) },
        { try checkAwkwardFiles(ffmpeg: ffmpeg, folder: folder, log: log) }
    ]
    DispatchQueue.concurrentPerform(iterations: roundTripFormats.count + checks.count) { index in
        do {
            if index < roundTripFormats.count {
                try checkRoundTrip(roundTripFormats[index], ffmpeg: ffmpeg, folder: folder, front: front, back: back, log: log)
            } else {
                try checks[index - roundTripFormats.count]()
            }
        } catch {
            log.add("round trip \(index)", false, error.localizedDescription)
        }
    }
    for (label, passed, detail) in log.entries {
        expectTrue(passed, detail.isEmpty ? label : "\(label): \(detail)")
    }
}

private func makeImage(_ side: Int, in folder: URL, ffmpeg: String) -> Data {
    let file = folder.appendingPathComponent("image\(side).jpg")
    _ = try? ProcessRunner.check(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=\(side)x\(side)", "-frames:v", "1", file.path])
    return (try? Data(contentsOf: file)) ?? Data()
}

private func makeAudio(_ name: String, in folder: URL, ffmpeg: String, _ arguments: [String]) throws -> URL {
    let file = folder.appendingPathComponent(name)
    _ = try ProcessRunner.check(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=duration=1"] + arguments + [file.path])
    return file
}

/// A checksum of the decoded audio, which no tag change may alter.
private func audioChecksum(_ file: URL, ffmpeg: String) throws -> String {
    let output = try ProcessRunner.check(ffmpeg, ["-v", "error", "-i", file.path, "-map", "0:a", "-f", "md5", "-"])
    return String(decoding: output, as: UTF8.self)
}

private func edit(_ file: URL, _ changes: [String: String]) throws {
    var item = MediaTools.read(file)
    for (field, value) in changes { item.tags[field] = value }
    try MediaTools.save(item)
}

/// Collects results from formats tested in parallel.
private final class RoundTripLog: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var entries: [(String, Bool, String)] = []

    func add(_ label: String, _ passed: Bool, _ detail: String = "") {
        lock.withLock { entries.append((label, passed, detail)) }
    }
}

private func checkRoundTrip(_ format: RoundTripFormat, ffmpeg: String, folder: URL, front: Data, back: Data, log: RoundTripLog) throws {
    let name = format.fileExtension
    let file = try makeAudio("track.\(name)", in: folder, ffmpeg: ffmpeg,
                             ["-metadata", "title=Old Title", "-metadata", "comment=Old comment"] + format.codec)
    let checksum = try audioChecksum(file, ffmpeg: ffmpeg)

    // Every field saves and reads back.
    var item = MediaTools.read(file)
    log.add("\(name) reads", !item.hasError && item.tags["title"] == "Old Title", item.error)
    item.tags.merge(editedTags) { _, new in new }
    item.tags["mood"] = "Calm"
    let dropped = try MediaTools.save(item)
    log.add("\(name) stores every field", dropped.isEmpty, "dropped \(dropped)")
    var saved = MediaTools.read(file)
    for (field, value) in editedTags {
        log.add("\(name) saves \(field)", saved.tags[field] == value, "got \"\(saved.tags[field] ?? "")\"")
    }
    log.add("\(name) saves a custom field", saved.tags["mood"] == "Calm", "got \"\(saved.tags["mood"] ?? "")\"")

    // Clearing and removing fields sticks, and so do characters that need escaping or Unicode.
    let awkwardTitle = "Nåw = \"50%\"; #1 \\ 東京"
    saved.tags["comment"] = ""
    saved.tags["bpm"] = "90"
    saved.tags["title"] = awkwardTitle
    saved.tags.removeValue(forKey: "mood")
    try MediaTools.save(saved)
    let cleared = MediaTools.read(file)
    log.add("\(name) clears comment", (cleared.tags["comment"] ?? "").isEmpty, "got \"\(cleared.tags["comment"] ?? "")\"")
    log.add("\(name) changes bpm", cleared.tags["bpm"] == "90", "got \"\(cleared.tags["bpm"] ?? "")\"")
    log.add("\(name) removes a custom field", (cleared.tags["mood"] ?? "").isEmpty)
    log.add("\(name) saves unusual characters", cleared.tags["title"] == awkwardTitle, "got \"\(cleared.tags["title"] ?? "")\"")
    log.add("\(name) keeps unchanged fields", cleared.tags["album"] == "New Album")
    log.add("\(name) keeps the audio", try audioChecksum(file, ffmpeg: ffmpeg) == checksum)

    guard format.keepsArtwork else {
        let refused = (try? MediaTools.setPictures([EmbeddedPicture(data: front)], on: file)) == nil
        log.add("\(name) refuses artwork and keeps the file", refused && MediaTools.read(file).tags["album"] == "New Album")
        return
    }
    try MediaTools.setPictures([EmbeddedPicture(data: front)], on: file)
    var covered = MediaTools.read(file)
    log.add("\(name) embeds artwork", covered.hasCover && covered.coverPixels == 700)
    log.add("\(name) keeps tags with artwork", covered.tags["album"] == "New Album" && covered.tags["bpm"] == "90",
            "album \"\(covered.tags["album"] ?? "")\", bpm \"\(covered.tags["bpm"] ?? "")\"")
    log.add("\(name) stores the artwork unchanged", try MediaTools.coverData(from: file) == front)
    covered.tags["title"] = "Third Title"
    try MediaTools.save(covered)
    let after = MediaTools.read(file)
    log.add("\(name) keeps artwork when saving tags", after.hasCover && after.coverPixels == 700 && after.tags["title"] == "Third Title")

    // Several pictures survive a save, with their types. ffmpeg can't do this for Ogg.
    if !["ogg", "opus"].contains(name) {
        let both = [EmbeddedPicture(data: front, type: 3, description: "Front"), EmbeddedPicture(data: back, type: 4, description: "Back")]
        try MediaTools.setPictures(both, on: file)
        try edit(file, ["genre": "Blues"])
        let found = try MediaTools.pictures(in: file)
        log.add("\(name) keeps every picture", found.map(\.data) == [front, back], "found \(found.count)")
        if !["m4a", "mka"].contains(name) {
            log.add("\(name) keeps picture types", found.map(\.type) == [3, 4] && found.map(\.description) == ["Front", "Back"])
        }
    }
    try MediaTools.setPictures([], on: file)
    let bare = MediaTools.read(file)
    log.add("\(name) removes artwork", !bare.hasCover)
    log.add("\(name) keeps tags without artwork", bare.tags["title"] == "Third Title" && bare.tags["bpm"] == "90")
    log.add("\(name) keeps the audio after artwork changes", try audioChecksum(file, ffmpeg: ffmpeg) == checksum)
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".tagwave") && $0.hasSuffix(name) }
    log.add("\(name) leaves no temporary files", leftovers.isEmpty)
}

/// Ratings, cue points and identifiers written by other apps survive a save and an artwork change.
private func checkUntouchedID3Frames(ffmpeg: String, folder: URL, front: Data, log: RoundTripLog) throws {
    // ID3v1 is the last 128 bytes: a title, artist, album, year and comment at fixed widths, then the genre.
    let file = try makeAudio("version1.mp3", in: folder, ffmpeg: ffmpeg, ["-c:a", "libmp3lame", "-id3v2_version", "0", "-write_id3v1", "0"])
    let title = Data("Version one".utf8)
    let versionOne = Data("TAG".utf8) + title + Data(count: 124 - title.count) + Data([255])
    try (try Data(contentsOf: file) + versionOne).write(to: file)
    log.add("mp3 starts with an ID3v1 tag only", MediaTools.read(file).tags["title"] == "Version one")
    try edit(file, ["artist": "Someone"])
    let upgraded = MediaTools.read(file)
    log.add("mp3 keeps ID3v1 fields", upgraded.tags["title"] == "Version one" && upgraded.tags["artist"] == "Someone")

    func frame(_ id: String, _ body: Data) -> Data {
        Data(id.utf8) + withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + Data(count: 2) + body
    }
    let foreign = [
        frame("POPM", Data("Windows Media Player 9 Series".utf8) + Data([0, 255])),
        frame("GEOB", Data([0]) + Data("application/octet-stream\0\0Serato Markers2\0".utf8) + Data([1, 2, 3, 0, 255])),
        frame("UFID", Data("http://musicbrainz.org\0abc".utf8)),
        frame("WXXX", Data([0, 0]) + Data("https://example.com".utf8))
    ]
    let source = try makeAudio("bare.mp3", in: folder, ffmpeg: ffmpeg, ["-c:a", "libmp3lame", "-id3v2_version", "0", "-write_id3v1", "0"])
    let audio = try Data(contentsOf: source)
    var body = frame("TIT2", Data([0]) + Data("Rated".utf8))
    for part in foreign { body += part }
    // Every byte is below 128, so the size needs only its last two digits.
    let size = Data([0, 0, UInt8(body.count >> 7), UInt8(body.count & 0x7F)])
    let rated = folder.appendingPathComponent("rated2.mp3")
    try (Data("ID3".utf8) + Data([3, 0, 0]) + size + body + audio).write(to: rated)
    try edit(rated, ["title": "Renamed", "comment": "Hello", "bpm": "128", "lyrics": "La la"])
    try MediaTools.setPictures([EmbeddedPicture(data: front)], on: rated)
    let result = try Data(contentsOf: rated)
    for part in foreign {
        log.add("mp3 keeps \(String(decoding: part.prefix(4), as: UTF8.self))", result.range(of: part) != nil)
    }
    for id in ["COMM", "TBPM", "USLT"] {
        log.add("mp3 writes a real \(id) frame", result.range(of: Data(id.utf8)) != nil && result.range(of: Data("TXXX".utf8)) == nil)
    }
    log.add("mp3 keeps every audio byte", result.suffix(audio.count) == audio)
    log.add("mp3 reads its lyrics back", MediaTools.read(rated).tags.contains { $0.key.hasPrefix("lyrics") && $0.value == "La la" })
}

/// Cue points and other chunks in a WAV survive a save.
private func checkUntouchedChunks(ffmpeg: String, folder: URL, log: RoundTripLog) throws {
    let file = try makeAudio("cues.wav", in: folder, ffmpeg: ffmpeg, ["-c:a", "pcm_s16le", "-metadata", "artist=Info Artist"])
    var data = try Data(contentsOf: file)
    let cue = Data("cue ".utf8) + Data([4, 0, 0, 0]) + Data([0, 0, 0, 0])
    data += cue
    data.replaceSubrange(4..<8, with: withUnsafeBytes(of: UInt32(data.count - 8).littleEndian) { Data($0) })
    try data.write(to: file)
    try edit(file, ["title": "Cued"])
    let result = try Data(contentsOf: file)
    let item = MediaTools.read(file)
    log.add("wav keeps cue points", result.range(of: cue) != nil)
    log.add("wav keeps INFO fields", item.tags["artist"] == "Info Artist" && item.tags["title"] == "Cued")
    log.add("wav updates its INFO list", result.range(of: Data("INAM".utf8)) != nil)
}

/// Tags ffmpeg can't write survive a save of an M4A, however often it's saved.
private func checkUntouchedMP4Atoms(ffmpeg: String, folder: URL, log: RoundTripLog) throws {
    let file = try makeAudio("itunes.m4a", in: folder, ffmpeg: ffmpeg, ["-c:a", "aac", "-metadata", "title=First", "-metadata", "description=Notes"])
    try edit(file, ["bpm": "133", "MusicBrainz Album Id": "abc-123", "sort_name": "Sorted", "comment": "Said"])
    try edit(file, ["title": "Second"])
    try edit(file, ["title": "Third"])
    let item = MediaTools.read(file)
    log.add("m4a keeps the BPM", item.tags["bpm"] == "133")
    log.add("m4a keeps custom fields", item.tags["musicbrainz_album_id"] == "abc-123", "\(item.tags)")
    log.add("m4a keeps sort names", item.tags["sort_name"] == "Sorted")
    log.add("m4a keeps description and comment apart", item.tags["description"] == "Notes" && item.tags["comment"] == "Said")
}

/// Audiobooks with chapters can be saved.
private func checkChapters(ffmpeg: String, folder: URL, front: Data, log: RoundTripLog) throws {
    let chapters = folder.appendingPathComponent("chapters.txt")
    try ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=500\ntitle=One\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=500\nEND=1000\ntitle=Two\n"
        .write(to: chapters, atomically: true, encoding: .utf8)
    for kind in ["m4b", "m4v"] {
        let file = try makeAudio("book.\(kind)", in: folder, ffmpeg: ffmpeg, ["-i", chapters.path, "-map", "0:a", "-map_chapters", "1", "-c:a", "aac"])
        try edit(file, ["title": "Book"])
        try MediaTools.setPictures([EmbeddedPicture(data: front)], on: file)
        let output = try ProcessRunner.check(try MediaTools.find("ffprobe"), ["-v", "error", "-show_chapters", "-print_format", "json", file.path])
        let json = try JSONSerialization.jsonObject(with: output) as? [String: Any]
        let item = MediaTools.read(file)
        log.add("\(kind) keeps chapters", (json?["chapters"] as? [Any])?.count == 2)
        log.add("\(kind) saves with chapters", item.tags["title"] == "Book" && item.hasCover)
        // M4A-style files don't record a picture type.
        log.add("\(kind) cover counts as the front cover", try MediaTools.pictures(in: file).map(\.type) == [3])
    }
}

/// Converted files keep tags, unsaved edits and artwork, and never share an output file.
private func checkConversions(ffmpeg: String, folder: URL, front: Data, log: RoundTripLog) throws {
    let source = try makeAudio("convert.opus", in: folder, ffmpeg: ffmpeg, ["-c:a", "libopus", "-metadata", "title=On disk", "-metadata", "artist=Someone"])
    try MediaTools.setPictures([EmbeddedPicture(data: front)], on: source)
    var item = MediaTools.read(source)
    item.tags["title"] = "Not saved yet"
    let edited = item
    DispatchQueue.concurrentPerform(iterations: AudioConversionFormat.allCases.count) { index in
        let format = AudioConversionFormat.allCases[index]
        do {
            let converted = MediaTools.read(try MediaTools.convert(edited, to: format))
            log.add("conversion to \(format.rawValue) keeps tags", converted.tags["title"] == "Not saved yet" && converted.tags["artist"] == "Someone")
            log.add("conversion to \(format.rawValue) keeps artwork", converted.coverPixels == 700)
        } catch {
            log.add("conversion to \(format.rawValue)", false, error.localizedDescription)
        }
    }

    let deep = try makeAudio("deep.flac", in: folder, ffmpeg: ffmpeg, ["-c:a", "flac", "-sample_fmt", "s32", "-bits_per_raw_sample", "24"])
    let wav = try MediaTools.convert(MediaTools.read(deep), to: .wav)
    log.add("conversion keeps 24-bit audio", MediaTools.read(wav).technical["codec"] == "pcm_s24le")

    var reserved: Set<URL> = []
    for name in ["Same.wav", "Same.flac", "Same.aiff"] {
        reserved.insert(try MediaTools.reserveConversionOutput(for: folder.appendingPathComponent(name), format: .mp3))
    }
    log.add("same-named conversions get their own files", reserved.count == 3)
}

/// Long names, links, folders that look like files, and files that aren't audio.
private func checkAwkwardFiles(ffmpeg: String, folder: URL, log: RoundTripLog) throws {
    let music = folder.appendingPathComponent("scan")
    let package = music.appendingPathComponent("Game.app/Contents")
    let decoy = music.appendingPathComponent("folder.wav")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: decoy, withIntermediateDirectories: true)
    let real = try makeAudio("scan/\(String(repeating: "n", count: 250)).mp3", in: folder, ffmpeg: ffmpeg, ["-c:a", "libmp3lame"])
    try FileManager.default.copyItem(at: real, to: package.appendingPathComponent("sound.mp3"))
    try FileManager.default.createSymbolicLink(at: music.appendingPathComponent("link.mp3"), withDestinationURL: real)
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("scan-link"), withDestinationURL: music)

    let found = scanAudioFiles(urls: [folder.appendingPathComponent("scan-link")], recursive: true)
    log.add("scan follows links and skips packages", found.map(\.lastPathComponent) == [real.lastPathComponent], "\(found.map(\.lastPathComponent))")
    try edit(real, ["title": "Long name"])
    log.add("files with long names save", MediaTools.read(real).tags["title"] == "Long name")

    let broken = folder.appendingPathComponent("broken.mp3")
    try Data("not audio".utf8).write(to: broken)
    let unreadable = MediaTools.read(broken)
    log.add("unreadable files say why", unreadable.hasError && !unreadable.error.contains("{"), unreadable.error)

    let readOnly = AudioItem(url: folder.appendingPathComponent("a.dsf"), tags: ["title": ""], technical: [:], hasCover: false)
    var changed = readOnly
    changed.tags["title"] = "New"
    do {
        try MediaTools.save(changed)
        log.add("dsf is refused", false)
    } catch {
        log.add("dsf is refused clearly", error.localizedDescription.contains("can't write"), error.localizedDescription)
    }
}
