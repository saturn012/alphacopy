import CoreGraphics
import Foundation
import ImageIO

enum RasterThumbnail {
    static let maxSide = 96

    static func make(_ data: Data) -> CGImage? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary
            ), let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary), (1...maxSide).contains(small.width), (1...maxSide).contains(small.height),
                  let bitmap = CGContext(data: nil, width: small.width, height: small.height,
                                         bitsPerComponent: 8, bytesPerRow: small.width * 4,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            bitmap.draw(small, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
            return bitmap.makeImage()
        }
    }
}
