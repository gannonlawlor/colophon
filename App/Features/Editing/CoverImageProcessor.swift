import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Prepares a new cover: crop to the book aspect (2:3), downscale, encode as JPEG.
enum CoverImageProcessor {
    /// Width / height of a book cover.
    static let aspect: CGFloat = 2.0 / 3.0
    /// Longest side of an uploaded cover, in pixels (covers are shown at most ~1200 px tall).
    static let maxLongSide: CGFloat = 1600
    static let jpegQuality: CGFloat = 0.85

    enum Failure: Error, LocalizedError {
        case unreadable
        case encodingFailed

        var errorDescription: String? {
            switch self {
            case .unreadable: "The image could not be read."
            case .encodingFailed: "The image could not be converted to JPEG."
            }
        }
    }

    /// Where the crop sits: `offset` moves it within the free space on each axis (-1 … 1, 0 is
    /// centred); `zoom` ≥ 1 shrinks it.
    struct Framing: Equatable, Sendable {
        var offset: CGPoint = .zero
        var zoom: CGFloat = 1
    }

    /// The crop rectangle, in pixels, for an image of `size`.
    static func cropRect(imageSize size: CGSize, framing: Framing) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        var width: CGFloat
        var height: CGFloat
        if size.width / size.height > aspect {
            height = size.height
            width = height * aspect
        } else {
            width = size.width
            height = width / aspect
        }
        let zoom = max(1, framing.zoom)
        width /= zoom
        height /= zoom
        let freeX = size.width - width
        let freeY = size.height - height
        let offsetX = min(1, max(-1, framing.offset.x))
        let offsetY = min(1, max(-1, framing.offset.y))
        let x = freeX / 2 + offsetX * freeX / 2
        let y = freeY / 2 + offsetY * freeY / 2
        return CGRect(x: x, y: y, width: width, height: height).integral.intersection(CGRect(origin: .zero, size: size))
    }

    /// An upright bitmap of a decoded image (applies EXIF orientation), at its pixel size.
    static func upright(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cgImage = image.cgImage { return cgImage }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }

    /// Decodes image data (JPEG, PNG, HEIC, WebP …) upright.
    static func decode(_ data: Data) -> CGImage? {
        guard let image = UIImage(data: data) else { return nil }
        return upright(image)
    }

    /// The bytes to upload.
    /// - Parameters:
    ///   - crop: the pixel rectangle to keep; `nil` keeps the whole image.
    ///   - original: the source bytes; sent unchanged when they are already a JPEG within the size
    ///     limit and no crop is applied.
    static func encode(_ image: CGImage, crop: CGRect?, original: Data? = nil,
                       maxLongSide: CGFloat = maxLongSide, quality: CGFloat = jpegQuality) throws -> Data {
        if crop == nil, let original, isJPEG(original), CGFloat(max(image.width, image.height)) <= maxLongSide {
            return original
        }
        var working = image
        if let crop, crop != CGRect(x: 0, y: 0, width: image.width, height: image.height) {
            guard let cropped = image.cropping(to: crop) else { throw Failure.unreadable }
            working = cropped
        }
        let longSide = CGFloat(max(working.width, working.height))
        if longSide > maxLongSide {
            let scale = maxLongSide / longSide
            working = try resize(working, to: CGSize(width: (CGFloat(working.width) * scale).rounded(),
                                                     height: (CGFloat(working.height) * scale).rounded()))
        }
        return try jpeg(working, quality: quality)
    }

    static func resize(_ image: CGImage, to size: CGSize) throws -> CGImage {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.encodingFailed }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        guard let result = context.makeImage() else { throw Failure.encodingFailed }
        return result
    }

    static func jpeg(_ image: CGImage, quality: CGFloat) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw Failure.encodingFailed
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.encodingFailed }
        return data as Data
    }

    static func isJPEG(_ data: Data) -> Bool {
        data.count > 3 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8 && data[data.startIndex + 2] == 0xFF
    }

    /// A generated cover for UI tests (launch environment `COLOPHON_UITEST_COVER=1`).
    static func testImage() -> CGImage? {
        let size = CGSize(width: 600, height: 900)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.16, green: 0.32, blue: 0.55, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.95, green: 0.75, blue: 0.3, alpha: 1).setFill()
            context.fill(CGRect(x: 60, y: 380, width: 480, height: 140))
            let text = "TEST COVER" as NSString
            text.draw(at: CGPoint(x: 120, y: 420), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 56), .foregroundColor: UIColor.black])
        }.cgImage
    }
}
