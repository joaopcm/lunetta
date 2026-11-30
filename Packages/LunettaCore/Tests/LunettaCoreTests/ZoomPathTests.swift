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
    func isClose(to other: CGFloat) -> Bool { (self - other).magnitude < 1e-3 }
}

private extension CGRect {
    func isClose(to other: CGRect) -> Bool {
        minX.isClose(to: other.minX) && minY.isClose(to: other.minY) && width.isClose(to: other.width) && height.isClose(to: other.height)
    }
}

struct ZoomPathTests {
    @Test func noZoomsIsTheWholeRegion() {
        #expect(ZoomPath(zooms: [], duration: 600, frameRate: .sixty) { _ in scene() }.visibleRect(at: 3) == ZoomPath.whole)
    }

    @Test func aLockedZoomHoldsItsSpotAtItsLevel() {
        let zoom = segment(start: 1, end: 4, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)
        let path = ZoomPath(zooms: [zoom], duration: 600, frameRate: .sixty) { _ in scene(pointer: CGPoint(x: 990, y: 10)) }
        #expect(path.visibleRect(at: 2.5).isClose(to: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)))
    }

    @Test func itEasesInAndOut() {
        let path = ZoomPath(zooms: [segment(start: 1, end: 4, level: 2)], duration: 600, frameRate: .sixty) { _ in scene() }
        #expect(path.visibleRect(at: 1) == ZoomPath.whole)
        #expect(path.visibleRect(at: 1.3).width < 1 && path.visibleRect(at: 1.3).width > 0.5)
        #expect(path.visibleRect(at: 1.6).width.isClose(to: 0.5))
        #expect(path.visibleRect(at: 4) == ZoomPath.whole)
    }

    @Test func lockedThenPansStaysStillWhileThePointerIsInsideTheMargin() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2, spot: CGPoint(x: 0.5, y: 0.5))], duration: 600, frameRate: .sixty) { t in
            scene(pointer: CGPoint(x: 500 + 20 * t, y: 250))
        }
        #expect(path.visibleRect(at: 2).midX.isClose(to: path.visibleRect(at: 5).midX))
    }

    @Test func lockedThenPansGlidesWhenThePointerNearsTheEdge() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2, spot: CGPoint(x: 0.3, y: 0.5))], duration: 600, frameRate: .sixty) { t in
            scene(pointer: CGPoint(x: t < 3 ? 300 : 700, y: 250))
        }
        let before = path.visibleRect(at: 2.9), after = path.visibleRect(at: 6)
        #expect(after.midX > before.midX)
        #expect(after.insetBy(dx: 0.15 * after.width - 1e-3, dy: 0).contains(CGPoint(x: 0.7, y: 0.5)))
    }

    @Test func aPointerOutsideTheViewDoesNotMoveTheSpot() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2, spot: CGPoint(x: 0.25, y: 0.5))], duration: 600, frameRate: .sixty) { _ in
            scene(pointer: CGPoint(x: 950, y: 250))
        }
        for t in [0.6, 2, 9] { #expect(path.visibleRect(at: t).midX.isClose(to: 0.25), "t=\(t) \(path.visibleRect(at: t))") }
    }

    @Test func onceThePointerEntersTheViewItPansAsBefore() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2, spot: CGPoint(x: 0.25, y: 0.5))], duration: 600, frameRate: .sixty) { t in
            scene(pointer: CGPoint(x: t < 2 ? 950 : t < 4 ? 300 : 480, y: 250))
        }
        #expect(path.visibleRect(at: 7).midX > path.visibleRect(at: 3).midX)
    }

    @Test func theRectNeverLeavesTheRegion() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 3, spot: CGPoint(x: 0.99, y: 0.01))], duration: 600, frameRate: .sixty) { _ in
            scene(pointer: CGPoint(x: 1000, y: 0))
        }
        for t in stride(from: 0.0, through: 10, by: 0.1) { #expect(ZoomPath.whole.contains(path.visibleRect(at: t)), "t=\(t) \(path.visibleRect(at: t))") }
    }

    @Test func aSpotStaysOnTheWindowWhenItMoves() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)], duration: 600, frameRate: .sixty) { t in
            ZoomScene(region: CGRect(x: 100 * t, y: 0, width: 1000, height: 500), pointer: nil)
        }
        #expect(path.visibleRect(at: 2).isClose(to: path.visibleRect(at: 8)))
    }

    @Test func aPannedSpotStaysOnTheWindowWhenItMoves() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2)], duration: 600, frameRate: .sixty) { t in
            ZoomScene(region: CGRect(x: 100 * t, y: 0, width: 1000, height: 500), pointer: CGPoint(x: 100 * t + 500, y: 250))
        }
        #expect(path.visibleRect(at: 2).isClose(to: path.visibleRect(at: 8)))
    }

    @Test func closeZoomsGlideWithoutZoomingOut() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 3, level: 2), segment(start: 3.5, end: 6, level: 2, spot: CGPoint(x: 0.7, y: 0.5))], duration: 600, frameRate: .sixty) { _ in scene() }
        #expect(path.visibleRect(at: 3.25).width < 0.75)
    }

    @Test func farZoomsReturnToTheWholeRegionBetween() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 3, level: 2), segment(start: 5, end: 8, level: 2)], duration: 600, frameRate: .sixty) { _ in scene() }
        #expect(path.visibleRect(at: 4) == ZoomPath.whole)
    }

    @Test func aMissingPointerHoldsTheLastCentre() {
        let path = ZoomPath(zooms: [segment(start: 0, end: 10, level: 2, spot: CGPoint(x: 0.3, y: 0.5))], duration: 600, frameRate: .sixty) { t in
            scene(pointer: t < 1 ? CGPoint(x: 300, y: 250) : t < 3 ? CGPoint(x: 700, y: 250) : nil)
        }
        #expect(path.visibleRect(at: 6).midX.isClose(to: path.visibleRect(at: 9).midX))
        #expect(path.visibleRect(at: 6).midX > 0.3)
    }

    @Test func computingTenMinutesOfZoomsIsCheap() {
        let zooms = stride(from: 0.0, to: 600, by: 10).map { segment(start: $0, end: $0 + 6, level: 2) }
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = ZoomPath(zooms: zooms, duration: 600, frameRate: .sixty) { t in scene(pointer: CGPoint(x: 500 + 300 * sin(t), y: 250)) } }
        #expect(elapsed < .milliseconds(50), "\(elapsed)")
    }

    @Test func anEndFarPastTheRecordingIsCutAtItsDuration() {
        let path = ZoomPath(zooms: [segment(start: 2, end: 1e300, level: 2)], duration: 10, frameRate: .sixty) { _ in scene(pointer: CGPoint(x: 900, y: 250)) }
        #expect(path.visibleRect(at: 6).width.isClose(to: 0.5))
        #expect(path.visibleRect(at: 10) == ZoomPath.whole)
    }

    @Test func twoPathsFromTheSameProjectAgreeBitForBit() {
        let zooms = [segment(start: 1, end: 7, level: 2.5, spot: CGPoint(x: 0.2, y: 0.8)), segment(start: 7.5, end: 12, level: 1.75)]
        let frameRate = RecordingFrameRate.thirty
        let pointer: (Double) -> ZoomScene = { t in scene(pointer: CGPoint(x: 500 + 450 * sin(t * 1.7), y: 250 + 240 * cos(t))) }
        let preview = ZoomPath(zooms: zooms, duration: 12, frameRate: frameRate, scene: pointer)
        let export = ZoomPath(zooms: zooms, duration: 12, frameRate: frameRate, scene: pointer)
        for t in stride(from: 0.0, through: 12, by: 1.0 / 240) { #expect(preview.visibleRect(at: t) == export.visibleRect(at: t)) }
    }
}

struct ZoomTuningTests {
    @Test func theStandardTuningIsValid() {
        #expect(ZoomTuning.problem(transition: 0.6, edgeMargin: 0.15, panTimeConstant: 0.3) == nil)
    }

    @Test func aTransitionMustBePositive() throws {
        let problem = try #require(ZoomTuning.problem(transition: 0, edgeMargin: 0.15, panTimeConstant: 0.3))
        #expect(problem.contains("transition") && problem.contains("> 0") && problem.contains("got 0.0"))
    }

    @Test func anEdgeMarginMustLeaveRoomToPan() throws {
        let problem = try #require(ZoomTuning.problem(transition: 0.6, edgeMargin: 0.5, panTimeConstant: 0.3))
        #expect(problem.contains("edgeMargin") && problem.contains("0..<0.5") && problem.contains("got 0.5"))
        #expect(ZoomTuning.problem(transition: 0.6, edgeMargin: -0.1, panTimeConstant: 0.3) != nil)
    }

    @Test func aPanTimeConstantMustBePositive() throws {
        let problem = try #require(ZoomTuning.problem(transition: 0.6, edgeMargin: 0.15, panTimeConstant: 0))
        #expect(problem.contains("panTimeConstant") && problem.contains("> 0") && problem.contains("got 0.0"))
        #expect(ZoomTuning.problem(transition: 0.6, edgeMargin: 0.15, panTimeConstant: .nan) != nil)
    }
}
