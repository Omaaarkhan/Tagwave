import Foundation

/// Repairs what ffmpeg gets wrong when it copies an Ogg file.
///
/// The last page of an Ogg stream says how many samples the audio has, which is usually less than its packets
/// decode to. ffmpeg's copy counts whole packets instead, so the file would grow by a few milliseconds of padding
/// and albums meant to play without gaps would get them.
enum OggPages {
    struct Page {
        /// Where the page is in the file.
        var range: Range<Int>
        var isFirstOfStream: Bool
        /// The number of samples up to the end of this page, or -1 when no packet ends in it.
        var position: Int64
        var stream: UInt32
    }

    /// Longer than any Vorbis or Opus packet, in samples. A bigger difference isn't padding.
    private static let longestPacket: Int64 = 8192
    private static let longestPage = 65_307
    private static let positionOffset = 6
    private static let checksumOffset = 22

    /// Gives `copy` the same end as `original`. Leaves anything but a file with a single stream alone.
    static func restoreEnd(of copy: URL, from original: URL) throws {
        let before = try Data(contentsOf: original, options: .mappedIfSafe)
        let after = try Data(contentsOf: copy)
        guard hasSingleStream(before), hasSingleStream(after),
              let wanted = lastPage(in: before), let written = lastPage(in: after),
              wanted.position > 0, written.position > wanted.position,
              written.position - wanted.position < longestPacket else { return }

        var page = Data(after[written.range])
        withUnsafeBytes(of: wanted.position.littleEndian) { page.replaceSubrange(positionOffset..<(positionOffset + 8), with: $0) }
        let sum = checksum(page)
        withUnsafeBytes(of: sum.littleEndian) { page.replaceSubrange(checksumOffset..<(checksumOffset + 4), with: $0) }

        let handle = try FileHandle(forWritingTo: copy)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(written.range.lowerBound))
        try handle.write(contentsOf: page)
    }

    /// Streams played together all start before any of them continues. Streams played one after another end with a
    /// different one than they start with.
    private static func hasSingleStream(_ file: Data) -> Bool {
        guard let first = page(in: file, at: 0), let second = page(in: file, at: first.range.upperBound),
              let last = lastPage(in: file) else { return false }
        return first.isFirstOfStream && !second.isFirstOfStream && first.stream == last.stream
    }

    static func lastPage(in file: Data) -> Page? {
        var start = file.count - 27
        let limit = max(0, file.count - 2 * longestPage)
        while start >= limit {
            if let found = page(in: file, at: start), checksum(Data(file[found.range])) == number(file, at: start + checksumOffset) {
                return found
            }
            start -= 1
        }
        return nil
    }

    private static func page(in file: Data, at start: Int) -> Page? {
        let headerLength = 27
        guard start >= 0, start + headerLength <= file.count, file[start..<(start + 5)].elementsEqual(Data("OggS\0".utf8)) else { return nil }
        let segmentCount = Int(file[start + 26])
        guard start + headerLength + segmentCount <= file.count else { return nil }
        var end = start + headerLength + segmentCount
        for size in file[(start + headerLength)..<end] { end += Int(size) }
        guard end <= file.count else { return nil }

        let low = UInt64(number(file, at: start + positionOffset))
        let high = UInt64(number(file, at: start + positionOffset + 4))
        return Page(range: start..<end, isFirstOfStream: file[start + 5] & 2 != 0,
                    position: Int64(bitPattern: high << 32 | low), stream: number(file, at: start + 14))
    }

    private static func number(_ file: Data, at start: Int) -> UInt32 {
        var value: UInt32 = 0
        for index in (0..<4).reversed() { value = value << 8 | UInt32(file[start + index]) }
        return value
    }

    /// Ogg's CRC-32, which counts its own field as zero.
    private static func checksum(_ page: Data) -> UInt32 {
        var sum: UInt32 = 0
        for (index, byte) in page.enumerated() {
            let isOwnField = index >= checksumOffset && index < checksumOffset + 4
            sum ^= UInt32(isOwnField ? 0 : byte) << 24
            for _ in 0..<8 { sum = sum & 0x8000_0000 != 0 ? sum << 1 ^ 0x04c1_1db7 : sum << 1 }
        }
        return sum
    }
}
