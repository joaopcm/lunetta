import CoreGraphics
import Foundation
import ImageIO
import LunettaCore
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
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else {
            throw CaptureError.writeFailed(path: path, underlying: "ImageIO on this Mac can't write \(format.name)")
        }
        CGImageDestinationAddImage(destination, format == .jpeg ? try opaque(image, path: path) : image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CaptureError.writeFailed(path: path, underlying: "ImageIO could not encode the image as \(format.name)")
        }
        return data as Data
    }

    /// What ImageIO on this Mac can write, read from ImageIO itself rather than assumed per macOS version.
    public static var writableFormats: [CaptureFileFormat] {
        let identifiers = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return CaptureFileFormat.allCases.filter { identifiers.contains($0.type.identifier) }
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
