import CoreGraphics
import Foundation

/// Maps a dock slider's position, 0 to 1, onto a size in points or an opacity. Either way every stretch of the slider
/// changes the look as much.
struct SliderScale: Sendable {
    enum Measure: Sendable {
        /// In points, on a geometric scale.
        case size
        /// From 0 to 1, on a linear scale: the shade is composited in sRGB-encoded values, which track how light a
        /// color looks, so even steps of opacity already look even.
        case opacity
    }

    var measure: Measure = .size
    let lightest: CGFloat
    let heaviest: CGFloat
    let standard: Double

    /// How hard a blur or pixelate hides what's under it. Each third of the slider doubles the size (6, 12, 24, 48 pt).
    static let obscuring = SliderScale(
        lightest: 6,
        // Past the 28 pt line the text tool writes, so even the biggest text on a capture turns into one block.
        heaviest: 48,
        // 12 pt, the size before the slider existed: just under the 13 pt system font (`NSFont.systemFontSize`),
        // so a glyph turns into one smear or one block.
        standard: 1.0 / 3
    )

    /// An arrow's line width. Each half of the slider triples it (2, 6, 18 pt).
    static let arrowThickness = SliderScale(
        lightest: 2,
        heaviest: 18,
        // 6 pt, the width before the slider existed: about half the cursor's width, measured against the cursor in the
        // reference arrow the redesign copies.
        standard: 0.5
    )

    /// How dark a spotlight makes everything outside it: white lands at 230 at the lightest, 128 by default, 26 at the darkest.
    static let overlay = SliderScale(
        measure: .opacity,
        // Light enough that the spotlight only hints, dark enough that the rest still shows its layout.
        lightest: 0.1,
        heaviest: 0.9,
        // 0.5, the shade before the slider existed.
        standard: 0.5
    )

    /// The value at `level`; `pixelsPerPoint` turns a size into image pixels and leaves an opacity alone.
    func value(at level: Double, pixelsPerPoint: CGFloat) -> CGFloat {
        let level = CGFloat(min(max(level, 0), 1))
        return switch measure {
        case .size: lightest * pow(heaviest / lightest, level) * pixelsPerPoint
        case .opacity: lightest + (heaviest - lightest) * level
        }
    }

    func level(of value: CGFloat, pixelsPerPoint: CGFloat) -> Double {
        let level = switch measure {
        case .size: log(value / pixelsPerPoint / lightest) / log(heaviest / lightest)
        case .opacity: (value - lightest) / (heaviest - lightest)
        }
        return min(max(Double(level), 0), 1)
    }
}
