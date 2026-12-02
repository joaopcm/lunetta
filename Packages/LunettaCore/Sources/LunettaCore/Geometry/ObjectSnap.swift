import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Smart Snap: the box around whatever stands out from the background inside a selection.
public enum ObjectSnap {
    /// 1 takes only colors far from the background, 8 any color that differs at all.
    public static let sensitivities: ClosedRange<Int> = 1...8
    public static let defaultSensitivity = 4

    public static func clamp(_ sensitivity: Int) -> Int {
        min(max(sensitivity, sensitivities.lowerBound), sensitivities.upperBound)
    }

    /// The smallest channel difference from the background that counts as part of the object: 128 at sensitivity 1,
    /// halving each step down to 1 at 8, so every press moves the threshold far enough to change what's picked.
    public static func threshold(sensitivity: Int) -> Int {
        256 >> clamp(sensitivity)
    }

    /// `rgba` holds 4 bytes per pixel, row after row from the top; alpha is ignored, a screen grab is opaque. The
    /// background is the color most edge pixels share. Returns the box, in pixels from the top left, around every pixel
    /// whose red, green or blue is at least `threshold(sensitivity:)` away from it; nil when no pixel is.
    public static func object(rgba: [UInt8], width: Int, height: Int, sensitivity: Int) -> CGRect? {
        precondition(rgba.count == width * height * 4, "\(width) × \(height) RGBA needs \(width * height * 4) bytes, got \(rgba.count)")
        guard width > 0, height > 0 else { return nil }
        let threshold = threshold(sensitivity: sensitivity)
        return rgba.withUnsafeBufferPointer { pixels in
            let background = edgeColor(pixels, width: width, height: height)
            var (left, top, right, bottom) = (width, height, -1, -1)
            var offset = 0
            for y in 0..<height {
                for x in 0..<width {
                    let red = Int(pixels[offset]) - background.red
                    let green = Int(pixels[offset + 1]) - background.green
                    let blue = Int(pixels[offset + 2]) - background.blue
                    offset += 4
                    guard max(abs(red), abs(green), abs(blue)) >= threshold else { continue }
                    left = min(left, x)
                    right = max(right, x)
                    top = min(top, y)
                    bottom = y
                }
            }
            guard right >= 0 else { return nil }
            return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        }
    }

    /// The AppKit-global rect, in points, of `box` found in the grab of `pixelRect` (from `DisplayGeometry.pixelRect`).
    public static func selection(of box: CGRect, in pixelRect: CGRect, on display: DisplayInfo) -> CGRect {
        let scale = display.scale
        let size = CGSize(width: box.width / scale, height: box.height / scale)
        let left = (pixelRect.minX + box.minX) / scale
        let top = (pixelRect.minY + box.minY) / scale
        return CGRect(origin: CGPoint(x: display.frame.minX + left, y: display.frame.maxY - top - size.height), size: size)
    }

    /// Ties go to the darker packed value, so the same pixels always pick the same background.
    private static func edgeColor(_ pixels: UnsafeBufferPointer<UInt8>, width: Int, height: Int) -> (red: Int, green: Int, blue: Int) {
        var counts: [UInt32: Int] = [:]
        func count(_ x: Int, _ y: Int) {
            let offset = (y * width + x) * 4
            let color = UInt32(pixels[offset]) << 16 | UInt32(pixels[offset + 1]) << 8 | UInt32(pixels[offset + 2])
            counts[color, default: 0] += 1
        }
        for x in 0..<width {
            count(x, 0)
            if height > 1 { count(x, height - 1) }
        }
        for y in 1..<max(height - 1, 1) {
            count(0, y)
            if width > 1 { count(width - 1, y) }
        }
        let color = counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }!.key
        return (Int(color >> 16 & 0xFF), Int(color >> 8 & 0xFF), Int(color & 0xFF))
    }
}
