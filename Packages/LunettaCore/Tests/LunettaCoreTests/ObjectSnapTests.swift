import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Testing
@testable import LunettaCore

private struct Canvas {
    let width: Int
    let height: Int
    var rgba: [UInt8]

    init(width: Int, height: Int, fill: UInt8) {
        self.width = width
        self.height = height
        rgba = [UInt8](repeating: 255, count: width * height * 4)
        paint(CGRect(x: 0, y: 0, width: width, height: height), gray: fill)
    }

    mutating func paint(_ rect: CGRect, gray: UInt8) {
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                let offset = (y * width + x) * 4
                rgba[offset] = gray
                rgba[offset + 1] = gray
                rgba[offset + 2] = gray
            }
        }
    }

    func object(sensitivity: Int) -> CGRect? {
        ObjectSnap.object(rgba: rgba, width: width, height: height, sensitivity: sensitivity)
    }
}

@Test func thresholdHalvesEachStepFrom128To1() {
    #expect(ObjectSnap.sensitivities.map(ObjectSnap.threshold(sensitivity:)) == [128, 64, 32, 16, 8, 4, 2, 1])
    #expect(ObjectSnap.threshold(sensitivity: 0) == 128)
    #expect(ObjectSnap.threshold(sensitivity: 99) == 1)
}

@Test func findsTheButtonOnAPlainBackground() {
    var canvas = Canvas(width: 40, height: 30, fill: 30)
    canvas.paint(CGRect(x: 8, y: 5, width: 20, height: 10), gray: 90)
    #expect(canvas.object(sensitivity: ObjectSnap.defaultSensitivity) == CGRect(x: 8, y: 5, width: 20, height: 10))
}

@Test func lowerSensitivityDropsTheFaintShadowAndKeepsTheButton() {
    var canvas = Canvas(width: 40, height: 30, fill: 30)
    canvas.paint(CGRect(x: 6, y: 3, width: 24, height: 14), gray: 34)
    canvas.paint(CGRect(x: 8, y: 5, width: 20, height: 10), gray: 200)
    #expect(canvas.object(sensitivity: 7) == CGRect(x: 6, y: 3, width: 24, height: 14))
    #expect(canvas.object(sensitivity: 2) == CGRect(x: 8, y: 5, width: 20, height: 10))
}

@Test func uniformSelectionHasNoObject() {
    #expect(Canvas(width: 10, height: 10, fill: 128).object(sensitivity: 8) == nil)
}

@Test func nothingStrongEnoughHasNoObject() {
    var canvas = Canvas(width: 10, height: 10, fill: 100)
    canvas.paint(CGRect(x: 3, y: 3, width: 2, height: 2), gray: 110)
    #expect(canvas.object(sensitivity: 1) == nil)
    #expect(canvas.object(sensitivity: 5) == CGRect(x: 3, y: 3, width: 2, height: 2))
}

@Test func backgroundIsWhatMostEdgePixelsShareEvenWhenTheObjectTouchesAnEdge() {
    var canvas = Canvas(width: 20, height: 20, fill: 0)
    canvas.paint(CGRect(x: 0, y: 4, width: 6, height: 6), gray: 255)
    #expect(canvas.object(sensitivity: ObjectSnap.defaultSensitivity) == CGRect(x: 0, y: 4, width: 6, height: 6))
}

@Test func objectSpansEveryPixelThatStandsOut() {
    var canvas = Canvas(width: 30, height: 30, fill: 255)
    canvas.paint(CGRect(x: 4, y: 20, width: 2, height: 2), gray: 0)
    canvas.paint(CGRect(x: 22, y: 6, width: 3, height: 1), gray: 0)
    #expect(canvas.object(sensitivity: ObjectSnap.defaultSensitivity) == CGRect(x: 4, y: 6, width: 21, height: 16))
}

@Test func singlePixelSelectionHasNoObject() {
    #expect(Canvas(width: 1, height: 1, fill: 0).object(sensitivity: 8) == nil)
}

@Test func selectionOfTheBoxCropsBackToTheSamePixels() throws {
    let retina = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), scale: 2)
    let left = DisplayInfo(id: 2, frame: CGRect(x: -1920, y: -200, width: 1920, height: 1080), scale: 1)
    for display in [retina, left] {
        let pixelRect = CGRect(x: 200, y: 120, width: 400, height: 300)
        let box = CGRect(x: 13, y: 7, width: 101, height: 33)
        let selection = ObjectSnap.selection(of: box, in: pixelRect, on: display)
        let source = try #require(DisplayGeometry.sourceRect(for: selection, on: display))
        #expect(DisplayGeometry.pixelRect(of: source, on: display) == box.offsetBy(dx: pixelRect.minX, dy: pixelRect.minY))
    }
}
