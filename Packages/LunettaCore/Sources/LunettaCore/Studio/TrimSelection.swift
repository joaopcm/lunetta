import Foundation

public struct TrimSelection: Equatable, Sendable {
    public let duration: Double
    public let frameRate: RecordingFrameRate
    public private(set) var range: ClosedRange<Double>

    public init(duration: Double, frameRate: RecordingFrameRate, trim: ClosedRange<Double>?) {
        self.duration = duration
        self.frameRate = frameRate
        range = 0...duration
        guard let trim else { return }
        moveStart(to: trim.lowerBound)
        moveEnd(to: trim.upperBound)
    }

    public var minimumLength: Double { 1 / Double(frameRate.rawValue) }

    public mutating func moveStart(to t: Double) {
        let latest = max(0, range.upperBound - minimumLength)
        range = min(max(t, 0), latest)...range.upperBound
    }

    public mutating func moveEnd(to t: Double) {
        let earliest = min(duration, range.lowerBound + minimumLength)
        range = range.lowerBound...max(min(t, duration), earliest)
    }

    public var projectTrim: ClosedRange<Double>? {
        range == 0...duration ? nil : range
    }

    public func clampPlayhead(_ t: Double) -> Double {
        min(max(t, range.lowerBound), range.upperBound)
    }
}
