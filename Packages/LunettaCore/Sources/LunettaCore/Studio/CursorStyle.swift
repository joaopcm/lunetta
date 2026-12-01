import Foundation

public enum CursorClickEffect: String, Codable, Sendable, CaseIterable {
    case none
    case pulse
    case shrink
}

public struct CursorStyle: Codable, Equatable, Sendable {
    public static let sizeLimit: Double = 3
    // The knee on João's recordings (2026-12-01 tuning): jitter falls to 0.18 of raw (0.31 at 0.25, 0.15 at 0.75) while
    // p95 lag in flicks is 448 pt (351, 595).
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
    public let teleportSpeed: Double
    public let idleDelay: Double
    public let shrinkScale: Double

    public static let standard = CursorTuning()

    // Receipts from João's recordings (2026-12-01 tuning file): 0.3 s is ZoomTuning.panTimeConstant, so the loosest cursor
    // pans like the zoom, at 0.12 of raw jitter. 3τ keeps the pull into a click at 2.2× the raw peak speed at the default
    // (1τ snaps at 8.4×). 100 000 pt/s is 3× the fastest real flick, 33 844 pt/s. 2 s outlasts 90% of real pauses (p90
    // 1.82 s). 0.8 still moves the shortest system cursor, the 22 pt I-beam, by 4.4 pt.
    public init(
        maxTimeConstant: Double = 0.3,
        catchUpTimeConstants: Double = 3,
        teleportSpeed: Double = 100_000,
        idleDelay: Double = 2,
        shrinkScale: Double = 0.8
    ) {
        if let problem = Self.problem(
            maxTimeConstant: maxTimeConstant,
            catchUpTimeConstants: catchUpTimeConstants,
            teleportSpeed: teleportSpeed,
            idleDelay: idleDelay,
            shrinkScale: shrinkScale
        ) {
            preconditionFailure(problem)
        }
        self.maxTimeConstant = maxTimeConstant
        self.catchUpTimeConstants = catchUpTimeConstants
        self.teleportSpeed = teleportSpeed
        self.idleDelay = idleDelay
        self.shrinkScale = shrinkScale
    }

    static func problem(maxTimeConstant: Double, catchUpTimeConstants: Double, teleportSpeed: Double, idleDelay: Double, shrinkScale: Double) -> String? {
        if !(maxTimeConstant > 0) { return "CursorTuning.maxTimeConstant must be > 0 seconds, got \(maxTimeConstant)." }
        if !(catchUpTimeConstants > 0) { return "CursorTuning.catchUpTimeConstants must be > 0 so a click has time to pull the cursor in, got \(catchUpTimeConstants)." }
        if !(teleportSpeed > 0) { return "CursorTuning.teleportSpeed must be > 0 points per second, got \(teleportSpeed)." }
        if !(idleDelay >= 0) { return "CursorTuning.idleDelay must be >= 0 seconds, got \(idleDelay)." }
        if !(shrinkScale > 0 && shrinkScale <= 1) { return "CursorTuning.shrinkScale must be in 0<..<=1 so a click shrinks the cursor without hiding it, got \(shrinkScale)." }
        return nil
    }
}
