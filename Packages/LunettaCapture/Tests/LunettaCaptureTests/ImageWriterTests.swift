import CoreGraphics
import Foundation
import ImageIO
import LunettaCore
import Testing
@testable import LunettaCapture

@Test func writesPNGWithSamePixelSize() throws {
    let img = makeSolidImage(width: 30, height: 20)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: url) }
    try ImageWriter.write(img, to: url)
    let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
    #expect(props[kCGImagePropertyPixelWidth] as? Int == 30)
    #expect(props[kCGImagePropertyPixelHeight] as? Int == 20)
}

@Test(arguments: CaptureFileFormat.allCases) func writesTheFormatTheExtensionNames(format: CaptureFileFormat) throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "." + format.fileExtension)
    defer { try? FileManager.default.removeItem(at: url) }
    try ImageWriter.write(makeSolidImage(width: 30, height: 20), to: url)
    let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    #expect(CGImageSourceGetType(src) as String? == format.type.identifier)
    let image = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
    #expect(image.width == 30 && image.height == 20)
}

@Test func webPKeepsEveryPixel() throws {
    let image = makeSolidImage(width: 30, height: 20)
    let data = try ImageWriter.encode(image, as: .webp)
    let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let decoded = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
    let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    #expect(CaptureCompressor.straightRGBA(of: decoded, in: sRGB) == CaptureCompressor.straightRGBA(of: image, in: sRGB))
}

@Test func webPPastItsSizeLimitFailsNamingTheLimitAndTheSize() throws {
    let error = try #require(throws: CaptureError.self) { try ImageWriter.encode(makeSolidImage(width: 1, height: 16_384), as: .webp, path: "/tmp/x.webp") }
    #expect(error == .writeFailed(
        path: "/tmp/x.webp",
        underlying: "WebP holds at most 16383 × 16383 pixels and this screenshot is 1 × 16384. Pick PNG or JPEG in Settings > Capture"
    ))
}

@Test func jpegFillsTransparencyWithWhite() throws {
    let transparent = CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!.makeImage()!
    let data = try ImageWriter.encode(transparent, as: .jpeg)
    let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let decoded = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
    let pixel = CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    pixel.draw(decoded, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let rgb = Array(UnsafeBufferPointer(start: pixel.data!.assumingMemoryBound(to: UInt8.self), count: 3))
    #expect(rgb.allSatisfy { $0 > 250 }, "transparent pixels came out \(rgb), not white")
}

@Test func unknownExtensionFailsNamingIt() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".gif")
    let error = try #require(throws: CaptureError.self) { try ImageWriter.write(makeSolidImage(width: 1, height: 1), to: url) }
    #expect(error == .writeFailed(path: url.path, underlying: "Lunetta writes screenshots as .png, .jpg or .webp, not .gif"))
    #expect(!FileManager.default.fileExists(atPath: url.path))
}

@Test func writeFailsWithPath() throws {
    let url = URL(filePath: "/nonexistent-\(UUID())/x.png")
    let error = try #require(throws: CaptureError.self) { try ImageWriter.write(makeSolidImage(width: 1, height: 1), to: url) }
    guard case .writeFailed(let path, _) = error else { Issue.record("wrong case: \(error)"); return }
    #expect(path == url.path)
    #expect(error.errorDescription?.contains(url.path) == true)
}

@Test func missingFolderReasonIsThePOSIXError() throws {
    let url = URL(filePath: "/nonexistent-\(UUID())/x.png")
    let error = try #require(throws: CaptureError.self) { try ImageWriter.write(makeSolidImage(width: 1, height: 1), to: url) }
    #expect(error == .writeFailed(path: url.path, underlying: String(cString: strerror(ENOENT))))
}

@Test func readOnlyFolderReasonIsThePOSIXError() throws {
    let folder = try makeTemporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
    let url = folder.appending(path: "x.png")
    let error = try #require(throws: CaptureError.self) { try ImageWriter.write(makeSolidImage(width: 1, height: 1), to: url) }
    #expect(error == .writeFailed(path: url.path, underlying: String(cString: strerror(EACCES))))
}

@Test func failedWriteLeavesNoFileBehind() throws {
    let folder = try makeTemporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "x.png")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    let error = try #require(throws: CaptureError.self) { try ImageWriter.write(makeSolidImage(width: 30, height: 20), to: url) }
    #expect(error == .writeFailed(path: url.path, underlying: "Is a directory"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["x.png"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty)
}

private func makeTemporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
}

private func makeSolidImage(width: Int, height: Int) -> CGImage {
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(red: 1, green: 0.4, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}
