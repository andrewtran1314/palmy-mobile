import Foundation
import CoreGraphics
import ImageIO

/// Downscales + re-encodes captured images to JPEG so stored attachments stay
/// readable but small, and strips every metadata block (EXIF, GPS, TIFF) —
/// CGImageDestination only writes the properties it's given. Pure ImageIO, no
/// UIKit, so it runs anywhere (including `swift test` on macOS).
public enum ImageCompressor {
    public struct Prepared: Sendable {
        /// Stored bytes — always JPEG.
        public var stored: Data
        /// Long edge ≤ 320 px, JPEG 0.7, written as `<name>-thumb.jpg`.
        public var thumbnail: Data
        /// Stored image's post-orientation pixel size.
        public var pixelSize: CGSize
    }

    /// Long-edge cap for stored images; anything bigger is downscaled.
    public static let maxStoredEdge: CGFloat = 2048
    /// Long-edge cap for row/detail thumbnails.
    public static let maxThumbnailEdge: CGFloat = 320
    /// JPEGs under this size that already fit the cap pass through untouched —
    /// unless they carry GPS, which always forces a re-encode.
    public static let passthroughBytes = 400 * 1024

    /// nil for undecodable data — the caller stores the original as-is.
    public static func prepare(_ data: Data) -> Prepared? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else { return nil }

        let orientation = (props[kCGImagePropertyOrientation] as? UInt32) ?? 1
        let swapsAxes = (5...8).contains(orientation)
        let ow = swapsAxes ? h : w, oh = swapsAxes ? w : h
        let longEdge = max(ow, oh)
        let scale = min(1, maxStoredEdge / longEdge)
        let storedSize = CGSize(width: (ow * scale).rounded(.up),
                                height: (oh * scale).rounded(.up))

        let isJPEG = CGImageSourceGetType(src) == ("public.jpeg" as CFString)
        let hasGPS = props[kCGImagePropertyGPSDictionary] != nil
        let passthrough = isJPEG && longEdge <= maxStoredEdge
            && data.count <= passthroughBytes && !hasGPS

        var stored = data
        if !passthrough {
            guard let cg = thumbnail(src, maxPixel: Int(storedSize.width > storedSize.height
                                                        ? storedSize.width : storedSize.height)),
                  let encoded = jpeg(cg, quality: 0.75) else { return nil }
            stored = encoded
        }
        guard let thumbCG = thumbnail(src, maxPixel: Int(min(longEdge, maxThumbnailEdge))),
              let thumb = jpeg(thumbCG, quality: 0.7) else { return nil }
        return Prepared(stored: stored, thumbnail: thumb, pixelSize: storedSize)
    }

    /// Downsampled JPEG for an on-disk image — rows load a few KB, never the
    /// full-res file. Returns nil for undecodable data.
    public static func thumbnailData(at url: URL, maxPixel: Int) -> Data? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = thumbnail(src, maxPixel: maxPixel) else { return nil }
        return jpeg(cg, quality: 0.7)
    }

    /// Coarse content sniffing for data prepare() can't decode — keeps the
    /// stored mime truthful instead of labelling everything "image/jpeg".
    public static func sniffMime(_ data: Data) -> String {
        let b = [UInt8](data.prefix(12))
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return "image/jpeg" }
        if b.count >= 4, b[0] == 0x89, b[1] == 0x50 { return "image/png" }
        if b.count >= 6, String(decoding: b[0..<6], as: UTF8.self).hasPrefix("GIF8") { return "image/gif" }
        if b.count >= 4, String(decoding: b[0..<4], as: UTF8.self) == "%PDF" { return "application/pdf" }
        if b.count >= 12, String(decoding: b[4..<8], as: UTF8.self) == "ftyp" { return "image/heic" }
        return "application/octet-stream"
    }

    private static func thumbnail(_ src: CGImageSource, maxPixel: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary)
    }

    private static func jpeg(_ cg: CGImage, quality: CGFloat) -> Data? {
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dst, cg, [
            kCGImageDestinationLossyCompressionQuality: quality,
        ] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }
}
