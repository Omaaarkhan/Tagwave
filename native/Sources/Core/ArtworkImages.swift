import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Width and height from the start of a JPEG or PNG file, without decoding it. Nil if the header isn't there yet.
func imagePixelSize(_ data: Data) -> (width: Int, height: Int)? {
    let bytes = [UInt8](data.prefix(262_144))
    // PNG: signature, then the IHDR chunk with big-endian width and height.
    if bytes.count >= 24, bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
        func be32(_ i: Int) -> Int { Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]) }
        let w = be32(16), h = be32(20)
        return w > 0 && h > 0 ? (w, h) : nil
    }
    // JPEG: walk the marker segments to the first start-of-frame.
    guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
    var i = 2
    while i + 9 < bytes.count {
        guard bytes[i] == 0xFF else { i += 1; continue }
        let marker = bytes[i + 1]
        if marker == 0xFF { i += 1; continue }
        if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { i += 2; continue }
        let length = Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
        let isFrame = (0xC0...0xCF).contains(marker) && ![0xC4, 0xC8, 0xCC].contains(marker)
        if isFrame {
            let h = Int(bytes[i + 5]) << 8 | Int(bytes[i + 6])
            let w = Int(bytes[i + 7]) << 8 | Int(bytes[i + 8])
            return w > 0 && h > 0 ? (w, h) : nil
        }
        i += 2 + length
    }
    return nil
}

/// 64-bit average hash: the image shrunk to 8 × 8 grey pixels, one bit per pixel brighter than the mean.
/// Two copies of the same cover at different sizes or compression levels differ by only a few bits.
func averageHash(_ data: Data) -> UInt64? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceThumbnailMaxPixelSize: 64
          ] as CFDictionary) else { return nil }
    var pixels = [UInt8](repeating: 0, count: 64)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(data: buffer.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        return true
    }
    guard drawn else { return nil }
    let mean = pixels.reduce(0) { $0 + Int($1) } / 64
    return pixels.enumerated().reduce(UInt64(0)) { hash, pixel in
        Int(pixel.element) > mean ? hash | (1 << UInt64(pixel.offset)) : hash
    }
}

/// Turns downloaded artwork into the JPEG that gets embedded. Shrinks it so the longer side is at most
/// `maxSide` (never enlarges). An unresized JPEG is kept byte for byte.
func prepareArtworkJPEG(_ data: Data, maxSide: Int?, quality: Double) throws -> Data {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let size = imagePixelSize(data) ?? sourcePixelSize(source) else {
        throw ArtworkSearchError.service("The downloaded file isn't an image \(appName) can read.")
    }
    let longest = max(size.width, size.height)
    let isJPEG = data.starts(with: [0xFF, 0xD8])
    let needsResize = maxSide.map { longest > $0 } ?? false
    if isJPEG && !needsResize { return data }

    let image: CGImage?
    if needsResize, let maxSide {
        image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ] as CFDictionary)
    } else {
        image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    guard let image else { throw ArtworkSearchError.service("The artwork couldn't be decoded.") }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
        throw ArtworkSearchError.service("Couldn't create a JPEG encoder.")
    }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: max(0.1, min(1, quality))] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw ArtworkSearchError.service("Couldn't encode the artwork as JPEG.") }
    return output as Data
}

private func sourcePixelSize(_ source: CGImageSource) -> (width: Int, height: Int)? {
    guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
    return (w, h)
}
