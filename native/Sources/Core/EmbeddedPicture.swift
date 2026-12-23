import Foundation

/// One picture embedded in an audio file, with its original encoded bytes.
struct EmbeddedPicture: Equatable, Sendable {
    var data: Data
    /// ID3v2 picture type number, which FLAC and Ogg use too. 3 is the front cover.
    var type = 3
    var description = "Album cover"

    var fileExtension: String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if data.starts(with: Data("GIF8".utf8)) { return "gif" }
        if data.starts(with: Data("BM".utf8)) { return "bmp" }
        if data.starts(with: Data("RIFF".utf8)) { return "webp" }
        return "jpg"
    }

    var mimeType: String {
        fileExtension == "jpg" ? "image/jpeg" : "image/\(fileExtension)"
    }

    var typeName: String {
        ffmpegCoverTypes.indices.contains(type) ? ffmpegCoverTypes[type] : ffmpegCoverTypes[0]
    }

    static func typeNumber(named name: String) -> Int {
        // M4A and some other formats don't record a type. Their picture is the cover.
        if name.isEmpty { return 3 }
        return ffmpegCoverTypes.firstIndex { $0.caseInsensitiveCompare(name) == .orderedSame } ?? 0
    }

    /// The picture as a FLAC picture block, which is also what Ogg stores (base64 encoded) in its comments.
    var flacBlock: Data {
        func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
        let mime = Data(mimeType.utf8)
        let text = Data(description.utf8)
        var block = number(type) + number(mime.count) + mime + number(text.count) + text
        // Width, height, depth and palette size. Zero means "see the image itself".
        for _ in 0..<4 { block += number(0) }
        return block + number(data.count) + data
    }
}
