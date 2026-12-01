import Foundation

public enum CursorClickEffect: String, Codable, Sendable, CaseIterable {
    case none
    case pulse
    case shrink
}

public struct CursorStyle: Codable, Equatable, Sendable {
    public static let sizeLimit: Double = 3
    public static let defaultSmoothing: Double = 0.5

    public var visible: Bool
    public var size: Double
    public var smoothing: Double
    public var hidesWhenIdle: Bool
    public var clickEffect: CursorClickEffect

    public init(visible: Bool, size: Double, smoothing: Double, hidesWhenIdle: Bool, clickEffect: CursorClickEffect) {
        self.visible = visible
        self.size = size
        self.smoothing = smoothing
        self.hidesWhenIdle = hidesWhenIdle
        self.clickEffect = clickEffect
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        visible = try container.decode(Bool.self, forKey: .visible)
        size = min(max(try container.decode(Double.self, forKey: .size), 1), Self.sizeLimit)
        smoothing = min(max(try container.decode(Double.self, forKey: .smoothing), 0), 1)
        hidesWhenIdle = try container.decode(Bool.self, forKey: .hidesWhenIdle)
        clickEffect = try container.decode(CursorClickEffect.self, forKey: .clickEffect)
    }

    public static func recorded(clicks: Bool) -> CursorStyle {
        CursorStyle(visible: true, size: 1, smoothing: 0, hidesWhenIdle: false, clickEffect: clicks ? .pulse : .none)
    }
}

public struct CursorTuning: Sendable, Equatable {
    public let maxTimeConstant: Double
    public let catchUpTimeConstants: Double
    public let teleportDistance: Double
    public let idleDelay: Double
    public let shrinkScale: Double

    public static let standard = CursorTuning()

    public init(
        maxTimeConstant: Double = 0.3,
        catchUpTimeConstants: Double = 3,
        teleportDistance: Double = 400,
        idleDelay: Double = 1.5,
        shrinkScale: Double = 0.8
    ) {
        if let problem = Self.problem(
            maxTimeConstant: maxTimeConstant,
            catchUpTimeConstants: catchUpTimeConstants,
            teleportDistance: teleportDistance,
            idleDelay: idleDelay,
            shrinkScale: shrinkScale
        ) {
            preconditionFailure(problem)
        }
        self.maxTimeConstant = maxTimeConstant
        self.catchUpTimeConstants = catchUpTimeConstants
        self.teleportDistance = teleportDistance
        self.idleDelay = idleDelay
        self.shrinkScale = shrinkScale
    }

    static func problem(maxTimeConstant: Double, catchUpTimeConstants: Double, teleportDistance: Double, idleDelay: Double, shrinkScale: Double) -> String? {
        if !(maxTimeConstant > 0) { return "CursorTuning.maxTimeConstant must be > 0 seconds, got \(maxTimeConstant)." }
        if !(catchUpTimeConstants > 0) { return "CursorTuning.catchUpTimeConstants must be > 0 so a click has time to pull the cursor in, got \(catchUpTimeConstants)." }
        if !(teleportDistance > 0) { return "CursorTuning.teleportDistance must be > 0 points, got \(teleportDistance)." }
        if !(idleDelay >= 0) { return "CursorTuning.idleDelay must be >= 0 seconds, got \(idleDelay)." }
        if !(shrinkScale > 0 && shrinkScale <= 1) { return "CursorTuning.shrinkScale must be in 0<..<=1 so a click shrinks the cursor without hiding it, got \(shrinkScale)." }
        return nil
    }
}
