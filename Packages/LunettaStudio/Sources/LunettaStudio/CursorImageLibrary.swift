import CoreImage
import Foundation
import ImageIO
import Synchronization

public struct CursorBitmap: Sendable {
    public let image: CIImage
    public let pixelsPerPoint: Double
}

/// Cursor images from a project's `cursors/` folder, sized in points: a PNG's DPI over 72 is its scale.
public final class CursorImageLibrary: Sendable {
    private static let pointsDPI = 72.0

    private struct Loaded: Sendable {
        let image: CIImage
        let pixels: CGImage
        let bitmap: CursorBitmap
    }

    private let folder: URL
    private let systemCursors: [SystemCursor]
    private let loaded = Mutex<[String: Loaded?]>([:])
    private let matches = Mutex<[String: SystemCursor?]>([:])
    private let drawn = Mutex<[String: CursorBitmap]>([:])

    public convenience init(folder: URL) {
        self.init(folder: folder, systemCursors: SystemCursor.installed)
    }

    init(folder: URL, systemCursors: [SystemCursor]) {
        self.folder = folder
        self.systemCursors = systemCursors
    }

    public func image(named name: String) -> CIImage? {
        entry(named: name)?.image
    }

    /// The stored pixels, unless they are drawn denser than stored and are one of macOS's own cursors: then macOS's
    /// vector drawing of it at that density, so it stays sharp instead of upscaling.
    public func bitmap(named name: String, hotspot: CGPoint, pixelsPerPoint: Double) -> CursorBitmap? {
        guard let stored = entry(named: name) else { return nil }
        guard pixelsPerPoint > stored.bitmap.pixelsPerPoint, let cursor = systemCursor(named: name, stored: stored, hotspot: hotspot) else {
            return stored.bitmap
        }
        let density = pixelsPerPoint.rounded(.up)
        if let cached = drawn.withLock({ $0[name] }), cached.pixelsPerPoint == density { return cached }
        guard let pixels = cursor.image(pixelsPerPoint: density) else { return stored.bitmap }
        let bitmap = CursorBitmap(image: CIImage(cgImage: pixels), pixelsPerPoint: density)
        drawn.withLock { $0[name] = bitmap }
        return bitmap
    }

    private func entry(named name: String) -> Loaded? {
        if let cached = loaded.withLock({ $0[name] }) { return cached }
        let entry = Self.load(folder.appendingPathComponent(name))
        loaded.withLock { $0[name] = entry }
        return entry
    }

    private func systemCursor(named name: String, stored: Loaded, hotspot: CGPoint) -> SystemCursor? {
        if let known = matches.withLock({ $0[name] }) { return known }
        let match = SystemCursor.matching(stored.pixels, pixelsPerPoint: stored.bitmap.pixelsPerPoint, hotspot: hotspot, among: systemCursors)
        matches.withLock { $0[name] = .some(match) }
        return match
    }

    private static func load(_ file: URL) -> Loaded? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let dpi = (properties?[kCGImagePropertyDPIWidth] as? Double) ?? pointsDPI
        let pointsPerPixel = pointsDPI / dpi
        let unscaled = CIImage(cgImage: image)
        return Loaded(
            image: unscaled.transformed(by: CGAffineTransform(scaleX: pointsPerPixel, y: pointsPerPixel)),
            pixels: image,
            bitmap: CursorBitmap(image: unscaled, pixelsPerPoint: dpi / pointsDPI)
        )
    }
}
