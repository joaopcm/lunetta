import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public enum CameraFormat {
    public static let frameSize = PixelSize(width: 1280, height: 720)
}

public enum CameraShape: String, Codable, Sendable, CaseIterable {
    case circle
    case roundedSquare
    case roundedRectangle

    public var aspect: Double {
        switch self {
        case .circle, .roundedSquare: 1
        case .roundedRectangle: Double(CameraFormat.frameSize.width) / Double(CameraFormat.frameSize.height)
        }
    }
}

public struct CameraPlacement: Codable, Equatable, Sendable {
    public var center: CGPoint
    public var height: Double

    public init(center: CGPoint, height: Double) {
        self.center = center
        self.height = height
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let center = try container.decode(CGPoint.self, forKey: .center)
        self.center = CGPoint(x: Self.unit(center.x), y: Self.unit(center.y))
        height = Self.unit(try container.decode(Double.self, forKey: .height))
    }

    private static func unit<Value: BinaryFloatingPoint>(_ value: Value) -> Value {
        min(max(value, 0), 1)
    }
}

public struct CameraLayout: Codable, Equatable, Sendable {
    public static let recorded = CameraLayout(placement: nil, shape: .circle, border: true)

    public var placement: CameraPlacement?
    public var shape: CameraShape
    public var border: Bool

    public init(placement: CameraPlacement?, shape: CameraShape, border: Bool) {
        self.placement = placement
        self.shape = shape
        self.border = border
    }

    /// Heights as a fraction of the output height. The shape fits in half the output on each axis, like the recording's
    /// bubble fits in half the area's shorter side, and is never taller than the camera's own frames, so it's never upscaled.
    public static func heightRange(shape: CameraShape, output: PixelSize, pixelsPerPoint: Double) -> ClosedRange<Double> {
        let height = Double(max(output.height, 1))
        let width = Double(max(output.width, 1))
        let upperPixels = min(height / 2, width / (2 * shape.aspect), Double(CameraFormat.frameSize.height))
        let upper = upperPixels / height
        let lower = min(Double(CameraBubbleGeometry.minDiameter) * pixelsPerPoint / height, upper)
        return lower...upper
    }

    public func normalized(output: PixelSize, pixelsPerPoint: Double) -> CameraLayout {
        guard var placement else { return self }
        let range = Self.heightRange(shape: shape, output: output, pixelsPerPoint: pixelsPerPoint)
        placement.height = min(max(placement.height, range.lowerBound), range.upperBound)
        let halfHeight = CGFloat(placement.height / 2)
        let halfWidth = CGFloat(placement.height * Double(max(output.height, 1)) * shape.aspect / Double(max(output.width, 1)) / 2)
        placement.center = CGPoint(
            x: min(max(placement.center.x, halfWidth), 1 - halfWidth),
            y: min(max(placement.center.y, halfHeight), 1 - halfHeight)
        )
        var layout = self
        layout.placement = placement
        return layout
    }
}
