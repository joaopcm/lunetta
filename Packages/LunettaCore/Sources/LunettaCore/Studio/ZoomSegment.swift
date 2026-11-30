import Foundation

public enum ZoomFollow: String, Codable, Sendable {
    case lockedThenPans
    case locked
}

public enum ZoomLevels {
    public static let range: ClosedRange<Double> = 1.25...3
    public static let defaultLevel = 1.5
}

public struct ZoomSegment: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var start: Double
    public var end: Double
    public var level: Double
    public var spot: CGPoint
    public var follow: ZoomFollow

    public init(id: UUID, start: Double, end: Double, level: Double, spot: CGPoint, follow: ZoomFollow) {
        self.id = id
        self.start = start
        self.end = end
        self.level = level
        self.spot = spot
        self.follow = follow
    }

    public static func normalized(_ zooms: [ZoomSegment], duration: Double = .infinity) -> [ZoomSegment] {
        var result: [ZoomSegment] = []
        for var zoom in zooms.sorted(by: { $0.start < $1.start }) {
            zoom.start = max(zoom.start, result.last?.end ?? 0)
            zoom.end = min(zoom.end, duration)
            guard zoom.end > zoom.start else { continue }
            zoom.level = min(max(zoom.level, ZoomLevels.range.lowerBound), ZoomLevels.range.upperBound)
            zoom.spot = CGPoint(x: min(max(zoom.spot.x, 0), 1), y: min(max(zoom.spot.y, 0), 1))
            result.append(zoom)
        }
        return result
    }
}
