import CoreGraphics
import Foundation
import Testing
@testable import LunettaEditor

@MainActor
struct SpotlightTests {
    let base = solidImage(width: 200, height: 100)

    private func spotlight(_ rect: CGRect) -> Annotation {
        Annotation(kind: .spotlight, start: rect.origin, end: CGPoint(x: rect.maxX, y: rect.maxY), lineWidth: 4)
    }

    private func isDimmed(_ pixels: Pixels, x: Int, y: Int) -> Bool {
        let p = pixels.rgb(x: x, y: y)
        return (100...160).contains(p.r) && p.r == p.g && p.g == p.b
    }

    @Test func dimsEverythingButTheSpotlight() throws {
        let pixels = try Pixels(#require(AnnotationRenderer.flatten(base, [spotlight(CGRect(x: 40, y: 20, width: 80, height: 60))])))
        #expect(pixels.isWhite(x: 80, y: 50))
        #expect(isDimmed(pixels, x: 10, y: 10))
        #expect(isDimmed(pixels, x: 190, y: 90))
    }

    @Test func overlappingSpotlightsShareOneShade() throws {
        let pixels = try Pixels(#require(AnnotationRenderer.flatten(base, [
            spotlight(CGRect(x: 10, y: 10, width: 60, height: 60)),
            spotlight(CGRect(x: 40, y: 40, width: 60, height: 50)),
        ])))
        #expect(pixels.isWhite(x: 20, y: 20))
        #expect(pixels.isWhite(x: 55, y: 55), "the overlap")
        #expect(pixels.isWhite(x: 90, y: 80))
        #expect(isDimmed(pixels, x: 150, y: 50))
        #expect(isDimmed(pixels, x: 90, y: 20))
    }

    @Test func inkAboveTheSpotlightStaysBrightAndInkBelowDims() throws {
        let below = Annotation(kind: .rectangle, start: CGPoint(x: 130, y: 10), end: CGPoint(x: 160, y: 40), lineWidth: 4)
        let above = Annotation(kind: .rectangle, start: CGPoint(x: 160, y: 50), end: CGPoint(x: 190, y: 90), lineWidth: 4)
        let pixels = try Pixels(#require(AnnotationRenderer.flatten(base, [
            below, spotlight(CGRect(x: 10, y: 10, width: 60, height: 60)), above,
        ])))
        #expect(pixels.isInk(x: 160, y: 70))
        #expect(!pixels.isInk(x: 130, y: 25))
    }

    @Test func croppedExportKeepsTheShade() throws {
        let document = AnnotationDocument(base: base)
        document.add(spotlight(CGRect(x: 40, y: 20, width: 80, height: 60)))
        document.setCrop(CGRect(x: 20, y: 10, width: 120, height: 80))
        let pixels = try Pixels(#require(document.flattened()))
        #expect(isDimmed(pixels, x: 5, y: 5))
        #expect(pixels.isWhite(x: 60, y: 40))
    }

    @Test func theSpotlightToolDrawsASpotlightOverTheDraggedArea() throws {
        let harness = CanvasHarness()
        harness.canvas.tool = .spotlight
        harness.drag(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 80, y: 60))
        let drawn = try #require(harness.document.annotations.first)
        #expect(drawn.kind == .spotlight)
        #expect(drawn.bounds == CGRect(x: 20, y: 20, width: 60, height: 40))
    }
}
