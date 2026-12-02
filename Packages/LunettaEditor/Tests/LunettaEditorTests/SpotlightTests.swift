import CoreGraphics
import Foundation
import Testing
@testable import LunettaEditor

@MainActor
struct SpotlightTests {
    let base = solidImage(width: 200, height: 100)

    private func spotlight(_ rect: CGRect, shade: CGFloat = 0.5) -> Annotation {
        Annotation(kind: .spotlight(shade: shade), start: rect.origin, end: CGPoint(x: rect.maxX, y: rect.maxY), lineWidth: 4)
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
        #expect(drawn.kind == .spotlight(shade: SliderScale.overlay.standard))
        #expect(drawn.bounds == CGRect(x: 20, y: 20, width: 60, height: 40))
    }

    @Test func eachHalfOfTheOverlaySliderStepsTheShadeEvenly() {
        let shades = [0, 0.5, 1].map { SliderScale.overlay.value(at: $0, pixelsPerPoint: 2) }
        for (shade, expected) in zip(shades, [0.1, 0.5, 0.9] as [CGFloat]) {
            #expect(abs(shade - expected) < 0.0001, "shade \(shade), expected \(expected)")
        }
        for level in [0, 0.25, 0.5, 0.9, 1] {
            let shade = SliderScale.overlay.value(at: level, pixelsPerPoint: 2)
            #expect(abs(SliderScale.overlay.level(of: shade, pixelsPerPoint: 2) - level) < 0.0001)
        }
    }

    @Test(arguments: [(CGFloat(0.1), 230), (0.9, 26)])
    func theShadeSetsHowDarkTheRestGets(shade: CGFloat, expected: Int) throws {
        let pixels = try Pixels(#require(AnnotationRenderer.flatten(base, [spotlight(CGRect(x: 40, y: 20, width: 80, height: 60), shade: shade)])))
        let outside = pixels.rgb(x: 10, y: 10)
        #expect(abs(outside.r - expected) <= 2, "white under a \(shade) shade landed at \(outside.r)")
        #expect(pixels.isWhite(x: 80, y: 50))
    }

    @Test func changingOneSpotlightsOverlayChangesTheSharedShadeInOneUndoStep() {
        let document = AnnotationDocument(base: base)
        let first = spotlight(CGRect(x: 10, y: 10, width: 40, height: 40))
        let second = spotlight(CGRect(x: 100, y: 10, width: 40, height: 40))
        document.add(first)
        document.add(second)
        document.setSliderValue(second.id, 0.8)
        #expect(document.annotations.map(\.kind) == [.spotlight(shade: 0.8), .spotlight(shade: 0.8)])
        #expect(document.undoManager.undoActionName == "Change Spotlight Overlay")
        document.undoManager.undo()
        #expect(document.annotations.map(\.kind) == [.spotlight(shade: 0.5), .spotlight(shade: 0.5)])
    }

    @Test func theSpotlightToolDrawsAtTheChosenOverlay() throws {
        let harness = CanvasHarness()
        harness.canvas.tool = .spotlight
        #expect(harness.canvas.sliderTarget?.level == SliderScale.overlay.standard)
        harness.canvas.setSliderLevel(1, committing: true)
        #expect(!harness.document.undoManager.canUndo, "an overlay for the first spotlight isn't an edit")
        harness.drag(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 80, y: 60))
        let drawn = try #require(harness.document.annotations.first)
        #expect(drawn.kind == .spotlight(shade: SliderScale.overlay.value(at: 1, pixelsPerPoint: 1)))
    }

    /// The shade is one for the whole capture, so the slider shows and sets it even with nothing selected.
    @Test func theSpotlightToolsSliderSetsTheShadeAlreadyOnTheCapture() throws {
        let harness = CanvasHarness()
        let existing = spotlight(CGRect(x: 10, y: 10, width: 40, height: 40), shade: 0.9)
        harness.document.add(existing)
        harness.canvas.tool = .spotlight
        #expect(harness.canvas.selectedID == nil)
        #expect(harness.canvas.sliderTarget?.level == 1)

        harness.canvas.setSliderLevel(0.5, committing: false)
        #expect(harness.document.annotation(existing.id)?.kind == .spotlight(shade: 0.9), "a drag in progress wrote to the document")
        harness.canvas.setSliderLevel(0, committing: true)
        #expect(harness.document.annotation(existing.id)?.kind == .spotlight(shade: 0.1))

        harness.drag(from: CGPoint(x: 100, y: 20), to: CGPoint(x: 160, y: 60))
        #expect(harness.document.annotations.last?.kind == .spotlight(shade: 0.1), "a new spotlight takes the shade already there")
    }
}
