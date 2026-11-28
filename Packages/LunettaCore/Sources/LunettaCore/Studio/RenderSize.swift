public struct PixelSize: Codable, Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

public enum RenderSize {
    public static let uhd = PixelSize(width: 3840, height: 2160)

    public static func output(for source: PixelSize, capsToUHD: Bool) -> PixelSize {
        capsToUHD ? fitting(source, inside: uhd) : source
    }

    public static func fitting(_ size: PixelSize, inside bounds: PixelSize) -> PixelSize {
        let bounds = PixelSize(width: roundedDownToEven(bounds.width), height: roundedDownToEven(bounds.height))
        guard size.width > bounds.width || size.height > bounds.height else { return size }
        if size.width * bounds.height >= size.height * bounds.width {
            return PixelSize(width: bounds.width, height: roundedDownToEven(size.height * bounds.width / size.width))
        }
        return PixelSize(width: roundedDownToEven(size.width * bounds.height / size.height), height: bounds.height)
    }

    private static func roundedDownToEven(_ value: Int) -> Int {
        value & ~1
    }
}
