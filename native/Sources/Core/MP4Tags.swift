import Foundation

/// Reads and patches the iTunes tag list of an MP4 file, at moov/udta/meta/ilst.
///
/// ffmpeg writes a fixed set of tags, so the BPM, sort names, rating, MusicBrainz identifiers and custom fields of a
/// file from Music vanish when it's rewritten. This puts them back, and adds the fields ffmpeg can't write.
enum MP4Tags {
    /// Atoms ffmpeg writes itself. Everything else is carried over from the original file.
    private static let ffmpegAtoms: Set<String> = [
        "©nam", "©ART", "aART", "©wrt", "©alb", "©day", "©too", "©cmt", "©gen", "gnre", "cprt", "©grp", "©lyr", "desc",
        "ldes", "tvsh", "tven", "tvnn", "keyw", "tves", "tvsn", "stik", "hdvd", "pgap", "cpil", "trkn", "disk", "covr"
    ]
    /// The fields those atoms hold.
    private static let ffmpegFields: Set<String> = [
        "title", "artist", "album_artist", "composer", "album", "date", "encoder", "comment", "genre", "copyright", "grouping",
        "lyrics", "description", "synopsis", "show", "episode_id", "network", "keywords", "episode_sort", "season_number",
        "media_type", "hd_video", "gapless_playback", "compilation", "track", "disc"
    ]
    /// Text atoms ffmpeg reads but doesn't write.
    private static let textAtoms: [String: String] = [
        "sort_name": "sonm", "sort_artist": "soar", "sort_album": "soal", "sort_album_artist": "soaa", "sort_composer": "soco"
    ]

    private struct Atom {
        var name: String
        var range: Range<Int>
    }

    /// The BPM, which ffprobe doesn't report.
    static func bpm(in file: Data) -> String? {
        guard let list = tagListPath(in: file)?.last else { return nil }
        for atom in atoms(in: file, from: list.range.lowerBound + 8, to: list.range.upperBound)
        where atom.name == "tmpo" && atom.range.count >= 26 {
            let value = integer(file, at: atom.range.upperBound - 2, count: 2)
            return value > 0 ? String(value) : nil
        }
        return nil
    }

    /// Works out the end of the file that ffmpeg wrote, with the atoms it dropped from `original` and the `changes`
    /// it can't store added. The tags come after the audio in ffmpeg's output, so making them longer moves no audio.
    static func patchedEnd(of output: Data, original: Data, changes: [String: String]) -> (offset: Int, data: Data)? {
        guard let path = tagListPath(in: output), let movie = path.first, let list = path.last else { return nil }
        for atom in atoms(in: output, from: 0, to: output.count) where atom.name == "mdat" {
            guard atom.range.upperBound <= movie.range.lowerBound else { return nil }
        }

        var added = Data()
        if let originalList = tagListPath(in: original)?.last {
            for atom in atoms(in: original, from: originalList.range.lowerBound + 8, to: originalList.range.upperBound) {
                let isReplaced = changes[field(of: atom, in: original)] != nil
                if !ffmpegAtoms.contains(atom.name) && !isReplaced { added += original[atom.range] }
            }
        }
        for (field, value) in changes.sorted(by: { $0.key < $1.key }) where !value.isEmpty && !ffmpegFields.contains(field) {
            added += newAtom(field, value)
        }

        let start = movie.range.lowerBound
        var end = Data(output[start...])
        end.insert(contentsOf: added, at: list.range.upperBound - start)
        for parent in path {
            let position = parent.range.lowerBound - start
            end.replaceSubrange(position..<(position + 4), with: number(parent.range.count + added.count))
        }
        return (start, end)
    }

    private static func newAtom(_ field: String, _ value: String) -> Data {
        if field == "bpm" {
            guard let bpm = Double(value.replacingOccurrences(of: ",", with: ".")), (1...65535).contains(bpm) else { return Data() }
            let whole = UInt16(bpm.rounded())
            return atom("tmpo", dataAtom(type: 21, Data([UInt8(whole >> 8), UInt8(whole & 0xFF)])))
        }
        let text = dataAtom(type: 1, Data(value.utf8))
        if let name = textAtoms[field] { return atom(name, text) }
        let mean = atom("mean", Data(count: 4) + Data("com.apple.iTunes".utf8))
        let name = atom("name", Data(count: 4) + Data(field.utf8))
        return atom("----", mean + name + text)
    }

    // MARK: Atoms

    private static func field(of atom: Atom, in file: Data) -> String {
        if atom.name == "tmpo" { return "bpm" }
        for (field, name) in textAtoms where name == atom.name { return field }
        guard atom.name == "----" else { return atom.name }
        for part in atoms(in: file, from: atom.range.lowerBound + 8, to: atom.range.upperBound)
        where part.name == "name" && part.range.count >= 12 {
            return fieldName(forTag: String(decoding: file[(part.range.lowerBound + 12)..<part.range.upperBound], as: UTF8.self))
        }
        return atom.name
    }

    private static func tagListPath(in file: Data) -> [Atom]? {
        var path: [Atom] = []
        var start = 0
        var end = file.count
        for name in ["moov", "udta", "meta", "ilst"] {
            guard let found = atoms(in: file, from: start, to: end).first(where: { $0.name == name }) else { return nil }
            path.append(found)
            start = found.range.lowerBound + 8
            end = found.range.upperBound
            // "meta" starts with four bytes of version and flags, except in some QuickTime files.
            if name == "meta", start + 4 <= end, integer(file, at: start, count: 4) == 0 { start += 4 }
        }
        return path
    }

    private static func atoms(in file: Data, from start: Int, to end: Int) -> [Atom] {
        var result: [Atom] = []
        var position = start
        while position + 8 <= end {
            var size = integer(file, at: position, count: 4)
            if size == 1, position + 16 <= end { size = integer(file, at: position + 8, count: 8) }
            if size == 0 { size = end - position }
            guard size >= 8, size <= end - position else { break }
            let name = String(data: Data(file[(position + 4)..<(position + 8)]), encoding: .isoLatin1) ?? ""
            result.append(Atom(name: name, range: position..<(position + size)))
            position += size
        }
        return result
    }

    private static func integer(_ file: Data, at offset: Int, count: Int) -> Int {
        var value: UInt64 = 0
        for byte in file[offset..<(offset + count)] { value = value << 8 | UInt64(byte) }
        return Int(clamping: value)
    }

    private static func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }

    private static func atom(_ name: String, _ body: Data) -> Data {
        number(body.count + 8) + (name.data(using: .isoLatin1) ?? Data()) + body
    }

    private static func dataAtom(type: Int, _ body: Data) -> Data { atom("data", number(type) + Data(count: 4) + body) }
}
