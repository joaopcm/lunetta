import Foundation

public struct CursorPath: Sendable {
    private struct Anchor: Sendable {
        let t: Double
        let point: CGPoint
    }

    private let log: CaptureEventLog
    private let span: ClosedRange<Double>
    private let step: Double
    private let catchUp: Double
    private let table: [CGPoint?]
    private let clicks: [Anchor]
    private let anchors: [Anchor]

    public init(log: CaptureEventLog, span: ClosedRange<Double>, smoothing: Double, frameRate: RecordingFrameRate, tuning: CursorTuning = .standard) {
        precondition(span.lowerBound.isFinite && span.upperBound.isFinite, "CursorPath needs a finite host-time span for the part; got \(span).")
        precondition((0...1).contains(smoothing), "CursorPath smoothing must be in 0...1, got \(smoothing).")
        self.log = log
        self.span = span
        step = 1 / Double(frameRate.rawValue)
        guard smoothing > 0 else {
            catchUp = 0
            table = []
            clicks = []
            anchors = []
            return
        }
        let timeConstant = smoothing * tuning.maxTimeConstant
        catchUp = tuning.catchUpTimeConstants * timeConstant
        clicks = log.clicks(in: span).map { Anchor(t: $0.t, point: $0.point) }
        let releases = log.releases(in: span).compactMap { t in log.pointer(at: t).map { Anchor(t: t, point: $0) } }
        anchors = (clicks + releases).sorted { $0.t < $1.t }
        table = Self.table(log: log, span: span, step: step, omega: 1 / timeConstant, teleport: tuning.teleportDistance, anchors: anchors)
    }

    public func pointer(at t: Double) -> CGPoint? {
        guard let raw = log.pointer(at: t) else { return nil }
        guard !table.isEmpty, span.contains(t) else { return raw }
        let next = Self.count(of: clicks, before: t)
        if next < clicks.count, clicks[next].t == t { return clicks[next].point }
        if log.buttonHeld(at: t) { return raw }
        let passed = Self.count(of: anchors, atOrBefore: t)
        let previous = passed > 0 ? anchors[passed - 1] : nil
        let base = spring(at: t, raw: raw, previous: previous)
        guard next < clicks.count else { return base }
        let click = clicks[next]
        let windowStart = max(click.t - catchUp, previous?.t ?? -.infinity)
        guard t > windowStart else { return base }
        let u = (t - windowStart) / (click.t - windowStart)
        return lerp(base, click.point, u * u * (3 - 2 * u))
    }

    private func spring(at t: Double, raw: CGPoint, previous: Anchor?) -> CGPoint {
        let position = (t - span.lowerBound) / step
        let index = min(Int(position), table.count - 1)
        guard index + 1 < table.count, let after = table[index + 1] else { return table[index] ?? raw }
        let sampleTime = span.lowerBound + Double(index) * step
        if let previous, previous.t >= sampleTime {
            let nextTime = span.lowerBound + Double(index + 1) * step
            return lerp(previous.point, after, (t - previous.t) / (nextTime - previous.t))
        }
        guard let before = table[index] else { return raw }
        return lerp(before, after, position - Double(index))
    }

    private static func count(of anchors: [Anchor], before t: Double) -> Int {
        anchors.partitioningIndex { $0.t >= t }
    }

    private static func count(of anchors: [Anchor], atOrBefore t: Double) -> Int {
        anchors.partitioningIndex { $0.t > t }
    }

    private static func table(log: CaptureEventLog, span: ClosedRange<Double>, step: Double, omega: Double, teleport: Double, anchors: [Anchor]) -> [CGPoint?] {
        let count = Int(((span.upperBound - span.lowerBound) / step).rounded(.up)) + 1
        var table: [CGPoint?] = []
        table.reserveCapacity(count)
        var position = CGPoint.zero
        var velocity = CGPoint.zero
        var previousRaw: CGPoint?
        var anchorIndex = 0
        for k in 0..<count {
            let t = span.lowerBound + Double(k) * step
            var anchored = false
            while anchorIndex < anchors.count, anchors[anchorIndex].t <= t {
                anchored = true
                anchorIndex += 1
            }
            guard let raw = log.pointer(at: t) else {
                table.append(nil)
                previousRaw = nil
                continue
            }
            let jumped = previousRaw.map { hypot(raw.x - $0.x, raw.y - $0.y) > teleport } ?? true
            if jumped || anchored || log.buttonHeld(at: t) {
                position = raw
                velocity = .zero
            } else {
                CriticalSpring.step(&position.x, &velocity.x, toward: raw.x, omega: omega, dt: step)
                CriticalSpring.step(&position.y, &velocity.y, toward: raw.y, omega: omega, dt: step)
            }
            table.append(position)
            previousRaw = raw
        }
        return table
    }
}

private extension Array {
    func partitioningIndex(where belongsInSecondPartition: (Element) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if belongsInSecondPartition(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}
