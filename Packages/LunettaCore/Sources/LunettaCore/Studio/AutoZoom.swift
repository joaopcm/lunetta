import Foundation

public struct AutoZoomTuning: Sendable, Equatable {
    public let mergeGap: Double
    public let lead: Double
    public let hold: Double
    public let minimumLength: Double

    public static let standard = AutoZoomTuning()

    public init(mergeGap: Double = 3, lead: Double = 0.5, hold: Double = 1.5, minimumLength: Double = 1.5) {
        self.mergeGap = mergeGap
        self.lead = lead
        self.hold = hold
        self.minimumLength = minimumLength
    }
}

public struct AutoZoomInput: Sendable {
    public var clicks: [(t: Double, spot: CGPoint)]
    public var typing: [Double]
    public var duration: Double

    public init(clicks: [(t: Double, spot: CGPoint)], typing: [Double], duration: Double) {
        self.clicks = clicks
        self.typing = typing
        self.duration = duration
    }

    public static func from(logs: [CaptureEventLog], timeline: ProjectTimeline, regions: (Int, Double) -> CGRect) -> AutoZoomInput {
        var clicks: [(t: Double, spot: CGPoint)] = []
        var typing: [Double] = []
        for segment in timeline.segments {
            let log = logs[segment.part]
            let hostStart = timeline.hostTime(part: segment.part, partTime: segment.partStart)
            let hosts = hostStart...(hostStart + segment.duration)
            let untrimmed = { (host: Double) in
                timeline.untrimmedTime(part: segment.part, partTime: segment.partStart + host - hostStart)
            }
            for click in log.clicks(in: hosts) {
                let region = regions(segment.part, click.t)
                guard region.width > 0, region.height > 0, region.contains(click.point) else { continue }
                let spot = CGPoint(x: (click.point.x - region.minX) / region.width, y: (click.point.y - region.minY) / region.height)
                clicks.append((t: untrimmed(click.t), spot: spot))
            }
            let keys = log.keyTimes(in: hosts)
            typing += (keys.isEmpty ? log.cursorHides(in: hosts) : keys).map(untrimmed)
        }
        return AutoZoomInput(clicks: clicks, typing: typing, duration: timeline.untrimmedDuration)
    }
}

public enum AutoZoom {
    private struct Group {
        var first: Double
        var last: Double
        var bounds: CGRect
    }

    public static func segments(
        _ input: AutoZoomInput,
        existing: [ZoomSegment],
        edgeMargin: Double = ZoomTuning.standard.edgeMargin,
        tuning: AutoZoomTuning = .standard
    ) -> [ZoomSegment] {
        let made = groups(input, mergeGap: tuning.mergeGap).compactMap { group -> ZoomSegment? in
            guard let level = level(fitting: group.bounds.size, edgeMargin: edgeMargin) else { return nil }
            let start = group.first - tuning.lead
            let end = max(group.last + tuning.hold, start + tuning.minimumLength)
            let kept = min(max(start, 0), input.duration)...min(max(end, 0), input.duration)
            guard let gap = longestGap(in: kept, around: existing), gap.upperBound > gap.lowerBound,
                  gap == kept || gap.upperBound - gap.lowerBound >= tuning.minimumLength
            else { return nil }
            return ZoomSegment(
                id: UUID(),
                start: gap.lowerBound,
                end: gap.upperBound,
                level: level,
                spot: CGPoint(x: group.bounds.midX, y: group.bounds.midY),
                follow: .lockedThenPans
            )
        }
        return ZoomSegment.normalized(made, duration: input.duration)
    }

    private static func groups(_ input: AutoZoomInput, mergeGap: Double) -> [Group] {
        enum Event { case click(CGPoint), typing }
        let events = (input.clicks.map { ($0.t, Event.click($0.spot)) } + input.typing.map { ($0, Event.typing) })
            .sorted { $0.0 < $1.0 }
        var groups: [Group] = []
        for (t, event) in events {
            let joins = groups.last.map { t - $0.last <= mergeGap } ?? false
            switch event {
            case .click(let spot):
                let point = CGRect(origin: spot, size: .zero)
                if joins {
                    groups[groups.count - 1].last = t
                    groups[groups.count - 1].bounds = groups[groups.count - 1].bounds.union(point)
                } else {
                    groups.append(Group(first: t, last: t, bounds: point))
                }
            case .typing:
                if joins { groups[groups.count - 1].last = t }
            }
        }
        return groups
    }

    private static func level(fitting box: CGSize, edgeMargin: Double) -> Double? {
        let usable = 1 - 2 * edgeMargin
        let widest = max(box.width, box.height)
        let fitting = widest > 0 ? usable / widest : .infinity
        let level = (min(ZoomLevels.defaultLevel, fitting) * 20).rounded(.down) / 20
        return level >= ZoomLevels.range.lowerBound ? level : nil
    }

    private static func longestGap(in range: ClosedRange<Double>, around existing: [ZoomSegment]) -> ClosedRange<Double>? {
        var pieces = [range]
        for zoom in existing {
            pieces = pieces.flatMap { piece -> [ClosedRange<Double>] in
                guard zoom.start < piece.upperBound, zoom.end > piece.lowerBound else { return [piece] }
                var left: [ClosedRange<Double>] = []
                if zoom.start > piece.lowerBound { left.append(piece.lowerBound...zoom.start) }
                if zoom.end < piece.upperBound { left.append(zoom.end...piece.upperBound) }
                return left
            }
        }
        return pieces.max { ($0.upperBound - $0.lowerBound) < ($1.upperBound - $1.lowerBound) }
    }
}
