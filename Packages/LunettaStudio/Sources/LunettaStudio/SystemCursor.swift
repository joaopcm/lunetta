import CoreGraphics
import Foundation

/// A cursor macOS draws from a vector PDF, with the drop shadow its `info.plist` describes.
struct SystemCursor: Sendable {
    static let folder = URL(
        fileURLWithPath: "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/Resources/cursors",
        isDirectory: true
    )
    static let installed = load(from: folder)

    let pdf: URL
    let size: CGSize
    let hotspot: CGPoint
    private let shadowOffset: CGSize
    private let shadowBlur: CGFloat
    private let shadowColor: [CGFloat]

    init?(pdf: URL) {
        guard let page = CGPDFDocument(pdf as CFURL)?.page(at: 1),
              let info = NSDictionary(contentsOf: pdf.deletingLastPathComponent().appending(path: "info.plist")),
              let hotX = info["hotx"] as? Double, let hotY = info["hoty"] as? Double
        else { return nil }
        self.pdf = pdf
        size = page.getBoxRect(.mediaBox).size
        hotspot = CGPoint(x: hotX, y: hotY)
        shadowOffset = CGSize(width: info["shadowoffsetx"] as? Double ?? 0, height: info["shadowoffsety"] as? Double ?? 0)
        shadowBlur = info["blur"] as? Double ?? 0
        shadowColor = (info["shadowcolor"] as? [Double])?.map { CGFloat($0) } ?? [0, 0, 0, 0]
    }

    static func load(from folder: URL) -> [SystemCursor] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return files.filter { $0.lastPathComponent == "cursor.pdf" }.sorted { $0.path < $1.path }.compactMap(SystemCursor.init(pdf:))
    }

    /// The installed cursor whose drawing, at the stored image's density, reproduces its pixels exactly.
    static func matching(_ stored: CGImage, pixelsPerPoint: Double, hotspot: CGPoint, among cursors: [SystemCursor]) -> SystemCursor? {
        let storedPixels = rgba(stored)
        return cursors.first { cursor in
            cursor.hotspot == hotspot
                && Int((cursor.size.width * pixelsPerPoint).rounded()) == stored.width
                && Int((cursor.size.height * pixelsPerPoint).rounded()) == stored.height
                && cursor.image(pixelsPerPoint: CGFloat(pixelsPerPoint)).map(rgba) == storedPixels
        }
    }

    func image(pixelsPerPoint scale: CGFloat) -> CGImage? {
        guard let page = CGPDFDocument(pdf as CFURL)?.page(at: 1),
              let context = CGContext(
                  data: nil, width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()),
                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.setShadow(
            offset: CGSize(width: shadowOffset.width * scale, height: shadowOffset.height * scale),
            blur: shadowBlur * scale,
            color: CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: shadowColor)
        )
        // One shadow under the whole drawing, not one per path: that is how NSCursor builds its bitmaps, and it matches
        // `pointingHand`'s 64×64 exactly where per-path shadows were off by up to 37 alpha.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.scaleBy(x: scale, y: scale)
        context.drawPDFPage(page)
        context.endTransparencyLayer()
        return context.makeImage()
    }

    private static func rgba(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}
