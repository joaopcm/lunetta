import CoreGraphics
import LunettaCore

/// Finds Smart Snap's object in the frozen grabs. The drawn area's pixels are read once and kept, since every − and +
/// asks again about the same area.
@MainActor
final class SmartSnapper {
    private struct Area {
        let selection: CGRect
        let display: DisplayInfo
        let pixelRect: CGRect
        let rgba: [UInt8]
        let width: Int
        let height: Int
    }

    private let frozen: [FrozenDisplay]
    private var area: Area?

    init(frozen: [FrozenDisplay]) {
        self.frozen = frozen
    }

    /// The object's rect in global AppKit points; `selection` itself when nothing in it stands out.
    func object(in selection: CGRect, sensitivity: Int) -> CGRect {
        guard let area = pixels(of: selection),
              let box = ObjectSnap.object(rgba: area.rgba, width: area.width, height: area.height, sensitivity: sensitivity)
        else { return selection }
        return ObjectSnap.selection(of: box, in: area.pixelRect, on: area.display)
    }

    private func pixels(of selection: CGRect) -> Area? {
        if let area, area.selection == selection { return area }
        guard let display = DisplayGeometry.display(forSelection: selection, in: frozen.map(\.display)),
              let grab = frozen.first(where: { $0.display == display }),
              let source = DisplayGeometry.sourceRect(for: selection, on: display)
        else { return nil }
        let pixelRect = DisplayGeometry.pixelRect(of: source, on: display)
        guard let image = grab.image.cropping(to: pixelRect), let rgba = Self.rgba(of: image) else { return nil }
        let area = Area(selection: selection, display: display, pixelRect: pixelRect, rgba: rgba, width: image.width, height: image.height)
        self.area = area
        return area
    }

    private static func rgba(of image: CGImage) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return drawn ? pixels : nil
    }
}
