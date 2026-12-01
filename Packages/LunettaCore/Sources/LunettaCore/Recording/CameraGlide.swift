import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// How the camera keeps moving after a fast drag lets go: it slows down like a flicked scroll view and bounces back
/// off the edges of the area it may sit in. A drag that ends slowly, or at rest, leaves it where it was dropped.
public struct CameraGlide: Equatable, Sendable {
    /// UIKit's `UIScrollView.DecelerationRate.fast`, 0.99 of the speed kept per millisecond: a fling covers about a
    /// tenth of a second's worth of its release speed, a short slide rather than a scroll view's long coast.
    public static let friction = -log(0.99) * 1000
    /// Only the speed past this glides, so a slow drop stays put and a release just past it slides a hair, not a jump.
    public static let minimumSpeed: CGFloat = 400
    /// The share of its speed the camera keeps off a wall, so it comes back a little instead of sticking or ricocheting.
    public static let bounce: CGFloat = 0.3
    /// Half a point, one pixel on a 2x display: less glide than that left to go can't be seen.
    public static let restDistance: CGFloat = 0.5

    public private(set) var frame: CGRect
    public private(set) var velocity: CGPoint
    private let room: CGRect

    /// Nil when the release was too slow to glide. `velocity` is in points per second.
    public init?(frame: CGRect, velocity: CGPoint, within region: CGRect) {
        let speed = hypot(velocity.x, velocity.y)
        guard speed > Self.minimumSpeed else { return nil }
        let kept = (speed - Self.minimumSpeed) / speed
        self.frame = frame
        self.velocity = CGPoint(x: velocity.x * kept, y: velocity.y * kept)
        room = CGRect(x: region.minX, y: region.minY, width: max(region.width - frame.width, 0), height: max(region.height - frame.height, 0))
        if isResting { return nil }
    }

    public var isResting: Bool {
        hypot(velocity.x, velocity.y) / CGFloat(Self.friction) < Self.restDistance
    }

    public mutating func advance(by seconds: Double) {
        let kept = CGFloat(exp(-Self.friction * seconds))
        let travel = (1 - kept) / CGFloat(Self.friction)
        let x = Self.bounced(frame.minX + velocity.x * travel, speed: velocity.x * kept, within: room.minX...room.maxX)
        let y = Self.bounced(frame.minY + velocity.y * travel, speed: velocity.y * kept, within: room.minY...room.maxY)
        frame.origin = CGPoint(x: x.position, y: y.position)
        velocity = CGPoint(x: x.speed, y: y.speed)
    }

    private static func bounced(_ position: CGFloat, speed: CGFloat, within range: ClosedRange<CGFloat>) -> (position: CGFloat, speed: CGFloat) {
        if position > range.upperBound {
            return (max(range.upperBound - (position - range.upperBound) * bounce, range.lowerBound), -abs(speed) * bounce)
        }
        if position < range.lowerBound {
            return (min(range.lowerBound + (range.lowerBound - position) * bounce, range.upperBound), abs(speed) * bounce)
        }
        return (position, speed)
    }
}

/// The pointer's speed when a drag lets go, from where it went in the last moments before.
public struct PointerVelocity: Sendable {
    /// Android's `VelocityTracker` horizon (`HORIZON`, 100 ms): older movement says little about the release.
    public static let horizon: TimeInterval = 0.1
    /// Android's `VelocityTracker.ASSUME_POINTER_STOPPED_TIME` (40 ms): a mouse sends no events while it's still, so a
    /// release that long after the last move was a release at rest.
    public static let stoppedAfter: TimeInterval = 0.04

    private var samples: [Sample] = []

    private struct Sample: Sendable {
        let point: CGPoint
        let time: TimeInterval
    }

    public init() {}

    public mutating func add(_ point: CGPoint, at time: TimeInterval) {
        samples.append(Sample(point: point, time: time))
        samples.removeAll { time - $0.time > Self.horizon }
    }

    /// Points per second, zero when the pointer had stopped or there's too little movement to tell.
    public func velocity(releasedAt time: TimeInterval) -> CGPoint {
        guard let first = samples.first, let last = samples.last, last.time > first.time, time - last.time <= Self.stoppedAfter else { return .zero }
        let elapsed = CGFloat(last.time - first.time)
        return CGPoint(x: (last.point.x - first.point.x) / elapsed, y: (last.point.y - first.point.y) / elapsed)
    }
}
