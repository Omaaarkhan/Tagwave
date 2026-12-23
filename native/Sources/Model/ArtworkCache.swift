import AppKit
import Foundation
import ImageIO

/// Limits how many ffmpeg artwork extractions run at once.
actor AsyncLimiter {
    private let limit: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func acquire() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            running -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Loads embedded artwork on demand and caches full images, thumbnails and tint colours.
@MainActor
final class ArtworkCache {
    static let shared = ArtworkCache()

    /// Facts about an embedded cover, learned while decoding it.
    struct CoverFacts: Sendable {
        var bytes: Int
        var hash: UInt64?
    }

    private let images = NSCache<NSString, NSImage>()
    private var facts: [String: CoverFacts] = [:]
    private let colors = NSCache<NSString, NSColor>()
    private var inflight: [String: Task<NSImage?, Never>] = [:]
    private let limiter = AsyncLimiter(limit: 4)

    private init() {
        images.countLimit = 400
        // Full-size covers decode to tens of megabytes each.
        images.totalCostLimit = 256 * 1024 * 1024
    }

    private func key(_ item: AudioItem, thumbnail: Bool) -> String {
        "\(item.id.uuidString)-\(item.artworkRevision)-\(thumbnail ? "t" : "f")"
    }

    private func factsKey(_ item: AudioItem) -> String { "\(item.id.uuidString)-\(item.artworkRevision)" }

    /// Byte size and perceptual hash of an item's embedded cover. Loads the thumbnail if it hasn't been yet.
    func coverFacts(for item: AudioItem) async -> CoverFacts? {
        guard item.hasCover else { return nil }
        if let known = facts[factsKey(item)] { return known }
        _ = await image(for: item, thumbnail: true)
        return facts[factsKey(item)]
    }

    func cachedImage(for item: AudioItem, thumbnail: Bool) -> NSImage? {
        images.object(forKey: key(item, thumbnail: thumbnail) as NSString)
    }

    func image(for item: AudioItem, thumbnail: Bool) async -> NSImage? {
        guard item.hasCover else { return nil }
        let key = key(item, thumbnail: thumbnail)
        if let cached = images.object(forKey: key as NSString) { return cached }
        if let running = inflight[key] { return await running.value }
        let url = item.url
        let limiter = limiter
        let factsKey = factsKey(item)
        let task = Task<NSImage?, Never> {
            await limiter.acquire()
            let (image, learned) = await Self.decode(url: url, thumbnail: thumbnail)
            await limiter.release()
            if let learned { self.facts[factsKey] = learned }
            return image
        }
        inflight[key] = task
        let image = await task.value
        inflight[key] = nil
        if let image {
            let pixels = image.representations.first.map { $0.pixelsWide * $0.pixelsHigh } ?? 0
            images.setObject(image, forKey: key as NSString, cost: pixels * 4)
        }
        return image
    }

    /// Dominant colour of an album cover, used to tint the album page header.
    func tint(for item: AudioItem) async -> NSColor? {
        let key = "\(item.id.uuidString)-\(item.artworkRevision)" as NSString
        if let cached = colors.object(forKey: key) { return cached }
        guard let image = await image(for: item, thumbnail: true),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
        colors.setObject(color, forKey: key)
        return color
    }

    nonisolated private static func decode(url: URL, thumbnail: Bool) async -> (NSImage?, CoverFacts?) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let data = try? MediaTools.coverData(from: url) else {
                    continuation.resume(returning: (nil, nil))
                    return
                }
                let learned = CoverFacts(bytes: data.count, hash: thumbnail ? averageHash(data) : nil)
                if thumbnail, let source = CGImageSourceCreateWithData(data as CFData, nil),
                   let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                       kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 360,
                       kCGImageSourceCreateThumbnailWithTransform: true
                   ] as CFDictionary) {
                    continuation.resume(returning: (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), learned))
                } else {
                    continuation.resume(returning: (NSImage(data: data), learned))
                }
            }
        }
    }
}
