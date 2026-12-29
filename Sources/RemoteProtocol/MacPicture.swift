import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// The Mac's desktop picture, small enough for the screen of the Mac drawn on the iPhone's home screen. It goes to
/// paired phones only, sealed like everything else on that connection, and only when the phone asks for it.
public struct MacPicture: Codable, Sendable, Equatable {
    /// Which picture it is: the phone keeps it and asks again only when the Mac names another one.
    public let id: String
    public let jpeg: Data

    /// As wide as the largest drawn screen, in pixels.
    public static let width = 1120
    static let most = 700_000

    /// nil: it can't be made small enough.
    public init?(_ image: CGImage) {
        for quality in [0.72, 0.5, 0.3] {
            let d = NSMutableData()
            guard let out = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(out) else { return nil }
            guard d.length <= Self.most else { continue }
            jpeg = d as Data
            id = SHA256.hash(data: jpeg).prefix(8).map { String(format: "%02x", $0) }.joined()
            return
        }
        return nil
    }

    /// The picture, never larger than this app draws it; nil when it isn't one.
    public static func image(_ jpeg: Data) -> CGImage? {
        guard jpeg.count <= most, let s = CGImageSourceCreateWithData(jpeg as CFData, nil), CGImageSourceGetType(s) as String? == "public.jpeg" else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: width,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}

extension MacLight {
    /// The mean colour of each of the 4 × 3 parts of a picture.
    public init?(of image: CGImage) {
        let cell = 20, w = Self.columns * cell, h = Self.rows * cell
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var colors: [Int] = []
        for row in 0..<Self.rows {
            for column in 0..<Self.columns {
                var sum = [0, 0, 0]
                for y in row * cell..<(row + 1) * cell {
                    for x in column * cell..<(column + 1) * cell {
                        for k in 0..<3 { sum[k] += Int(data[(y * w + x) * 4 + k]) }
                    }
                }
                colors.append(sum.reduce(0) { $0 << 8 | $1 / (cell * cell) })
            }
        }
        self.init(colors: colors)
    }
}
