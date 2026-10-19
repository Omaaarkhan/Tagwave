import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The cover-art profile every artwork write goes through, following Spotify's cover art requirements
/// (https://support.spotify.com/artists/article/cover-art-requirements): square, sRGB, 24-bit, no colour
/// profile or orientation metadata, 640–10000 px per side, never upscaled.
enum SpotifyArtwork {
    /// Spotify's smallest accepted side.
    static let minimumSide = 640
    /// Default long side: sharp on high-density screens without bloating every track.
    static let recommendedSide = 1400
    /// What Spotify asks artists to upload.
    static let maximumSide = 3000
    static let defaultQuality = 90

    /// Size choices shown in Settings, Resize or Convert, and Find Artwork.
    enum Preset: Int, CaseIterable, Identifiable, Sendable {
        case spotify = 1400
        case max = 3000
        case minimum = 640
        /// Keep the image's own size (still made square and sRGB, still capped at 10000 px).
        case original = 0

        var id: Int { rawValue }
        var title: String {
            switch self {
            case .spotify: return "Spotify (recommended) · 1400 px"
            case .max: return "Max · 3000 px"
            case .minimum: return "Minimum · 640 px"
            case .original: return "Original size"
            }
        }
        var shortTitle: String {
            switch self {
            case .spotify: return "Spotify 1400"
            case .max: return "Max 3000"
            case .minimum: return "Minimum 640"
            case .original: return "Original"
            }
        }
        /// Long side in pixels, or nil to keep the original size.
        var side: Int? { self == .original ? nil : rawValue }
    }

    struct Options: Sendable, Equatable {
        /// Longest side after resizing; nil keeps the source size. Images are never enlarged.
        var maxSide: Int? = SpotifyArtwork.recommendedSide
        var quality: Int = SpotifyArtwork.defaultQuality
        /// Center-crop images that aren't (within 1% of) square.
        var cropToSquare = true
    }

    struct Result: Sendable {
        var data: Data
        var width: Int
        var height: Int
        /// Set when the result is smaller than Spotify accepts.
        var warning: String?
    }

    /// Decodes any ImageIO-readable image and returns a baseline sRGB JPEG that meets the profile.
    static func prepare(_ data: Data, options: Options = Options()) throws -> Result {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = props[kCGImagePropertyPixelWidth] as? Int,
              let rawHeight = props[kCGImagePropertyPixelHeight] as? Int, rawWidth > 0, rawHeight > 0 else {
            throw ArtworkSearchError.service("The image couldn't be read.")
        }
        // Decode upright: the thumbnail API applies the EXIF orientation to the pixels.
        let uprightLong = max(rawWidth, rawHeight)
        guard let upright = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: uprightLong,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else {
            throw ArtworkSearchError.service("The image couldn't be decoded.")
        }

        // Crop to a centred square unless it's already within 1% of square.
        var crop = CGRect(x: 0, y: 0, width: upright.width, height: upright.height)
        let side = min(upright.width, upright.height)
        if options.cropToSquare, abs(upright.width - upright.height) > max(1, Int(Double(max(upright.width, upright.height)) * 0.01)) {
            crop = CGRect(x: (upright.width - side) / 2, y: (upright.height - side) / 2, width: side, height: side)
        }
        let cropped = upright.cropping(to: crop) ?? upright

        // Shrink so the long side fits; never enlarge. Spotify's hard maximum is 10000 px.
        let longSide = max(cropped.width, cropped.height)
        let limit = min(options.maxSide ?? 10_000, 10_000)
        let scale = longSide > limit ? Double(limit) / Double(longSide) : 1
        let width = max(1, Int((Double(cropped.width) * scale).rounded()))
        let height = max(1, Int((Double(cropped.height) * scale).rounded()))

        // Draw into an 8-bit sRGB context: converts colour and bakes the profile into the pixels.
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ArtworkSearchError.service("Couldn't convert the image to sRGB.")
        }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let output = context.makeImage() else { throw ArtworkSearchError.service("Couldn't render the image.") }

        // Baseline JPEG, no EXIF, no orientation, no embedded profile.
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ArtworkSearchError.service("Couldn't create a JPEG encoder.")
        }
        CGImageDestinationAddImage(destination, output, [
            kCGImageDestinationLossyCompressionQuality: Double(max(10, min(100, options.quality))) / 100,
            kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: false],
            kCGImageDestinationEmbedThumbnail: false,
            kCGImagePropertyOrientation: 1
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ArtworkSearchError.service("Couldn't encode the JPEG.") }
        let data = stripColorProfile(encoded as Data)
        let warning = min(width, height) < minimumSide ? "Below Spotify's \(minimumSide) px minimum" : nil
        return Result(data: data, width: width, height: height, warning: warning)
    }

    /// Removes ICC profile, EXIF/XMP and Photoshop segments. The pixels are already sRGB, which is what
    /// readers assume for a JPEG without a profile.
    static func stripColorProfile(_ jpeg: Data) -> Data {
        let bytes = [UInt8](jpeg)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return jpeg }
        var out: [UInt8] = [0xFF, 0xD8]
        var i = 2
        while i + 4 <= bytes.count, bytes[i] == 0xFF {
            let marker = bytes[i + 1]
            // Start of scan: the rest is entropy-coded data, copy it as is.
            if marker == 0xDA { break }
            let length = Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            guard length >= 2, i + 2 + length <= bytes.count else { return jpeg }
            let segment = bytes[i..<(i + 2 + length)]
            let isICC = marker == 0xE2 && length >= 14 && Array(bytes[(i + 4)..<(i + 15)]) == Array("ICC_PROFILE".utf8)
            // APP1 (EXIF/XMP) and APP13 (Photoshop/IPTC) are metadata; Spotify wants none of it.
            let isMetadata = marker == 0xE1 || marker == 0xED
            if !isICC && !isMetadata { out.append(contentsOf: segment) }
            i += 2 + length
        }
        out.append(contentsOf: bytes[i...])
        return Data(out)
    }

    /// Settings ▸ Artwork as Options.
    static func savedOptions(_ defaults: UserDefaults = .standard) -> Options {
        var side = defaults.object(forKey: Prefs.artworkResizeSize) as? Int ?? recommendedSide
        // Before the Spotify presets, a separate switch turned resizing off.
        if defaults.object(forKey: "artworkResize") as? Bool == false { side = 0 }
        let quality = defaults.object(forKey: Prefs.artworkQuality) as? Int ?? defaultQuality
        return Options(maxSide: side > 0 ? side : nil, quality: quality)
    }
}
