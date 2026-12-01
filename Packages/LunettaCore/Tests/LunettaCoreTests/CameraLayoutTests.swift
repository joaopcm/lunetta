import Foundation
import Testing
@testable import LunettaCore

struct CameraLayoutTests {
    private func placed(_ center: CGPoint, height: Double, shape: CameraShape = .circle) -> CameraLayout {
        CameraLayout(placement: CameraPlacement(center: center, height: height), shape: shape, border: true)
    }

    @Test func heightRangeOnA3024By1964OutputIsCappedBy720Pixels() {
        let range = CameraLayout.heightRange(shape: .circle, output: PixelSize(width: 3024, height: 1964), pixelsPerPoint: 2)
        #expect(range.upperBound == 720.0 / 1964)
        #expect(range.lowerBound == 192.0 / 1964)
    }

    @Test func heightRangeOnAUHDOutput() {
        let range = CameraLayout.heightRange(shape: .circle, output: PixelSize(width: 3840, height: 2160), pixelsPerPoint: 1)
        #expect(range.upperBound == 720.0 / 2160)
    }

    @Test func aRectangleOnAPortraitOutputStaysInsideHalfTheWidth() {
        let range = CameraLayout.heightRange(shape: .roundedRectangle, output: PixelSize(width: 800, height: 1720), pixelsPerPoint: 2)
        #expect(range.upperBound * 1720 * 16 / 9 <= 400 + 1e-9)
        #expect(range.upperBound * 1720 <= 860)
    }

    @Test func aSquareOutputLimitsTheRectangleByWidth() {
        let range = CameraLayout.heightRange(shape: .roundedRectangle, output: PixelSize(width: 1000, height: 1000), pixelsPerPoint: 2)
        #expect(range.upperBound * 1000 * 16 / 9 <= 500 + 1e-9)
    }

    @Test func aTinyOutputNeverFormsAnInvertedRange() {
        for shape in CameraShape.allCases {
            let range = CameraLayout.heightRange(shape: shape, output: PixelSize(width: 200, height: 120), pixelsPerPoint: 2)
            #expect(range.lowerBound <= range.upperBound)
        }
    }

    @Test func normalizingClampsHeightThenKeepsTheShapeInside() throws {
        let output = PixelSize(width: 3024, height: 1964)
        let normalized = placed(CGPoint(x: 0.99, y: 0.01), height: 0.9, shape: .roundedRectangle).normalized(output: output, pixelsPerPoint: 2)
        let placement = try #require(normalized.placement)
        let upper = CameraLayout.heightRange(shape: .roundedRectangle, output: output, pixelsPerPoint: 2).upperBound
        #expect(placement.height == upper)
        let halfWidth = placement.height * 1964 * 16 / 9 / 3024 / 2
        #expect(placement.center.x + halfWidth <= 1 + 1e-12)
        #expect(placement.center.y - placement.height / 2 >= -1e-12)
    }

    @Test func aTooSmallPlacementGrowsToTheRecordingsSmallestBubble() {
        let normalized = placed(CGPoint(x: 0.5, y: 0.5), height: 0.001).normalized(output: PixelSize(width: 3024, height: 1964), pixelsPerPoint: 2)
        #expect(normalized.placement?.height == 192.0 / 1964)
    }

    @Test func followingLayoutsNormalizeToThemselves() {
        let following = CameraLayout(placement: nil, shape: .roundedSquare, border: false)
        #expect(following.normalized(output: PixelSize(width: 1920, height: 1080), pixelsPerPoint: 2) == following)
    }

    @Test func theRectangleIsTheCamerasOwnAspect() {
        #expect(CameraShape.roundedRectangle.aspect == 1280.0 / 720)
        #expect(CameraShape.circle.aspect == 1)
    }
}
