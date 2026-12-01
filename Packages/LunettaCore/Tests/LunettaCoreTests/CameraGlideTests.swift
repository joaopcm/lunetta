import Foundation
import Testing
@testable import LunettaCore

struct CameraGlideTests {
    private let area = CGRect(x: 200, y: 100, width: 800, height: 600)
    private let bubble = CGRect(x: 500, y: 300, width: 200, height: 200)
    private let frameTime = 1.0 / 120

    private func settled(_ glide: CameraGlide, path: inout [CGRect]) -> CameraGlide {
        var glide = glide
        for _ in 0..<600 where !glide.isResting {
            glide.advance(by: frameTime)
            path.append(glide.frame)
        }
        return glide
    }

    @Test func aSlowReleaseLeavesTheCameraWhereItWasDropped() {
        #expect(CameraGlide(frame: bubble, velocity: CGPoint(x: 300, y: 200), within: area) == nil)
        #expect(CameraGlide(frame: bubble, velocity: .zero, within: area) == nil)
    }

    @Test func aFastReleaseSlidesOnInTheSameDirectionAndStops() throws {
        let glide = try #require(CameraGlide(frame: bubble, velocity: CGPoint(x: 1400, y: 0), within: area))
        var path: [CGRect] = []

        let rest = settled(glide, path: &path)

        #expect(rest.isResting)
        #expect(path.count < 120, "settles within a second, took \(path.count) frames")
        let slid = rest.frame.minX - bubble.minX
        let projected = (1400 - CameraGlide.minimumSpeed) / CGFloat(CameraGlide.friction)
        #expect(abs(slid - projected) < 1, "slid \(slid), projected \(projected)")
        #expect(rest.frame.minY == bubble.minY)
        #expect(zip(path, path.dropFirst()).allSatisfy { $1.minX >= $0.minX }, "never turns back short of a wall")
    }

    @Test func justPastTheMinimumSpeedSlidesOnlyAHair() throws {
        let glide = try #require(CameraGlide(frame: bubble, velocity: CGPoint(x: 0, y: CameraGlide.minimumSpeed + 50), within: area))
        var path: [CGRect] = []

        let rest = settled(glide, path: &path)

        #expect(rest.frame.minY - bubble.minY < 6, "\(rest.frame.minY - bubble.minY)")
    }

    @Test func aFlingAtAWallBouncesBackAndNeverLeavesTheArea() throws {
        let nearRight = CGRect(x: area.maxX - 240, y: 300, width: 200, height: 200)
        let glide = try #require(CameraGlide(frame: nearRight, velocity: CGPoint(x: 3000, y: 0), within: area))
        var path: [CGRect] = []

        let rest = settled(glide, path: &path)

        #expect(path.allSatisfy { area.contains($0) }, "\(path.filter { !area.contains($0) })")
        #expect(path.contains { $0.maxX == area.maxX || $0.maxX > area.maxX - 5 }, "reaches the wall")
        #expect(rest.frame.maxX < area.maxX - 5, "comes back off the wall, rests at \(rest.frame.maxX)")
        #expect(rest.isResting)
    }

    @Test func aCameraPressedIntoAWallBouncesOffIt() throws {
        let atBottom = CGRect(x: 500, y: area.minY, width: 200, height: 200)
        let glide = try #require(CameraGlide(frame: atBottom, velocity: CGPoint(x: 0, y: -2000), within: area))
        var path: [CGRect] = []

        let rest = settled(glide, path: &path)

        #expect(path.allSatisfy { $0.minY >= area.minY })
        #expect(rest.frame.minY > area.minY)
    }

    @Test func aCameraThatFillsTheAreaHasNowhereToGo() throws {
        let filling = CGRect(x: 0, y: 0, width: 300, height: 300)
        let glide = try #require(CameraGlide(frame: filling, velocity: CGPoint(x: 2000, y: 2000), within: filling))
        var path: [CGRect] = []

        _ = settled(glide, path: &path)

        #expect(path.allSatisfy { $0 == filling })
    }
}

struct PointerVelocityTests {
    @Test func itMeasuresTheLastHundredMilliseconds() {
        var tracker = PointerVelocity()
        tracker.add(CGPoint(x: 0, y: 0), at: 0)
        tracker.add(CGPoint(x: 0, y: 0), at: 0.5)
        tracker.add(CGPoint(x: 50, y: 0), at: 0.55)
        tracker.add(CGPoint(x: 100, y: -20), at: 0.6)

        let velocity = tracker.velocity(releasedAt: 0.61)

        #expect(abs(velocity.x - 1000) < 1e-6 && abs(velocity.y + 200) < 1e-6, "\(velocity)")
    }

    @Test func aReleaseAfterThePointerStoppedHasNoSpeed() {
        var tracker = PointerVelocity()
        tracker.add(CGPoint(x: 0, y: 0), at: 1)
        tracker.add(CGPoint(x: 100, y: 0), at: 1.05)

        #expect(tracker.velocity(releasedAt: 1.05 + PointerVelocity.stoppedAfter + 0.01) == .zero)
    }

    @Test func eventsWithoutTimeBetweenThemHaveNoSpeed() {
        var tracker = PointerVelocity()
        tracker.add(CGPoint(x: 0, y: 0), at: 0)
        tracker.add(CGPoint(x: 100, y: 0), at: 0)

        #expect(tracker.velocity(releasedAt: 0) == .zero)
    }
}
