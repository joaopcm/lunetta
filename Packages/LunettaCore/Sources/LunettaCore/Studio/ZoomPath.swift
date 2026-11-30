import Foundation

public struct ZoomScene: Sendable {
    public var region: CGRect
    public var pointer: CGPoint?

    public init(region: CGRect, pointer: CGPoint?) {
        self.region = region
        self.pointer = pointer
    }

    var normalizedPointer: CGPoint? {
        guard let pointer, region.width > 0, region.height > 0 else { return nil }
        return CGPoint(x: (pointer.x - region.minX) / region.width, y: (pointer.y - region.minY) / region.height)
    }
}

public struct ZoomTuning: Sendable, Equatable {
    public let transition: Double
    public let edgeMargin: Double
    public let panTimeConstant: Double

    public static let standard = ZoomTuning()

    public init(transition: Double = 0.6, edgeMargin: Double = 0.15, panTimeConstant: Double = 0.3) {
        if let problem = Self.problem(transition: transition, edgeMargin: edgeMargin, panTimeConstant: panTimeConstant) {
            preconditionFailure(problem)
        }
        self.transition = transition
        self.edgeMargin = edgeMargin
        self.panTimeConstant = panTimeConstant
    }

    static func problem(transition: Double, edgeMargin: Double, panTimeConstant: Double) -> String? {
        if !(transition > 0) { return "ZoomTuning.transition must be > 0, got \(transition)." }
        if !(0..<0.5).contains(edgeMargin) { return "ZoomTuning.edgeMargin must be in 0..<0.5 to leave the camera room to pan, got \(edgeMargin)." }
        if !(panTimeConstant > 0) { return "ZoomTuning.panTimeConstant must be > 0, got \(panTimeConstant)." }
        return nil
    }
}

public struct ZoomPath: Sendable {
    public static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    private struct Track: Sendable {
        var start: Double
        var end: Double
        var holdStart: Double
        var holdEnd: Double
        var size: Double
        var step: Double
        var centres: [CGPoint]
        var glidesToNext = false

        func centre(at t: Double) -> CGPoint {
            guard centres.count > 1 else { return centres[0] }
            let position = min(max((t - start) / step, 0), Double(centres.count - 1))
            let index = Int(position)
            guard index < centres.count - 1 else { return centres[index] }
            return lerp(centres[index], centres[index + 1], position - Double(index))
        }
    }

    private let tracks: [Track]

    public init(zooms: [ZoomSegment], duration: Double, frameRate: RecordingFrameRate, tuning: ZoomTuning = .standard, scene: (Double) -> ZoomScene) {
        precondition(duration.isFinite && duration >= 0, "ZoomPath needs the recording's untrimmed duration, finite and >= 0, to bound zooms; got \(duration).")
        let step = 1 / Double(frameRate.rawValue)
        var tracks = ZoomSegment.normalized(zooms, duration: duration).map { Self.track(for: $0, step: step, tuning: tuning, scene: scene) }
        for index in tracks.indices.dropLast() {
            tracks[index].glidesToNext = tracks[index + 1].start - tracks[index].end < 2 * tuning.transition
        }
        self.tracks = tracks
    }

    public func visibleRect(at t: Double) -> CGRect {
        guard let index = tracks.lastIndex(where: { $0.start <= t }) else { return Self.whole }
        let track = tracks[index]
        if t < track.holdStart {
            if index > 0, tracks[index - 1].glidesToNext { return glide(from: tracks[index - 1], to: track, at: t) }
            return Self.ease(from: Self.whole, to: held(track, at: t), progress: (t - track.start) / (track.holdStart - track.start))
        }
        if t <= track.holdEnd { return held(track, at: t) }
        if track.glidesToNext { return glide(from: track, to: tracks[index + 1], at: t) }
        guard t < track.end else { return Self.whole }
        return Self.ease(from: held(track, at: t), to: Self.whole, progress: (t - track.holdEnd) / (track.end - track.holdEnd))
    }

    private func held(_ track: Track, at t: Double) -> CGRect {
        Self.rect(centre: track.centre(at: t), size: track.size)
    }

    private func glide(from previous: Track, to next: Track, at t: Double) -> CGRect {
        Self.ease(
            from: held(previous, at: t),
            to: held(next, at: t),
            progress: (t - previous.holdEnd) / (next.holdStart - previous.holdEnd)
        )
    }

    private static func track(for zoom: ZoomSegment, step: Double, tuning: ZoomTuning, scene: (Double) -> ZoomScene) -> Track {
        let size = 1 / zoom.level
        let transition = min(tuning.transition, (zoom.end - zoom.start) / 2)
        var target = clampedCentre(zoom.spot, size: size)
        var centres = [target]
        if zoom.follow == .lockedThenPans {
            let omega = 1 / tuning.panTimeConstant
            let inner = size / 2 - tuning.edgeMargin * size
            var centre = target
            var velocity = CGPoint.zero
            var pointerHasEnteredView = false
            let steps = Int(((zoom.end - zoom.start) / step).rounded(.up))
            centres.reserveCapacity(steps + 1)
            for k in stride(from: 1, through: steps, by: 1) {
                if let pointer = scene(zoom.start + Double(k) * step).normalizedPointer {
                    pointerHasEnteredView = pointerHasEnteredView || rect(centre: centre, size: size).containsInclusive(pointer)
                    if pointerHasEnteredView {
                        target.x += overshoot(of: pointer.x, around: target.x, halfWidth: inner)
                        target.y += overshoot(of: pointer.y, around: target.y, halfWidth: inner)
                        target = clampedCentre(target, size: size)
                    }
                }
                spring(&centre.x, &velocity.x, toward: target.x, omega: omega, dt: step)
                spring(&centre.y, &velocity.y, toward: target.y, omega: omega, dt: step)
                centres.append(centre)
            }
        }
        return Track(
            start: zoom.start,
            end: zoom.end,
            holdStart: zoom.start + transition,
            holdEnd: zoom.end - transition,
            size: size,
            step: step,
            centres: centres
        )
    }

    private static func overshoot(of value: Double, around centre: Double, halfWidth: Double) -> Double {
        if value > centre + halfWidth { return value - (centre + halfWidth) }
        if value < centre - halfWidth { return value - (centre - halfWidth) }
        return 0
    }

    private static func spring(_ x: inout CGFloat, _ v: inout CGFloat, toward goal: CGFloat, omega: Double, dt: Double) {
        let offset = x - goal
        let decay = exp(-omega * dt)
        let k = v + omega * offset
        x = goal + (offset + k * dt) * decay
        v = (v - omega * k * dt) * decay
    }

    private static func clampedCentre(_ centre: CGPoint, size: Double) -> CGPoint {
        CGPoint(x: min(max(centre.x, size / 2), 1 - size / 2), y: min(max(centre.y, size / 2), 1 - size / 2))
    }

    private static func rect(centre: CGPoint, size: Double) -> CGRect {
        let x = min(max(centre.x - size / 2, 0), 1 - size)
        let y = min(max(centre.y - size / 2, 0), 1 - size)
        return CGRect(x: x, y: y, width: size, height: size)
    }

    private static func ease(from a: CGRect, to b: CGRect, progress: Double) -> CGRect {
        let u = min(max(progress, 0), 1)
        let eased = u * u * (3 - 2 * u)
        let size = a.width * (1 - eased) + b.width * eased
        return rect(centre: lerp(CGPoint(x: a.midX, y: a.midY), CGPoint(x: b.midX, y: b.midY), eased), size: size)
    }
}

private extension CGRect {
    func containsInclusive(_ point: CGPoint) -> Bool {
        (minX...maxX).contains(point.x) && (minY...maxY).contains(point.y)
    }
}

private func lerp(_ a: CGPoint, _ b: CGPoint, _ u: Double) -> CGPoint {
    CGPoint(x: a.x * (1 - u) + b.x * u, y: a.y * (1 - u) + b.y * u)
}
