import Testing
@testable import LunettaCore

struct RenderSizeTests {
    @Test(arguments: [
        (PixelSize(width: 6016, height: 3384), true, PixelSize(width: 3840, height: 2160)),
        (PixelSize(width: 1994, height: 1216), true, PixelSize(width: 1994, height: 1216)),
        (PixelSize(width: 5120, height: 1440), true, PixelSize(width: 3840, height: 1080)),
        (PixelSize(width: 7680, height: 4320), true, PixelSize(width: 3840, height: 2160)),
        (PixelSize(width: 4001, height: 2251), true, PixelSize(width: 3838, height: 2160)),
        (PixelSize(width: 4269, height: 2160), true, PixelSize(width: 3840, height: 1942)),
        (PixelSize(width: 6016, height: 3384), false, PixelSize(width: 6016, height: 3384)),
    ])
    func outputFitsTheCap(source: PixelSize, capsToUHD: Bool, expected: PixelSize) {
        #expect(RenderSize.output(for: source, capsToUHD: capsToUHD) == expected)
    }

    @Test(arguments: [
        (PixelSize(width: 3840, height: 2160), PixelSize(width: 1200, height: 800), PixelSize(width: 1200, height: 674)),
        (PixelSize(width: 3840, height: 2160), PixelSize(width: 1201, height: 2000), PixelSize(width: 1200, height: 674)),
        (PixelSize(width: 1080, height: 1920), PixelSize(width: 1200, height: 801), PixelSize(width: 450, height: 800)),
        (PixelSize(width: 640, height: 360), PixelSize(width: 1200, height: 800), PixelSize(width: 640, height: 360)),
    ])
    func aPreviewFitsInsideItsBoundsWithEvenSides(output: PixelSize, bounds: PixelSize, expected: PixelSize) {
        #expect(RenderSize.fitting(output, inside: bounds) == expected)
    }
}
