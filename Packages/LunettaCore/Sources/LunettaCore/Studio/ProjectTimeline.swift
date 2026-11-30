import Foundation

public struct TimelineSegment: Equatable, Sendable {
    public let part: Int
    public let partStart: Double
    public let duration: Double

    public init(part: Int, partStart: Double, duration: Double) {
        self.part = part
        self.partStart = partStart
        self.duration = duration
    }
}

public struct ProjectTimeline: Sendable {
    private let screenStarts: [Double]
    private let partOffsets: [Double]
    private let lastPart: Int
    private let lastPartDuration: Double
    public let segments: [TimelineSegment]
    public let duration: Double
    public let untrimmedDuration: Double

    public init(project: RecordingProject, partDurations: [Double]) {
        precondition(
            !partDurations.isEmpty && partDurations.count == project.parts.count,
            "A timeline needs one duration per part: the project has \(project.parts.count) parts, got \(partDurations.count) durations."
        )
        screenStarts = project.parts.map(\.screenStartHostTime)
        lastPart = partDurations.count - 1
        lastPartDuration = partDurations[lastPart]
        let total = partDurations.reduce(0, +)
        untrimmedDuration = total

        let kept = project.trim.map {
            min($0.lowerBound, total)...min($0.upperBound, total)
        } ?? 0...total

        var built: [TimelineSegment] = []
        var offsets: [Double] = []
        var partOffset = 0.0
        for (part, length) in partDurations.enumerated() {
            offsets.append(partOffset)
            let start = max(kept.lowerBound, partOffset)
            let end = min(kept.upperBound, partOffset + length)
            if end > start {
                built.append(TimelineSegment(part: part, partStart: start - partOffset, duration: end - start))
            }
            partOffset += length
        }
        partOffsets = offsets
        segments = built
        duration = built.reduce(0) { $0 + $1.duration }
    }

    public func locate(_ t: Double) -> (part: Int, partTime: Double, hostTime: Double) {
        var segmentStart = 0.0
        for (index, segment) in segments.enumerated() {
            if t < segmentStart + segment.duration || index == segments.count - 1 {
                let partTime = segment.partStart + max(0, t - segmentStart)
                return (segment.part, partTime, screenStarts[segment.part] + partTime)
            }
            segmentStart += segment.duration
        }
        return (lastPart, lastPartDuration, screenStarts[lastPart] + lastPartDuration)
    }

    public func hostTime(part: Int, partTime: Double) -> Double {
        precondition(screenStarts.indices.contains(part), "hostTime needs a part in 0..<\(screenStarts.count), got \(part).")
        return screenStarts[part] + partTime
    }

    public func untrimmedTime(part: Int, partTime: Double) -> Double {
        precondition(partOffsets.indices.contains(part), "untrimmedTime needs a part in 0..<\(partOffsets.count), got \(part).")
        return partOffsets[part] + partTime
    }
}
