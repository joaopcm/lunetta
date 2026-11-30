import Foundation
import Testing
@testable import LunettaCore

private func segment(start: Double, end: Double, level: Double, spot: CGPoint = CGPoint(x: 0.5, y: 0.5), follow: ZoomFollow = .lockedThenPans) -> ZoomSegment {
    ZoomSegment(id: UUID(), start: start, end: end, level: level, spot: spot, follow: follow)
}

private func scene(pointer: CGPoint? = nil) -> ZoomScene {
    ZoomScene(region: CGRect(x: 0, y: 0, width: 1000, height: 500), pointer: pointer)
}

private extension CGFloat {
    func isClose(to other: CGFloat) -> Bool { abs(self - other) < 1e-3 }
}

private extension CGRect {
    func isClose(to other: CGRect) -> Bool {
        minX.isClose(to: other.minX) && minY.isClose(to: other.minY) && width.isClose(to: other.width) && height.isClose(to: other.height)
    }
}

struct ZoomPathTests {
    @Test func noZoomsIsTheWholeRegion() {
        #expect(ZoomPath(zooms: [], frameRate: 60) { _ in scene() }.visibleRect(at: 3) == ZoomPath.whole)
    }

    @Test func aLockedZoomHoldsItsSpotAtItsLevel() {
        let zoom = segment(start: 1, end: 4, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)
        let path = ZoomPath(zooms: [zoom], frameRate: 60) { _ in scene(pointer: CGPoint(x: 990, y: 10)) }
        #expect(path.visibleRect(at: 2.5).isClose(to: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)))
    }

    @Test func itEasesInAndOut() {
        let path = ZoomPath(zooms: [segment(start: 1, end: 4, level: 2)], frameRate: 60) { _ in scene() }
        #expect(path.visibleRect(at: 1) == ZoomPath.whole)
        #expect(path.visibleRect(at: 1.3).width < 1 && path.visibleRect(at: 1.3).width > 0.5)
        #expect(path.visibleRect(at: 1.6).width.isClose(to: 0.5))
        #expect(path.visibleRect(at: 4) == ZoomPath.whole)
    }

    @Test func lockedThenPansStaysStillWhileThePointerIsInsideTheMargin() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2, spot: CGPoint(x: 0.5, y: 0.5))], frameRate: 60) { t in
            scene(pointer: CGPoint(x: 500 + 20 * t, y: 250))
        }
        #expect(path.visibleRect(at: 2).midX.isClose(to: path.visibleRect(at: 5).midX))
    }

    @Test func lockedThenPansGlidesWhenThePointerNearsTheEdge() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2, spot: CGPoint(x: 0.3, y: 0.5))], frameRate: 60) { t in
            scene(pointer: CGPoint(x: t < 3 ? 300 : 700, y: 250))
        }
        let before = path.visibleRect(at: 2.9), after = path.visibleRect(at: 6)
        #expect(after.midX > before.midX)
        #expect(after.insetBy(dx: 0.15 * after.width - 1e-3, dy: 0).contains(CGPoint(x: 0.7, y: 0.5)))
    }

    @Test func theRectNeverLeavesTheRegion() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 3, spot: CGPoint(x: 0.99, y: 0.01))], frameRate: 60) { _ in
            scene(pointer: CGPoint(x: 1000, y: 0))
        }
        for t in stride(from: 0.0, through: 10, by: 0.1) { #expect(ZoomPath.whole.contains(path.visibleRect(at: t)), "t=\(t) \(path.visibleRect(at: t))") }
    }

    @Test func aSpotStaysOnTheWindowWhenItMoves() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)], frameRate: 60) { t in
            ZoomScene(region: CGRect(x: 100 * t, y: 0, width: 1000, height: 500), pointer: nil)
        }
        #expect(path.visibleRect(at: 2).isClose(to: path.visibleRect(at: 8)))
    }

    @Test func aPannedSpotStaysOnTheWindowWhenItMoves() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2)], frameRate: 60) { t in
            ZoomScene(region: CGRect(x: 100 * t, y: 0, width: 1000, height: 500), pointer: CGPoint(x: 100 * t + 500, y: 250))
        }
        #expect(path.visibleRect(at: 2).isClose(to: path.visibleRect(at: 8)))
    }

    @Test func closeZoomsGlideWithoutZoomingOut() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 3, level: 2), segment(start: 3.5, end: 6, level: 2, spot: CGPoint(x: 0.7, y: 0.5))], frameRate: 60) { _ in scene() }
        #expect(path.visibleRect(at: 3.25).width < 0.75)
    }

    @Test func farZoomsReturnToTheWholeRegionBetween() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 3, level: 2), segment(start: 5, end: 8, level: 2)], frameRate: 60) { _ in scene() }
        #expect(path.visibleRect(at: 4) == ZoomPath.whole)
    }

    @Test func aMissingPointerHoldsTheLastCentre() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2, spot: CGPoint(x: 0.3, y: 0.5))], frameRate: 60) { t in
            scene(pointer: t < 3 ? CGPoint(x: 700, y: 250) : nil)
        }
        #expect(path.visibleRect(at: 6).midX.isClose(to: path.visibleRect(at: 9).midX))
        #expect(path.visibleRect(at: 6).midX > 0.3)
    }

    @Test func computingTenMinutesOfZoomsIsCheap() {
        let zooms = stride(from: 0.0, to: 600, by: 10).map { segment(start: $0, end: $0 + 6, level: 2) }
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = ZoomPath(zooms: zooms, frameRate: 60) { t in scene(pointer: CGPoint(x: 500 + 300 * sin(t), y: 250)) } }
        #expect(elapsed < .milliseconds(50), "\(elapsed)")
    }
}
