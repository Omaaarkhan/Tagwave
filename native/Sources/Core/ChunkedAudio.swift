import Foundation

/// The chunk list that WAV (RIFF) and AIFF (FORM) files are made of. Tags are one or two chunks among many, so
/// editing those alone keeps the cue points, loops and broadcast data that ffmpeg would drop.
struct ChunkedAudio {
    private struct Chunk {
        var id: String
        var body: Data
    }

    private let isWAV: Bool
    private let formType: Data
    private var chunks: [Chunk] = []
    /// Bytes after the end of the chunk list, kept as they are.
    private let trailer: Data

    /// WAV's own text fields, in the INFO list. Windows and many simple players read only these.
    private static let infoIDs: [String: String] = [
        "title": "INAM", "artist": "IART", "album": "IPRD", "date": "ICRD", "genre": "IGNR",
        "track": "IPRT", "comment": "ICMT", "copyright": "ICOP", "encoded_by": "ITCH"
    ]
    /// AIFF's own text chunks. They're removed when their field changes, because the ID3 chunk takes over.
    private static let aiffTextIDs: [String: String] = ["title": "NAME", "comment": "ANNO", "copyright": "(c) "]

    // MARK: Parsing

    /// Returns nil when this isn't a complete WAV or AIFF file. RF64 (over 4 GB) isn't handled either.
    init?(_ file: Data) {
        guard file.count >= 12 else { return nil }
        let container = Self.text(file, at: 0)
        formType = file[8..<12]
        switch (container, Self.text(file, at: 8)) {
        case ("RIFF", "WAVE"): isWAV = true
        case ("FORM", "AIFF"), ("FORM", "AIFC"): isWAV = false
        default: return nil
        }
        let end = 8 + Self.integer(file, at: 4, littleEndian: isWAV)
        guard end >= 12, end <= file.count else { return nil }
        guard let parsed = Self.chunks(in: file, from: 12, to: end, littleEndian: isWAV) else { return nil }
        chunks = parsed
        trailer = file[end...]
    }

    private static func chunks(in file: Data, from start: Int, to end: Int, littleEndian: Bool) -> [Chunk]? {
        var result: [Chunk] = []
        var position = start
        while position + 8 <= end {
            let size = integer(file, at: position + 4, littleEndian: littleEndian)
            let bodyStart = position + 8
            guard bodyStart + size <= end else { return nil }
            result.append(Chunk(id: text(file, at: position), body: file[bodyStart..<(bodyStart + size)]))
            // Chunks start on even offsets.
            position = bodyStart + size + size % 2
        }
        return result
    }

    // MARK: Editing

    private static func isID3(_ chunk: Chunk) -> Bool { chunk.id.uppercased() == "ID3 " }

    /// The file's ID3 tag, empty when it has none. Returns nil when it has one that can't be edited.
    func id3Tag() -> ID3Tag? {
        guard let chunk = chunks.first(where: Self.isID3) else { return ID3Tag() }
        var length = 0
        return ID3Tag(at: Data(chunk.body), length: &length)
    }

    mutating func setID3Tag(_ tag: ID3Tag) {
        let encoded = tag.encoded()
        let position = chunks.firstIndex(where: Self.isID3) ?? chunks.count
        chunks.removeAll(where: Self.isID3)
        guard !encoded.isEmpty else { return }
        chunks.insert(Chunk(id: isWAV ? "id3 " : "ID3 ", body: encoded), at: min(position, chunks.count))
    }

    /// Brings the container's own text fields in line with changes made to the ID3 tag.
    mutating func updateNativeText(_ changes: [String: String]) {
        if isWAV {
            updateInfoList(changes)
        } else {
            for field in changes.keys {
                chunks.removeAll { $0.id == Self.aiffTextIDs[field] }
            }
        }
    }

    private mutating func updateInfoList(_ changes: [String: String]) {
        let position = chunks.firstIndex { $0.id == "LIST" && $0.body.prefix(4) == Data("INFO".utf8) }
        var entries: [Chunk] = []
        if let position {
            let body = Data(chunks[position].body)
            entries = Self.chunks(in: body, from: 4, to: body.count, littleEndian: true) ?? []
        }
        for (field, value) in changes.sorted(by: { $0.key < $1.key }) {
            guard let id = Self.infoIDs[field] else { continue }
            entries.removeAll { $0.id == id || (field == "track" && $0.id == "ITRK") }
            if !value.isEmpty { entries.append(Chunk(id: id, body: Data(value.utf8) + Data(count: 1))) }
        }
        var list = Data("INFO".utf8)
        for entry in entries { list += header(entry) + entry.body + Data(count: entry.body.count % 2) }
        if let position {
            chunks[position].body = list
        } else if !entries.isEmpty {
            chunks.append(Chunk(id: "LIST", body: list))
        }
    }

    // MARK: Writing

    private func header(_ chunk: Chunk) -> Data {
        (chunk.id.data(using: .isoLatin1) ?? Data()) + Self.bytes(chunk.body.count, littleEndian: isWAV)
    }

    /// The new file in pieces, so the audio is copied straight from the original instead of through memory.
    /// Returns nil when it would be too big for the format.
    func pieces() -> [Data]? {
        var result: [Data] = []
        var size = 4
        for chunk in chunks {
            let padding = Data(count: chunk.body.count % 2)
            result += [header(chunk), chunk.body, padding]
            size += 8 + chunk.body.count + padding.count
        }
        guard size <= Int(UInt32.max) else { return nil }
        let start = Data((isWAV ? "RIFF" : "FORM").utf8) + Self.bytes(size, littleEndian: isWAV) + formType
        return [start] + result + [trailer]
    }

    private static func text(_ file: Data, at offset: Int) -> String {
        String(data: Data(file[offset..<(offset + 4)]), encoding: .isoLatin1) ?? ""
    }

    private static func integer(_ file: Data, at offset: Int, littleEndian: Bool) -> Int {
        let bytes = Array(file[offset..<(offset + 4)])
        var value = 0
        for byte in littleEndian ? bytes.reversed() : bytes { value = value << 8 | Int(byte) }
        return value
    }

    private static func bytes(_ value: Int, littleEndian: Bool) -> Data {
        let number = UInt32(value)
        return withUnsafeBytes(of: littleEndian ? number.littleEndian : number.bigEndian) { Data($0) }
    }
}
