import Foundation

/// An ID3v2 tag, edited frame by frame so that everything it isn't asked to change stays byte for byte the same.
///
/// ffmpeg only understands some frames. Rewriting an MP3 with it drops ratings (POPM), Serato and Traktor data (GEOB,
/// PRIV), MusicBrainz identifiers (UFID) and links, and turns comments and lyrics into frames other players ignore.
struct ID3Tag {
    struct Frame {
        var id: String
        var flags = Data(count: 2)
        var body: Data
    }

    private(set) var version = 3
    private(set) var frames: [Frame] = []

    var isEmpty: Bool { frames.isEmpty }

    /// Our field names and the frame each one lives in.
    private static let frameIDs: [String: String] = [
        "title": "TIT2", "artist": "TPE1", "album": "TALB", "album_artist": "TPE2", "genre": "TCON",
        "track": "TRCK", "disc": "TPOS", "composer": "TCOM", "bpm": "TBPM", "grouping": "TIT1",
        "copyright": "TCOP", "publisher": "TPUB", "encoded_by": "TENC", "encoder": "TSSE", "compilation": "TCMP",
        "performer": "TPE3", "language": "TLAN", "album_sort": "TSOA", "artist_sort": "TSOP", "title_sort": "TSOT"
    ]
    private static let knownFrameIDs = Set(frameIDs.values)
    private static let dateFrames: Set<String> = ["TYER", "TDAT", "TIME", "TRDA", "TDRC", "TDRL"]

    // MARK: Parsing

    init() {}

    /// Reads the tag at the start of `data`. Returns nil for the rare kinds this can't edit safely (ID3v2.2,
    /// extended headers, or a damaged tag), so the caller can fall back to ffmpeg.
    /// `length` is the number of bytes the tag takes up, or 0 when there's no tag.
    init?(at data: Data, length: inout Int) {
        length = 0
        let header = [UInt8](data.prefix(10))
        guard header.count == 10, header.starts(with: Array("ID3".utf8)) else { return }

        let unsynchronised = header[5] & 0x80 != 0
        let hasExtendedHeader = header[5] & 0x40 != 0
        let hasFooter = header[5] & 0x10 != 0
        version = Int(header[3])
        guard version == 3 || version == 4, !hasExtendedHeader, !hasFooter else { return nil }
        // Version 4 marks this on each frame instead, which would have to be undone one by one.
        guard !unsynchronised || version == 3 else { return nil }

        let end = 10 + Self.integer(header[6...9], bitsPerByte: 7)
        guard end <= data.count else { return nil }
        var body = [UInt8](data.prefix(end).dropFirst(10))
        if unsynchronised { body = Self.undoingUnsynchronisation(body) }

        var position = 0
        while position + 10 <= body.count, body[position] != 0 {
            let idBytes = body[position..<(position + 4)]
            let isValidID = idBytes.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) }
            let size = Self.integer(body[(position + 4)..<(position + 8)], bitsPerByte: version == 4 ? 7 : 8)
            let bodyStart = position + 10
            guard isValidID, bodyStart + size <= body.count else { return nil }
            frames.append(Frame(id: String(decoding: idBytes, as: UTF8.self),
                                flags: Data(body[(position + 8)..<bodyStart]),
                                body: Data(body[bodyStart..<(bodyStart + size)])))
            position = bodyStart + size
        }
        length = end
    }

    private static func undoingUnsynchronisation(_ bytes: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var previous: UInt8 = 0
        for byte in bytes {
            let isStuffing = previous == 0xFF && byte == 0
            if !isStuffing { result.append(byte) }
            previous = byte
        }
        return result
    }

    // MARK: Text fields

    /// Sets a field, or removes it when the value is empty.
    mutating func set(_ field: String, to value: String) {
        let position = frames.firstIndex { holds(field, $0) }
        let oldID = position.map { frames[$0].id }
        frames = frames.filter { !holds(field, $0) }
        guard !value.isEmpty else { return }
        frames.insert(contentsOf: newFrames(field, value, replacing: oldID), at: min(position ?? frames.count, frames.count))
    }

    /// True when a frame stores `field`, going by the names ffprobe reports for it.
    private func holds(_ field: String, _ frame: Frame) -> Bool {
        if field == "date", Self.dateFrames.contains(frame.id) { return true }
        switch frame.id {
        case "TXXX":
            let name = Self.leadingText(frame.body.dropFirst(), encoding: frame.body.first ?? 0)
            // ffmpeg writes some fields as TXXX frames named after the frame they belong in.
            return fieldName(forTag: name) == field || name == Self.frameIDs[field]
                || (name == "USLT" && field.hasPrefix("lyrics"))
        case "COMM":
            let name = Self.leadingText(frame.body.dropFirst(4), encoding: frame.body.first ?? 0)
            return name.isEmpty ? field == "comment" : fieldName(forTag: name) == field
        case "USLT":
            return field.hasPrefix("lyrics")
        default:
            if Self.knownFrameIDs.contains(frame.id) { return Self.frameIDs[field] == frame.id }
            return frame.id.lowercased() == field
        }
    }

    private func newFrames(_ field: String, _ value: String, replacing oldID: String?) -> [Frame] {
        if field == "comment" || field.hasPrefix("lyrics") {
            let id = field == "comment" ? "COMM" : "USLT"
            return [Frame(id: id, body: textBody(named: "", value: value, language: "eng"))]
        }
        if field == "date", version == 3 {
            return dateFrames(value)
        }
        if field == "date" {
            return [Frame(id: "TDRC", body: textBody(value))]
        }
        if let id = Self.frameIDs[field] {
            return [Frame(id: id, body: textBody(value))]
        }
        // A frame we have no name of our own for, such as TOPE.
        if let oldID, oldID.hasPrefix("T"), oldID != "TXXX" {
            return [Frame(id: oldID, body: textBody(value))]
        }
        return [Frame(id: "TXXX", body: textBody(named: field, value: value))]
    }

    /// ID3v2.3 splits a date into a year frame and a day-and-month frame.
    private func dateFrames(_ value: String) -> [Frame] {
        let parts = value.split(separator: "-").map(String.init)
        let isFullDate = parts.count == 3 && parts[0].count == 4 && parts[1].count == 2 && parts[2].count == 2
        guard isFullDate else {
            let startsWithYear = value.prefix(4).count == 4 && value.prefix(4).allSatisfy(\.isNumber)
            return [Frame(id: "TYER", body: textBody(startsWithYear ? String(value.prefix(4)) : value))]
        }
        return [Frame(id: "TYER", body: textBody(parts[0])), Frame(id: "TDAT", body: textBody(parts[2] + parts[1]))]
    }

    // MARK: Pictures

    /// The first picture is kept where it was in the tag, since players that show only one use the first.
    mutating func setPictures(_ pictures: [EmbeddedPicture]) {
        let position = frames.firstIndex { $0.id == "APIC" } ?? frames.count
        frames.removeAll { $0.id == "APIC" }
        var added: [Frame] = []
        for picture in pictures {
            let (encoding, encoded, terminator) = Self.encode(picture.description, like: picture.description)
            let body = Data([encoding]) + Data(picture.mimeType.utf8) + Data([0, UInt8(clamping: picture.type)])
                + encoded + terminator + picture.data
            added.append(Frame(id: "APIC", body: body))
        }
        frames.insert(contentsOf: added, at: min(position, frames.count))
    }

    // MARK: Writing

    /// The whole tag, with some padding so other editors can make small changes in place.
    func encoded(padding: Int = 1024) -> Data {
        guard !frames.isEmpty else { return Data() }
        var body = Data()
        for frame in frames {
            body += Data(frame.id.utf8)
            body += Self.bytes(frame.body.count, bitsPerByte: version == 4 ? 7 : 8)
            body += frame.flags
            body += frame.body
        }
        body += Data(count: padding)
        return Data("ID3".utf8) + Data([UInt8(version), 0, 0]) + Self.bytes(body.count, bitsPerByte: 7) + body
    }

    private func textBody(_ value: String) -> Data {
        let (encoding, encoded, _) = Self.encode(value, like: value)
        return Data([encoding]) + encoded
    }

    private func textBody(named name: String, value: String, language: String = "") -> Data {
        let (encoding, encodedName, terminator) = Self.encode(name, like: name + value)
        let (_, encodedValue, _) = Self.encode(value, like: name + value)
        return Data([encoding]) + Data(language.utf8) + encodedName + terminator + encodedValue
    }

    /// Plain ASCII is stored as one byte per character. Anything else uses UTF-16, the only Unicode version 3 allows.
    /// `sample` is all the text in the frame, because one encoding applies to the whole frame.
    private static func encode(_ text: String, like sample: String) -> (encoding: UInt8, text: Data, terminator: Data) {
        if sample.allSatisfy(\.isASCII) {
            return (0, Data(text.utf8), Data(count: 1))
        }
        return (1, Data([0xFF, 0xFE]) + (text.data(using: .utf16LittleEndian) ?? Data()), Data(count: 2))
    }

    /// The null-terminated text at the start of `data`.
    private static func leadingText(_ data: Data, encoding: UInt8) -> String {
        let bytes = [UInt8](data)
        if encoding == 0 || encoding == 3 {
            return String(data: Data(bytes.prefix { $0 != 0 }), encoding: encoding == 0 ? .isoLatin1 : .utf8) ?? ""
        }
        var end = 0
        while end + 1 < bytes.count, bytes[end] != 0 || bytes[end + 1] != 0 { end += 2 }
        return String(data: Data(bytes.prefix(end)), encoding: encoding == 1 ? .utf16 : .utf16BigEndian) ?? ""
    }

    private static func integer(_ bytes: some Sequence<UInt8>, bitsPerByte: Int) -> Int {
        var value = 0
        for byte in bytes { value = value << bitsPerByte | Int(byte) }
        return value
    }

    private static func bytes(_ value: Int, bitsPerByte: Int) -> Data {
        var result = Data()
        for index in [3, 2, 1, 0] {
            result.append(UInt8(value >> (index * bitsPerByte) & (bitsPerByte == 7 ? 0x7F : 0xFF)))
        }
        return result
    }
}
