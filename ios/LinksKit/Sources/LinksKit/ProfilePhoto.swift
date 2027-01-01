import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What the app uploads as a profile photo (#97): a square JPEG. Avatars are at most 88pt,
/// so 512px covers them at 3x and keeps the upload far under the server's 2 MB limit.
public enum ProfilePhoto {
    public static let side = 512

    public struct Crop: Equatable, Sendable {
        public let scale: Double
        /// Fractions of the crop square's side; positive moves the image right and down.
        public let offsetX: Double
        public let offsetY: Double

        public static let centered = Crop()

        public init(scale: Double = 1, offsetX: Double = 0, offsetY: Double = 0) {
            self.scale = scale
            self.offsetX = offsetX
            self.offsetY = offsetY
        }

        public func clamped(imageWidth: Double, imageHeight: Double) -> Crop {
            let shorter = min(imageWidth, imageHeight)
            guard shorter > 0, imageWidth.isFinite, imageHeight.isFinite else { return .centered }
            let scale = self.scale.isFinite ? max(1, self.scale) : 1
            let xLimit = (scale * (imageWidth / shorter) - 1) / 2
            let yLimit = (scale * (imageHeight / shorter) - 1) / 2
            return Crop(scale: scale,
                        offsetX: offsetX.isNaN ? 0 : min(xLimit, max(-xLimit, offsetX)),
                        offsetY: offsetY.isNaN ? 0 : min(yLimit, max(-yLimit, offsetY)))
        }
    }

    /// `data` (any image ImageIO reads, upright per its EXIF orientation) cropped to a square, at
    /// most `side` pixels across, on white where it was transparent; nil if it isn't an image.
    public static func jpeg(from data: Data, crop: Crop = .centered, side: Int = side) -> Data? {
        guard side > 0, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let longer = max(width, height), shorter = min(width, height)
        let zoom = crop.scale.isFinite ? max(1, crop.scale) : 1
        let decodeSize = Double(side) * Double(longer) / Double(shorter) * zoom
        let maxSize = decodeSize < Double(longer) ? Int(decodeSize.rounded(.up)) : longer
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize,
        ]
        guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let uprightWidth = Double(scaled.width), uprightHeight = Double(scaled.height)
        let framing = crop.clamped(imageWidth: uprightWidth, imageHeight: uprightHeight)
        let cropSize = min(uprightWidth, uprightHeight) / framing.scale
        let outputSide = min(side, max(1, Int(cropSize)))
        let outputScale = Double(outputSide) / cropSize
        let drawWidth = uprightWidth * outputScale, drawHeight = uprightHeight * outputScale
        guard drawWidth.isFinite, drawHeight.isFinite else { return nil }
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: outputSide, height: outputSide, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: outputSide, height: outputSide))
        if framing == .centered {
            context.draw(scaled, in: CGRect(x: (outputSide - scaled.width) / 2, y: (outputSide - scaled.height) / 2,
                                            width: scaled.width, height: scaled.height))
        } else {
            let output = Double(outputSide)
            context.draw(scaled, in: CGRect(x: (output - drawWidth) / 2 + framing.offsetX * output,
                                            y: (output - drawHeight) / 2 - framing.offsetY * output,
                                            width: drawWidth, height: drawHeight))
        }
        guard let square = context.makeImage() else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, square, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}
