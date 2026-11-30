import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Where a scrolling capture's live thumbnail sits, in AppKit coordinates (y up).
public enum ScrollingThumbnailGeometry {
    public enum Side: Equatable { case right, left, inside }

    /// Right of the area, else left of it when the screen ends first. A card that fits on neither side goes inside the
    /// area's bottom-right corner: it is capture chrome, so it covers the page on screen but not in the capture.
    public static func side(width: CGFloat, area: CGRect, visible: CGRect, gap: CGFloat) -> Side {
        if area.maxX + gap + width <= visible.maxX - gap { return .right }
        if area.minX - gap - width >= visible.minX + gap { return .left }
        return .inside
    }

    /// Beside the area the card grows up to the area's top; inside it, to half its height, so most of the page stays
    /// in view.
    public static func maxHeight(side: Side, area: CGRect, visible: CGRect, gap: CGFloat) -> CGFloat {
        let height = min(area.height, visible.height - 2 * gap)
        return side == .inside ? height / 2 : height
    }

    /// Bottom edge level with the area's, raised to stay on screen.
    public static func frame(size: CGSize, side: Side, area: CGRect, visible: CGRect, gap: CGFloat) -> CGRect {
        let x = switch side {
        case .right: area.maxX + gap
        case .left: area.minX - gap - size.width
        case .inside: min(area.maxX, visible.maxX) - gap - size.width
        }
        let bottom = side == .inside ? max(area.minY, visible.minY) + gap : max(area.minY, visible.minY + gap)
        let y = min(bottom, visible.maxY - gap - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}
