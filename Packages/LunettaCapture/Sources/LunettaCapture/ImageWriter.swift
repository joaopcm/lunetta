import CoreGraphics
import Foundation
import ImageIO
import LunettaCore
import libwebp
import UniformTypeIdentifiers

public enum ImageWriter {
    public static func write(_ image: CGImage, to url: URL) throws {
        try write(try encode(image, for: url), to: url)
    }

    public static func write(_ data: Data, to url: URL) throws {
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw CaptureError.writeFailed(path: url.path, underlying: reason(error))
        }
    }

    public static func encode(_ image: CGImage, for url: URL) throws -> Data {
        guard let format = CaptureFileFormat(fileExtension: url.pathExtension) else {
            throw CaptureError.writeFailed(path: url.path, underlying: "Lunetta writes screenshots as .png, .jpg or .webp, not .\(url.pathExtension)")
        }
        return try encode(image, as: format, path: url.path)
    }

    public static func encode(_ image: CGImage, as format: CaptureFileFormat, path: String = "") throws -> Data {
        switch format {
        case .png: try imageIO(image, as: format, path: path)
        case .jpeg: try imageIO(try opaque(image, path: path), as: format, path: path)
        case .webp: try losslessWebP(image, path: path)
        }
    }

    private static func imageIO(_ image: CGImage, as format: CaptureFileFormat, path: String) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else {
            throw CaptureError.writeFailed(path: path, underlying: "ImageIO could not create a \(format.name) encoder")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CaptureError.writeFailed(path: path, underlying: "ImageIO could not encode the image as \(format.name)")
        }
        return data as Data
    }

    /// libwebp, because ImageIO only reads WebP: on macOS 26 it refuses with "unsupported output file format
    /// 'org.webmproject.webp'" (ci run 46884692072, #179). Lossless, so text stays as sharp as in a PNG. libwebp's simple
    /// API embeds no color profile, so the pixels go in as sRGB.
    static func losslessWebP(_ image: CGImage, path: String) throws -> Data {
        let limit = Int(WEBP_MAX_DIMENSION)
        guard image.width <= limit, image.height <= limit else {
            throw CaptureError.writeFailed(
                path: path,
                underlying: "WebP holds at most \(limit) × \(limit) pixels and this screenshot is \(image.width) × \(image.height). Pick PNG or JPEG in Settings > Capture"
            )
        }
        guard let rgba = CaptureCompressor.straightRGBA(of: image, in: CGColorSpace(name: CGColorSpace.sRGB)!) else {
            throw CaptureError.writeFailed(path: path, underlying: "Core Graphics couldn't draw the \(image.width) × \(image.height) screenshot")
        }
        var output: UnsafeMutablePointer<UInt8>?
        defer { WebPFree(output) }
        let size = rgba.withUnsafeBufferPointer {
            WebPEncodeLosslessRGBA($0.baseAddress, Int32(image.width), Int32(image.height), Int32(image.width * 4), &output)
        }
        guard size > 0, let output else {
            throw CaptureError.writeFailed(path: path, underlying: "libwebp could not encode the \(image.width) × \(image.height) screenshot")
        }
        return Data(bytes: output, count: size)
    }

    /// JPEG has no alpha channel, so a window capture's transparent margin would come out black. White is what a page
    /// behind it would show.
    static func opaque(_ image: CGImage, path: String) throws -> CGImage {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return image }
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw CaptureError.writeFailed(path: path, underlying: "Core Graphics couldn't draw the \(image.width) × \(image.height) screenshot")
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard let flattened = context.makeImage() else {
            throw CaptureError.writeFailed(path: path, underlying: "Core Graphics couldn't draw the \(image.width) × \(image.height) screenshot")
        }
        return flattened
    }

    private static func reason(_ error: Error) -> String {
        guard let posix = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError, posix.domain == NSPOSIXErrorDomain else {
            return error.localizedDescription
        }
        return String(cString: strerror(Int32(posix.code)))
    }
}

extension CaptureFileFormat {
    public var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .webp: .webP
        }
    }
}
