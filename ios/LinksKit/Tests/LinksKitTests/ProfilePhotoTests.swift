import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LinksKit

@Suite("ProfilePhoto")
struct ProfilePhotoTests {
    /// A PNG of `width` x `height`, red, with a transparent left half.
    static func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return try png(from: context)
    }

    private static func png(from context: CGContext) throws -> Data {
        let image = try #require(context.makeImage())
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    static func size(of data: Data) throws -> (type: String, width: Int, height: Int) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (CGImageSourceGetType(source) as String? ?? "",
                properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    @Test(arguments: [(3000, 2000), (900, 1600), (512, 512)])
    func aLargePhotoBecomesA512pxSquareJPEG(width: Int, height: Int) throws {
        let jpeg = try #require(ProfilePhoto.jpeg(from: try Self.png(width: width, height: height)))
        let out = try Self.size(of: jpeg)
        #expect(out.type == UTType.jpeg.identifier)
        #expect(out.width == out.height)
        #expect((ProfilePhoto.side - 2)...ProfilePhoto.side ~= out.width)
        #expect(jpeg.count < 200_000)
    }

    @Test func aSmallPhotoIsCroppedButNotEnlarged() throws {
        let out = try Self.size(of: try #require(ProfilePhoto.jpeg(from: try Self.png(width: 120, height: 80))))
        #expect(out.width == 80 && out.height == 80)
    }

    @Test func cropClampsScaleAndOffsetsToKeepTheSquareCovered() {
        let belowMinimum = ProfilePhoto.Crop(scale: 0.5, offsetX: 3, offsetY: -3)
        #expect(belowMinimum.clamped(imageWidth: 200, imageHeight: 100)
                == ProfilePhoto.Crop(offsetX: 0.5))
        let zoomed = ProfilePhoto.Crop(scale: 2, offsetX: -3, offsetY: 3)
        #expect(zoomed.clamped(imageWidth: 100, imageHeight: 200)
                == ProfilePhoto.Crop(scale: 2, offsetX: -0.5, offsetY: 1.5))
    }

    @Test func zoomAndPanCanFillTheJPEGWithTheTopRightQuadrant() throws {
        let context = try #require(CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 600, y: 600, width: 600, height: 600))
        let crop = ProfilePhoto.Crop(scale: 2, offsetX: -0.5, offsetY: 0.5)
        let jpeg = try #require(ProfilePhoto.jpeg(from: try Self.png(from: context), crop: crop))
        let out = try Self.size(of: jpeg)
        #expect(out.width == ProfilePhoto.side && out.height == ProfilePhoto.side)

        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        for (x, y) in [(128, 128), (384, 128), (128, 384), (384, 384)] {
            let pixel = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
            var rgba = [UInt8](repeating: 0, count: 4)
            try rgba.withUnsafeMutableBytes { bytes in
                let sample = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                                    bitsPerComponent: 8, bytesPerRow: 4,
                                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                                        | CGBitmapInfo.byteOrder32Big.rawValue))
                sample.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            let redDominance = Int(rgba[0]) - Int(max(rgba[1], rgba[2]))
            #expect(redDominance > 128, "Pixel at (\(x), \(y)): \(rgba)")
        }
    }

    @Test func zoomingIntoASmallPhotoDoesNotEnlargeTheCroppedPixels() throws {
        let data = try Self.png(width: 120, height: 80)
        let jpeg = try #require(ProfilePhoto.jpeg(from: data, crop: .init(scale: 3)))
        let out = try Self.size(of: jpeg)
        #expect(out.width == 26 && out.height == 26)
    }

    @Test func somethingThatIsNotAnImageIsRefused() {
        #expect(ProfilePhoto.jpeg(from: Data("not a photo".utf8)) == nil)
        #expect(ProfilePhoto.jpeg(from: Data()) == nil)
    }
}
