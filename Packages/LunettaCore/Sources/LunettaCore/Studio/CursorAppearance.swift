import Foundation

public struct CursorAppearance: Sendable {
    private struct Wake: Sendable {
        let t: Double
        let opacity: Double
    }

    private let tuning: CursorTuning
    private let activity: [Double]
    private let wakes: [Wake]
    private let clicks: [Double]

    public init(log: CaptureEventLog, tuning: CursorTuning = .standard) {
        self.tuning = tuning
        activity = log.activityTimes
        clicks = log.clickTimes
        var wakes: [Wake] = []
        for (previous, current) in zip(activity, activity.dropFirst()) {
            let opacity = Self.fadeOut(lastActivity: previous, at: current, tuning: tuning)
            if opacity < 1 { wakes.append(Wake(t: current, opacity: opacity)) }
        }
        self.wakes = wakes
    }

    public func idleOpacity(at t: Double) -> Double {
        let passed = activity.partitioningIndex { $0 > t }
        guard passed > 0 else { return 1 }
        let fadeOut = Self.fadeOut(lastActivity: activity[passed - 1], at: t, tuning: tuning)
        let woken = wakes.partitioningIndex { $0.t > t }
        guard woken > 0 else { return fadeOut }
        let wake = wakes[woken - 1]
        let fadeIn = wake.opacity + (1 - wake.opacity) * EaseOut.value(at: (t - wake.t) / OverlayStyle.enterDuration)
        return min(fadeIn, fadeOut)
    }

    public func clickScale(at t: Double) -> Double {
        let duration = OverlayStyle.clickPulseDuration
        let dip = duration / 3
        let passed = clicks.partitioningIndex { $0 > t }
        var scale = 1.0
        for click in clicks[..<passed].reversed() {
            let age = t - click
            guard age < duration else { break }
            let depth = age < dip
                ? EaseOut.value(at: age / dip)
                : 1 - EaseOut.value(at: (age - dip) / (duration - dip))
            scale = min(scale, 1 - (1 - tuning.shrinkScale) * depth)
        }
        return scale
    }

    private static func fadeOut(lastActivity: Double, at t: Double, tuning: CursorTuning) -> Double {
        1 - EaseOut.value(at: (t - lastActivity - tuning.idleDelay) / OverlayStyle.exitDuration)
    }
}

extension Array {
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
