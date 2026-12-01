import AppKit
import CoreImage
import Foundation
import ImageIO
import LunettaCore
import Testing
import UniformTypeIdentifiers
@testable import LunettaStudio

private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
private let context = CIContext(options: [.useSoftwareRenderer: true, .outputColorSpace: sRGB])

private struct RGBA: Equatable {
    let r, g, b: Int

    var isScreenGray: Bool { abs(r - 128) <= 2 && abs(g - 128) <= 2 && abs(b - 128) <= 2 }
    var isCursorBlack: Bool { r <= 2 && g <= 2 && b <= 2 }
}

/// Pixels read in Core Image's bottom-left coordinates, from a rendered window of the frame.
private struct Rendered {
    let window: CGRect
    let bytes: [UInt8]

    init(_ image: CIImage, window: CGRect) {
        self.window = window
        let width = Int(window.width)
        let height = Int(window.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            context.render(image, toBitmap: buffer.baseAddress!, rowBytes: width * 4, bounds: window, format: .RGBA8, colorSpace: sRGB)
        }
        self.bytes = bytes
    }

    func at(_ x: Int, _ y: Int) -> RGBA {
        let column = x - Int(window.minX)
        let row = Int(window.maxY) - 1 - y
        let offset = (row * Int(window.width) + column) * 4
        return RGBA(r: Int(bytes[offset]), g: Int(bytes[offset + 1]), b: Int(bytes[offset + 2]))
    }
}

private func render(_ image: CIImage, size: PixelSize) -> Rendered {
    Rendered(image, window: CGRect(x: 0, y: 0, width: size.width, height: size.height))
}

private let area = CGRect(x: 100, y: 100, width: 400, height: 300)
private let sourceSize = PixelSize(width: 400, height: 300)

private func gray(_ size: PixelSize) -> CIImage {
    CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: size.width, height: size.height))
}

private func split(left: CIColor, right: CIColor, width: CGFloat = 160, height: CGFloat = 120) -> CIImage {
    let leftHalf = CIImage(color: left).cropped(to: CGRect(x: 0, y: 0, width: width / 2, height: height))
    let rightHalf = CIImage(color: right).cropped(to: CGRect(x: width / 2, y: 0, width: width / 2, height: height))
    return rightHalf.composited(over: leftHalf)
}

private func cursorFolder(pixels: Int = 8, dpi: Double? = nil) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cursors-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let canvas = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels * 4,
        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    canvas.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    let destination = CGImageDestinationCreateWithURL(folder.appendingPathComponent("arrow.png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
    let properties = dpi.map { [kCGImagePropertyDPIWidth: $0, kCGImagePropertyDPIHeight: $0] as CFDictionary }
    CGImageDestinationAddImage(destination, canvas.makeImage()!, properties)
    #expect(CGImageDestinationFinalize(destination))
    return folder
}

private func project(
    mode: RecordingMode = .area,
    region: CGRect = area,
    overlays: ProjectOverlays = ProjectOverlays(clicks: true, keys: true, camera: true, clickColorHex: "#FF0000", cameraMirrored: false),
    parts: Int = 1,
    cameraParts: Set<Int> = []
) -> RecordingProject {
    RecordingProject(
        id: UUID(),
        createdAt: Date(),
        mode: mode,
        region: region,
        windowID: mode == .window ? 42 : nil,
        parts: (1...parts).map { index in
            ProjectPart(
                screen: "part-\(index).screen.mp4", camera: cameraParts.contains(index) ? "part-\(index).camera.mov" : nil,
                events: "part-\(index).events.jsonl", screenStartHostTime: 0, cameraStartHostTime: cameraParts.contains(index) ? 0 : nil
            )
        },
        overlays: overlays,
        output: ProjectOutput(file: URL(fileURLWithPath: "/tmp/out.mp4"), codec: .h264, frameRate: .thirty, capsToUHD: true)
    )
}

private func renderer(
    _ project: RecordingProject,
    events: [[CaptureEvent]],
    cursors: URL? = nil,
    source: PixelSize = sourceSize,
    output: PixelSize = sourceSize
) throws -> StudioFrameRenderer {
    StudioFrameRenderer(
        project: project,
        logs: events.map(CaptureEventLog.init),
        cursors: CursorImageLibrary(folder: try cursors ?? cursorFolder()),
        sourceSize: source,
        outputSize: output,
        untrimmed: ProjectTimeline(project: project, partDurations: Array(repeating: 60, count: project.parts.count))
    )
}

private func zoom(level: Double, spot: CGPoint, start: Double = 0, end: Double = 10) -> ZoomSegment {
    ZoomSegment(id: UUID(), start: start, end: end, level: level, spot: spot, follow: .locked)
}

private func quadrants(_ size: PixelSize, colors: [CIColor]) -> CIImage {
    let half = CGSize(width: size.width / 2, height: size.height / 2)
    return zip([CGPoint(x: 0, y: 0), CGPoint(x: half.width, y: 0), CGPoint(x: 0, y: half.height), CGPoint(x: half.width, y: half.height)], colors)
        .map { origin, color in CIImage(color: color).cropped(to: CGRect(origin: origin, size: half)) }
        .reduce(CIImage.empty()) { $1.composited(over: $0) }
}

private let arrowAt300x250: [CaptureEvent] = [
    .pointer(t: 0, x: 300, y: 250),
    .cursor(t: 0, image: "arrow.png", hotspotX: 1, hotspotY: 1),
]

@Test func theCursorLandsAtTheLoggedPointMinusItsHotspot() throws {
    let studio = try renderer(project(), events: [arrowAt300x250])
    let frame = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 1), size: sourceSize)

    // (300, 250) global is (200, 150) in the frame; a top-left hotspot of (1, 1) puts the 8x8 image at x 199..206, y 143..150.
    #expect(frame.at(199, 150).isCursorBlack)
    #expect(frame.at(206, 143).isCursorBlack)
    #expect(frame.at(198, 150).isScreenGray)
    #expect(frame.at(199, 151).isScreenGray)
    #expect(frame.at(207, 143).isScreenGray)
    #expect(frame.at(206, 142).isScreenGray)
}

@Test func aCursorMacOSHidWhileTypingIsNotDrawnButClicksStill() throws {
    let studio = try renderer(project(), events: [arrowAt300x250 + [
        .cursorVisible(t: 1, visible: false),
        .click(t: 2, x: 350, y: 250),
        .cursorVisible(t: 3, visible: true),
    ]])
    func frame(at t: Double) -> Rendered {
        render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: t), size: sourceSize)
    }

    #expect(frame(at: 0.5).at(199, 150).isCursorBlack)
    let hidden = frame(at: 2.05)
    #expect(hidden.at(199, 150).isScreenGray)
    #expect(hidden.at(206, 143).isScreenGray)
    let ring = hidden.at(250, 150)
    #expect(ring.r > ring.g + 15)
    #expect(frame(at: 3.5).at(199, 150).isCursorBlack)
}

@Test func aRetinaCursorKeepsItsPointSize() throws {
    let retina = PixelSize(width: 800, height: 600)
    let studio = try renderer(project(), events: [arrowAt300x250], cursors: cursorFolder(pixels: 16, dpi: 144), source: retina, output: retina)
    let frame = render(studio.frame(screen: gray(retina), camera: nil, part: 0, hostTime: 1), size: retina)

    // 8 pt at 2 px per point: 16 px wide from (400 - 2, 300 + 2) down.
    #expect(frame.at(398, 301).isCursorBlack)
    #expect(frame.at(413, 286).isCursorBlack)
    #expect(frame.at(397, 301).isScreenGray)
    #expect(frame.at(414, 286).isScreenGray)
    #expect(frame.at(413, 285).isScreenGray)
}

@Test func theCameraIsAMirroredCircleWhereTheBubbleIs() throws {
    let mirrored = ProjectOverlays(clicks: false, keys: false, camera: true, clickColorHex: "#FF0000", cameraMirrored: true)
    let studio = try renderer(project(overlays: mirrored), events: [[.bubble(t: 0, frame: CGRect(x: 300, y: 150, width: 100, height: 100))]])
    let camera = split(left: CIColor(red: 1, green: 0, blue: 0), right: CIColor(red: 0, green: 0, blue: 1))
    let frame = render(studio.frame(screen: gray(sourceSize), camera: camera, part: 0, hostTime: 1), size: sourceSize)

    // The bubble covers x 200..299, y 50..149 in the frame, centered on (250, 100).
    let left = frame.at(225, 100)
    let right = frame.at(275, 100)
    #expect(left.b > 240 && left.r < 15)
    #expect(right.r > 240 && right.b < 15)
    for corner in [frame.at(201, 51), frame.at(298, 51), frame.at(201, 148), frame.at(298, 148)] {
        #expect(corner.isScreenGray)
    }
    #expect(frame.at(199, 100).isScreenGray)
    #expect(frame.at(300, 100).isScreenGray)

    let border = frame.at(200, 100)
    #expect(border.b > 240 && border.r > 30 && border.r < 200)
}

@Test func theCameraFollowsTheBubbleWhenItMoves() throws {
    let a = CGRect(x: 120, y: 120, width: 80, height: 80)
    let b = CGRect(x: 380, y: 280, width: 80, height: 80)
    let studio = try renderer(project(), events: [[.bubble(t: 1, frame: a), .bubble(t: 2, frame: b)]])
    let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 120))

    let early = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 1.5), size: sourceSize)
    #expect(early.at(60, 60).r > 240)
    #expect(early.at(320, 220).isScreenGray)

    let late = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 2.5), size: sourceSize)
    #expect(late.at(60, 60).isScreenGray)
    #expect(late.at(320, 220).r > 240)
}

@Test func aPartWithoutCameraRendersWithoutTheBubble() throws {
    let bubble: [CaptureEvent] = [.bubble(t: 0, frame: CGRect(x: 300, y: 150, width: 100, height: 100))]
    let studio = try renderer(project(parts: 2), events: [bubble, bubble + arrowAt300x250])
    let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 120))

    let withCamera = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 1), size: sourceSize)
    #expect(withCamera.at(250, 100).r > 240)

    let withoutCamera = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 1, hostTime: 1), size: sourceSize)
    #expect(withoutCamera.at(250, 100).isScreenGray)
    #expect(withoutCamera.at(199, 150).isCursorBlack)
}

@Test func keysShowWhileTheyLingerAndAreGoneAfter() throws {
    let studio = try renderer(project(), events: [[.key(t: 10, label: "⌘K")]])

    // The capsule is 52 pt tall, 24 pt above the area's bottom, centered: y 24..75 around x 200. Text sits mid-height.
    let shown = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 10.5), size: sourceSize)
    #expect(shown.at(200, 27).g < 80)
    #expect(shown.at(200, 73).g < 80)
    #expect(shown.at(200, 22).isScreenGray)
    #expect(shown.at(200, 77).isScreenGray)
    #expect(shown.at(120, 50).isScreenGray)

    let fading = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 11.6), size: sourceSize)
    #expect(fading.at(200, 27).g > shown.at(200, 27).g + 20)
    #expect(fading.at(200, 27).g < 118)

    let gone = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 11.8), size: sourceSize)
    #expect(gone.at(200, 27).isScreenGray)
}

@Test func aClickRingPulsesAndFades() throws {
    let studio = try renderer(project(), events: [[.click(t: 5, x: 300, y: 250)]])

    // At 0.05 s the eased disc is about 22 pt across, so (200, 150) is inside and 14 pt to the right is not yet.
    let pulsing = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 5.05), size: sourceSize)
    let center = pulsing.at(200, 150)
    #expect(center.r > center.g + 15)
    #expect(pulsing.at(214, 150).isScreenGray)

    let faded = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 5.5), size: sourceSize)
    #expect(faded.at(200, 150).isScreenGray)
}

@Test func clicksStayOffWhenTheProjectHasThemOff() throws {
    let noClicks = ProjectOverlays(clicks: false, keys: false, camera: false, clickColorHex: "#FF0000", cameraMirrored: false)
    let studio = try renderer(project(overlays: noClicks), events: [[.click(t: 5, x: 300, y: 250)]])

    let frame = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 5.05), size: sourceSize)
    #expect(frame.at(200, 150).isScreenGray)
}

@Test func theCursorFollowsAMovingWindowAndHidesOutsideIt() throws {
    let noOverlays = ProjectOverlays(clicks: false, keys: false, camera: false, clickColorHex: "#FF0000", cameraMirrored: false)
    let events: [CaptureEvent] = [
        .window(t: 0, frame: area),
        .window(t: 2, frame: CGRect(x: 500, y: 400, width: 400, height: 300)),
        .cursor(t: 0, image: "arrow.png", hotspotX: 1, hotspotY: 1),
        .pointer(t: 0, x: 300, y: 250),
        .pointer(t: 1.5, x: 300, y: 250),
        .pointer(t: 2, x: 700, y: 550),
        .pointer(t: 3.5, x: 700, y: 550),
        .pointer(t: 4, x: 503, y: 550),
        .pointer(t: 4.5, x: 503, y: 550),
        .pointer(t: 5, x: 498, y: 550),
    ]
    let studio = try renderer(project(mode: .window, overlays: noOverlays), events: [events])

    let before = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 1), size: sourceSize)
    #expect(before.at(199, 150).isCursorBlack)

    let moved = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 3), size: sourceSize)
    #expect(moved.at(199, 150).isCursorBlack)

    // 3 pt inside the window's left edge: the cursor spans x 2..9.
    let insideEdge = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 4.2), size: sourceSize)
    #expect(insideEdge.at(4, 147).isCursorBlack)

    // 2 pt outside: drawn, it would cover x 0..4.
    let outside = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 5), size: sourceSize)
    #expect(outside.at(2, 147).isScreenGray)
}

@Test func aWindowRecordedInPlaceDrawsEverythingAgainstItsFixedCrop() throws {
    let moved = CGRect(x: 500, y: 400, width: 400, height: 300)
    let events: [CaptureEvent] = [
        .window(t: 0, frame: area),
        .window(t: 1, frame: moved),
        .bubble(t: 0, frame: CGRect(x: 380, y: 300, width: 80, height: 80)),
        .cursor(t: 0, image: "arrow.png", hotspotX: 1, hotspotY: 1),
        .pointer(t: 0, x: 98, y: 250),
        .click(t: 5, x: 300, y: 250),
        .key(t: 5, label: "⌘S"),
    ]
    let studio = try renderer(project(mode: .area, region: area), events: [events])
    let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 120))
    let frame = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 5.05), size: sourceSize)

    // Against the crop the bubble centers on (320, 240), the ring on (200, 150) and the keys capsule spans y 24..75 at x 200.
    #expect(frame.at(320, 240).r > 240)
    let ring = frame.at(200, 150)
    #expect(ring.r > ring.g + 15)
    #expect(frame.at(200, 27).g < 80)
    // 2 pt left of the crop, the cursor's right edge still shows, as it would in the filmed crop of the display.
    #expect(frame.at(2, 147).isCursorBlack)
}

@Test func outputScalesTheWholeFrame() throws {
    let source = PixelSize(width: 6016, height: 3384)
    let output = PixelSize(width: 3840, height: 2160)
    let screen = CGRect(x: 0, y: 0, width: 3008, height: 1692)
    let events: [CaptureEvent] = [
        .pointer(t: 0, x: 1504, y: 846),
        .cursor(t: 0, image: "arrow.png", hotspotX: 1, hotspotY: 1),
    ]
    let studio = try renderer(project(region: screen), events: [events], source: source, output: output)
    let image = studio.frame(screen: gray(source), camera: nil, part: 0, hostTime: 1)

    #expect(image.extent == CGRect(x: 0, y: 0, width: 3840, height: 2160))

    // (1504, 846) lands on (1920, 1080); 8 pt is 16 source px, 10.2 output px; the (1, 1) hotspot is 1.28 output px.
    let near = Rendered(image, window: CGRect(x: 1900, y: 1060, width: 40, height: 40))
    #expect(near.at(1920, 1078).isCursorBlack)
    #expect(near.at(1927, 1073).isCursorBlack)
    #expect(near.at(1917, 1078).isScreenGray)
    #expect(near.at(1930, 1078).isScreenGray)
    #expect(near.at(1920, 1082).isScreenGray)
    #expect(near.at(1920, 1069).isScreenGray)

    let corner = Rendered(image, window: CGRect(x: 3830, y: 2150, width: 10, height: 10))
    #expect(corner.at(3839, 2159).isScreenGray)
}

@Test func aTwoTimesZoomShowsTheQuarterAroundTheSpot() throws {
    var zoomed = project()
    zoomed.zooms = [zoom(level: 2, spot: CGPoint(x: 0.25, y: 0.25))]
    let studio = try renderer(zoomed, events: [[]])
    let screen = quadrants(sourceSize, colors: [
        CIColor(red: 1, green: 0, blue: 0), CIColor(red: 0, green: 1, blue: 0), CIColor(red: 0, green: 0, blue: 1), CIColor(red: 1, green: 1, blue: 0),
    ])
    let frame = render(studio.frame(screen: screen, camera: nil, part: 0, hostTime: 5), size: sourceSize)

    for pixel in [frame.at(200, 150), frame.at(0, 0), frame.at(399, 0), frame.at(0, 299), frame.at(399, 299)] {
        #expect(pixel.r > 240 && pixel.g < 15 && pixel.b < 15, "\(pixel)")
    }
}

@Test func theCursorMovesAndScalesWithTheZoom() throws {
    var zoomed = project()
    zoomed.zooms = [zoom(level: 2, spot: CGPoint(x: 0.5, y: 0.5))]
    let studio = try renderer(zoomed, events: [arrowAt300x250])
    let frame = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 5), size: sourceSize)

    // (300, 250) is the region's centre, so the tip lands on (200, 150); 8 pt at 2x spans x 198..213, y 136..151.
    // Upscaling the 8 px image softens its outermost pixel row, so probe one pixel in from each edge and two out.
    #expect(frame.at(199, 150).isCursorBlack)
    #expect(frame.at(212, 137).isCursorBlack)
    #expect(frame.at(196, 150).isScreenGray)
    #expect(frame.at(215, 137).isScreenGray)
    #expect(frame.at(212, 134).isScreenGray)
    #expect(frame.at(199, 153).isScreenGray)
}

@Test func keysAndCameraStayPutDuringAZoom() throws {
    let events: [CaptureEvent] = [.key(t: 4.8, label: "⌘K"), .bubble(t: 0, frame: CGRect(x: 300, y: 150, width: 100, height: 100))]
    var zoomed = project()
    zoomed.zooms = [zoom(level: 2, spot: CGPoint(x: 0.8, y: 0.8))]
    let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 120))
    let plain = render(try renderer(project(), events: [events]).frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 5), size: sourceSize)
    let during = render(try renderer(zoomed, events: [events]).frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 5), size: sourceSize)

    #expect(plain.at(200, 27).g < 80 && plain.at(250, 100).r > 240)
    for (x, y) in [(200, 27), (200, 73), (200, 22), (200, 77), (180, 50), (225, 100), (275, 100), (200, 100), (199, 100), (250, 149), (250, 150)] {
        #expect(plain.at(x, y) == during.at(x, y), "(\(x), \(y)): \(plain.at(x, y)) vs \(during.at(x, y))")
    }
}

private let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 90))
private let bubbleAt250x100: [CaptureEvent] = [.bubble(t: 0, frame: CGRect(x: 300, y: 150, width: 100, height: 100))]

private func placed(_ center: CGPoint, height: Double, shape: CameraShape = .circle, border: Bool = true) -> CameraLayout {
    CameraLayout(placement: CameraPlacement(center: center, height: height), shape: shape, border: border)
}

@Test func aPlacedCameraDrawsAtItsPlacement() throws {
    let studio = try renderer(project(), events: [bubbleAt250x100])
    studio.setCamera(placed(CGPoint(x: 0.25, y: 0.75), height: 0.3), show: true, mirrored: false)
    let frame = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 1), size: sourceSize)

    // 0.3 of 300 px is 90 px, centred on (100, 225).
    #expect(frame.at(100, 225).r > 240)
    #expect(frame.at(250, 100).isScreenGray)
    #expect(frame.at(100, 225 + 48).isScreenGray)
}

@Test func aRoundedSquareFillsItsCornersLessThanASquareButMoreThanACircle() throws {
    let studio = try renderer(project(), events: [bubbleAt250x100])
    let center = CGPoint(x: 0.5, y: 0.5)
    // 120 px square centred on (200, 150): x 140..259, y 90..209. A point 10 px in from a corner on the diagonal sits
    // outside a 60 px circle and inside a rounded square whose corner radius is 22% of 120 px.
    studio.setCamera(placed(center, height: 0.4, shape: .roundedSquare), show: true, mirrored: false)
    let rounded = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 1), size: sourceSize)
    #expect(rounded.at(152, 102).r > 200)
    #expect(rounded.at(141, 91).isScreenGray)

    studio.setCamera(placed(center, height: 0.4, shape: .circle), show: true, mirrored: false)
    let circle = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 1), size: sourceSize)
    #expect(circle.at(152, 102).isScreenGray)
    #expect(circle.at(200, 150).r > 240)
}

@Test func aRectangleShowsTheWholeCameraFrame() throws {
    let studio = try renderer(project(), events: [bubbleAt250x100])
    studio.setCamera(placed(CGPoint(x: 0.5, y: 0.5), height: 0.3, shape: .roundedRectangle, border: false), show: true, mirrored: false)
    let camera = split(left: CIColor(red: 0, green: 0, blue: 1), right: CIColor(red: 1, green: 0, blue: 0), width: 160, height: 90)
    let frame = render(studio.frame(screen: gray(sourceSize), camera: camera, part: 0, hostTime: 1), size: sourceSize)

    // 90 px tall and 160 px wide, centred on (200, 150): x 120..279.
    #expect(frame.at(126, 150).b > 240)
    #expect(frame.at(273, 150).r > 240)
    #expect(frame.at(118, 150).isScreenGray)
    #expect(frame.at(281, 150).isScreenGray)
}

@Test func mirroredFlipsTheRectangle() throws {
    let studio = try renderer(project(), events: [bubbleAt250x100])
    studio.setCamera(placed(CGPoint(x: 0.5, y: 0.5), height: 0.3, shape: .roundedRectangle, border: false), show: true, mirrored: true)
    let camera = split(left: CIColor(red: 0, green: 0, blue: 1), right: CIColor(red: 1, green: 0, blue: 0), width: 160, height: 90)
    let frame = render(studio.frame(screen: gray(sourceSize), camera: camera, part: 0, hostTime: 1), size: sourceSize)

    #expect(frame.at(126, 150).r > 240)
    #expect(frame.at(273, 150).b > 240)
}

@Test func noBorderDrawsNoRing() throws {
    let studio = try renderer(project(), events: [bubbleAt250x100])
    let blue = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 90))
    studio.setCamera(placed(CGPoint(x: 0.5, y: 0.5), height: 0.4, shape: .roundedSquare, border: true), show: true, mirrored: false)
    let ringed = render(studio.frame(screen: gray(sourceSize), camera: blue, part: 0, hostTime: 1), size: sourceSize)
    studio.setCamera(placed(CGPoint(x: 0.5, y: 0.5), height: 0.4, shape: .roundedSquare, border: false), show: true, mirrored: false)
    let plain = render(studio.frame(screen: gray(sourceSize), camera: blue, part: 0, hostTime: 1), size: sourceSize)

    // The 1 px ring along the left edge (x 140) lightens the blue; without it the edge is plain blue.
    #expect(ringed.at(140, 150).r > plain.at(140, 150).r + 20)
    #expect(plain.at(140, 150).b > 240)
}

@Test func aHiddenCameraIsNotDrawnWhateverTheLayout() throws {
    let studio = try renderer(project(), events: [bubbleAt250x100])
    studio.setCamera(placed(CGPoint(x: 0.5, y: 0.5), height: 0.4), show: false, mirrored: false)
    let frame = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 1), size: sourceSize)
    #expect(frame.at(200, 150).isScreenGray)
}

@Test func followingTheRecordingWithAnotherShapeKeepsTheRecordedSpot() throws {
    let studio = try renderer(project(), events: [bubbleAt250x100])
    studio.setCamera(CameraLayout(placement: nil, shape: .roundedSquare, border: false), show: true, mirrored: false)
    let frame = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 1), size: sourceSize)

    // The bubble covers x 200..299, y 50..149; a rounded square fills its edges' middles and leaves its very corner.
    #expect(frame.at(250, 100).r > 240)
    #expect(frame.at(202, 100).r > 240)
    #expect(frame.at(200, 50).isScreenGray)
}

@Test func aPlacementIgnoresAMovingWindow() throws {
    let moving: [CaptureEvent] = [
        .window(t: 0, frame: area),
        .window(t: 2, frame: area.offsetBy(dx: 50, dy: 30)),
        .bubble(t: 0, frame: CGRect(x: 300, y: 150, width: 100, height: 100)),
    ]
    let studio = try renderer(project(mode: .window), events: [moving])
    studio.setCamera(placed(CGPoint(x: 0.75, y: 0.25), height: 0.3), show: true, mirrored: false)
    let early = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 1), size: sourceSize)
    let late = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 3), size: sourceSize)

    #expect(early.at(300, 75).r > 240)
    #expect(late.at(300, 75).r > 240)
}

@Test func cameraFrameFallsBackInAPartWithoutCamera() throws {
    let studio = try renderer(project(parts: 2, cameraParts: [1]), events: [bubbleAt250x100, arrowAt300x250])
    let inFirst = try #require(studio.cameraFrame(at: 1))
    let inSecond = try #require(studio.cameraFrame(at: 61))

    #expect(inFirst == CGRect(x: 0.5, y: 50.0 / 300, width: 0.25, height: 100.0 / 300))
    #expect(inSecond == inFirst)
}

@Test func cameraFrameIsTheRecordingsOwnSpotUntilSomeonePlacesIt() throws {
    let studio = try renderer(project(cameraParts: [1]), events: [bubbleAt250x100])
    #expect(studio.cameraFrame(at: 1) == CGRect(x: 0.5, y: 50.0 / 300, width: 0.25, height: 100.0 / 300))

    studio.setCamera(placed(CGPoint(x: 0.25, y: 0.75), height: 0.3), show: true, mirrored: false)
    let placedFrame = try #require(studio.cameraFrame(at: 1))
    #expect(abs(placedFrame.midX - 0.25) < 1e-9 && abs(placedFrame.midY - 0.75) < 1e-9)
    #expect(abs(placedFrame.height - 0.3) < 1e-9)
}

@Test func aRecordingWithoutCameraHasNoCameraFrame() throws {
    let studio = try renderer(project(), events: [bubbleAt250x100])
    #expect(!studio.hasCamera)
    #expect(studio.cameraFrame(at: 1) == nil)
}

@Test func aBubbleHangingOffTheFrameIsOutlinedWhereItIsDrawn() throws {
    let offTheEdge: [CaptureEvent] = [.bubble(t: 0, frame: CGRect(x: 450, y: 150, width: 100, height: 100))]
    let studio = try renderer(project(cameraParts: [1]), events: [offTheEdge])

    #expect(studio.cameraFrame(at: 1) == CGRect(x: 350.0 / 400, y: 50.0 / 300, width: 0.25, height: 100.0 / 300))

    studio.setCamera(CameraLayout(placement: nil, shape: .roundedSquare, border: false), show: true, mirrored: false)
    let frame = render(studio.frame(screen: gray(sourceSize), camera: red, part: 0, hostTime: 1), size: sourceSize)
    #expect(frame.at(380, 100).r > 240)
    #expect(frame.at(320, 100).isScreenGray)
}

private func cursorImages(_ images: [(name: String, pixels: Int, dpi: Double)]) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cursors-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for image in images {
        let canvas = CGContext(
            data: nil, width: image.pixels, height: image.pixels, bitsPerComponent: 8, bytesPerRow: image.pixels * 4,
            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        canvas.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: image.pixels, height: image.pixels))
        let destination = CGImageDestinationCreateWithURL(folder.appendingPathComponent(image.name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, canvas.makeImage()!, [kCGImagePropertyDPIWidth: image.dpi, kCGImagePropertyDPIHeight: image.dpi] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }
    return folder
}

private extension Rendered {
    var blackPixels: Int {
        stride(from: 0, to: bytes.count, by: 4).filter { bytes[$0] <= 2 && bytes[$0 + 1] <= 2 && bytes[$0 + 2] <= 2 }.count
    }
}

private let quiet = ProjectOverlays(clicks: false, keys: false, camera: false, clickColorHex: "#FF0000", cameraMirrored: false)

private func styled(_ style: CursorStyle, _ base: RecordingProject = project(overlays: quiet)) -> RecordingProject {
    var styled = base
    styled.cursor = style
    return styled
}

private func style(size: Double = 1, smoothing: Double = 0, hides: Bool = false, effect: CursorClickEffect = .none, visible: Bool = true) -> CursorStyle {
    CursorStyle(visible: visible, size: size, smoothing: smoothing, hidesWhenIdle: hides, clickEffect: effect)
}

private let fastMove: [CaptureEvent] = [
    .cursor(t: 0, image: "arrow.png", hotspotX: 1, hotspotY: 1),
    .pointer(t: 0, x: 150, y: 250),
    .pointer(t: 1, x: 150, y: 250),
    .pointer(t: 1.2, x: 450, y: 250),
    .pointer(t: 3, x: 450, y: 250),
]

@Test func nilStyleRendersAsBefore() throws {
    let events: [CaptureEvent] = arrowAt300x250 + [
        .pointer(t: 1, x: 320, y: 240),
        .click(t: 2, x: 330, y: 250),
        .key(t: 2.1, label: "⌘S"),
        .pointer(t: 3, x: 200, y: 200),
    ]
    let recorded = project()
    let explicit = styled(.recorded(clicks: recorded.overlays.clicks), recorded)
    let before = try renderer(recorded, events: [events])
    let after = try renderer(explicit, events: [events])
    #expect(before.cursor == .recorded(clicks: true))
    for t in [0.5, 1.5, 2.05, 2.2, 2.9] {
        let a = render(before.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: t), size: sourceSize)
        let b = render(after.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: t), size: sourceSize)
        #expect(a.bytes == b.bytes, "frame at \(t)")
    }
}

@Test func sizeScalesAroundHotspot() throws {
    let studio = try renderer(styled(style(size: 2)), events: [arrowAt300x250])
    let frame = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 1), size: sourceSize)

    // The tip stays on (200, 150); the (1, 1) pt hotspot scales to (2, 2), so the 16 px image spans x 198..213, y 136..151.
    #expect(frame.at(199, 150).isCursorBlack)
    #expect(frame.at(212, 137).isCursorBlack)
    #expect(frame.at(196, 150).isScreenGray)
    #expect(frame.at(215, 137).isScreenGray)
    #expect(frame.at(212, 134).isScreenGray)
    #expect(frame.at(199, 153).isScreenGray)
}

@Test func smoothedCursorDrawnWhereThePathSays() throws {
    let studio = try renderer(styled(style(smoothing: 1)), events: [fastMove])
    let path = CursorPath(log: CaptureEventLog(fastMove), span: 0...60, smoothing: 1, frameRate: .thirty)
    let t = 1.15
    let smoothed = try #require(path.pointer(at: t))
    let raw = try #require(CaptureEventLog(fastMove).pointer(at: t))
    #expect(raw.x - smoothed.x > 50)

    let frame = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: t), size: sourceSize)
    let tip = (x: Int((smoothed.x - area.minX).rounded()), y: Int((smoothed.y - area.minY).rounded()))
    #expect(frame.at(tip.x + 1, tip.y - 2).isCursorBlack)
    #expect(frame.at(Int(raw.x - area.minX) + 2, Int(raw.y - area.minY) - 2).isScreenGray)
}

@Test func zoomFollowsSmoothedPointer() throws {
    var zoomed = styled(style(smoothing: 1))
    zoomed.zooms = [ZoomSegment(id: UUID(), start: 0, end: 3, level: 2, spot: CGPoint(x: 0.125, y: 0.5), follow: .lockedThenPans)]
    let studio = try renderer(zoomed, events: [fastMove])
    let path = CursorPath(log: CaptureEventLog(fastMove), span: 0...60, smoothing: 1, frameRate: .thirty)
    let expected = ZoomPath(zooms: zoomed.zooms, duration: 60, frameRate: .thirty) { t in
        ZoomScene(region: area, pointer: path.pointer(at: t))
    }
    var raw = zoomed
    raw.cursor = style(smoothing: 0)
    let unsmoothed = try renderer(raw, events: [fastMove])
    for t in [1.1, 1.2, 1.4] {
        #expect(studio.visibleRect(at: t) == expected.visibleRect(at: t))
    }
    #expect(studio.visibleRect(at: 1.2) != unsmoothed.visibleRect(at: 1.2))

    studio.setCursor(style(smoothing: 0))
    #expect(studio.visibleRect(at: 1.2) == unsmoothed.visibleRect(at: 1.2))
    let spot = try #require(studio.pointerSpot(at: 1.15))
    #expect(spot == CGPoint(x: (CaptureEventLog(fastMove).pointer(at: 1.15)!.x - area.minX) / area.width, y: 0.5))
    studio.setCursor(style(smoothing: 1))
    let smoothedSpot = try #require(studio.pointerSpot(at: 1.15))
    #expect(smoothedSpot.x == (path.pointer(at: 1.15)!.x - area.minX) / area.width)
}

@Test func trimDoesNotMoveTheCursor() throws {
    let whole = styled(style(smoothing: 1))
    var trimmed = whole
    trimmed.trim = 1.1...60
    let a = try renderer(whole, events: [fastMove])
    let b = try renderer(trimmed, events: [fastMove])
    for t in [1.12, 1.2, 1.5] {
        let first = render(a.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: t), size: sourceSize)
        let second = render(b.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: t), size: sourceSize)
        #expect(first.bytes == second.bytes)
    }
}

@Test func eachPartSmoothsItsOwnPointer() throws {
    let still: [CaptureEvent] = [.cursor(t: 0, image: "arrow.png", hotspotX: 1, hotspotY: 1), .pointer(t: 0, x: 300, y: 250)]
    let studio = try renderer(styled(style(smoothing: 1), project(overlays: quiet, parts: 2)), events: [still, fastMove])
    let path = CursorPath(log: CaptureEventLog(fastMove), span: 0...60, smoothing: 1, frameRate: .thirty)
    let t = 1.15
    let smoothed = try #require(path.pointer(at: t))
    let raw = try #require(CaptureEventLog(fastMove).pointer(at: t))
    #expect(raw.x - smoothed.x > 50)

    let second = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 1, hostTime: t), size: sourceSize)
    let tip = (x: Int((smoothed.x - area.minX).rounded()), y: Int((smoothed.y - area.minY).rounded()))
    #expect(second.at(tip.x + 1, tip.y - 2).isCursorBlack)
    #expect(second.at(Int(raw.x - area.minX) + 2, Int(raw.y - area.minY) - 2).isScreenGray)

    let first = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: t), size: sourceSize)
    #expect(first.at(199, 150).isCursorBlack)
}

@Test func windowModeUsesSmoothedPoint() throws {
    let leaving: [CaptureEvent] = [
        .window(t: 0, frame: area),
        .cursor(t: 0, image: "arrow.png", hotspotX: 1, hotspotY: 1),
        .pointer(t: 0, x: 140, y: 250),
        .pointer(t: 1, x: 140, y: 250),
        .pointer(t: 1.1, x: 60, y: 250),
        .pointer(t: 3, x: 60, y: 250),
    ]
    let out = try renderer(styled(style(smoothing: 1), project(mode: .window, overlays: quiet)), events: [leaving])
    let rawOutside = render(out.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 1.1), size: sourceSize)
    #expect(rawOutside.blackPixels > 0, "the raw pointer left the window, the smoothed one is still inside")

    let entering: [CaptureEvent] = [
        .window(t: 0, frame: area),
        .cursor(t: 0, image: "arrow.png", hotspotX: 1, hotspotY: 1),
        .pointer(t: 0, x: 60, y: 250),
        .pointer(t: 1, x: 60, y: 250),
        .pointer(t: 1.1, x: 200, y: 250),
        .pointer(t: 3, x: 200, y: 250),
    ]
    let into = try renderer(styled(style(smoothing: 1), project(mode: .window, overlays: quiet)), events: [entering])
    let rawInside = render(into.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 1.1), size: sourceSize)
    #expect(rawInside.blackPixels == 0, "the raw pointer is inside, the smoothed one hasn't crossed the edge yet")
}

private let installedCursors = !SystemCursor.installed.isEmpty
private let retinaSize = PixelSize(width: 800, height: 600)

private func pointingHand() throws -> (folder: URL, hotspot: CGPoint) {
    let largest = try #require(NSCursor.pointingHand.image.representations.compactMap { $0 as? NSBitmapImageRep }.max { $0.pixelsWide < $1.pixelsWide })
    let pixels = try #require(largest.cgImage)
    let dpi = 72 * Double(pixels.width) / NSCursor.pointingHand.image.size.width
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cursors-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let destination = try #require(CGImageDestinationCreateWithURL(folder.appendingPathComponent("hand.png") as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, pixels, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return (folder, NSCursor.pointingHand.hotSpot)
}

private func handAt300x250(_ hotspot: CGPoint) -> [CaptureEvent] {
    [.pointer(t: 0, x: 300, y: 250), .cursor(t: 0, image: "hand.png", hotspotX: hotspot.x, hotspotY: hotspot.y)]
}

private func handRenderer(_ style: CursorStyle, systemCursors: [SystemCursor], zooms: [ZoomSegment] = []) throws -> StudioFrameRenderer {
    let hand = try pointingHand()
    var project = styled(style)
    project.zooms = zooms
    return StudioFrameRenderer(
        project: project,
        logs: [CaptureEventLog(handAt300x250(hand.hotspot))],
        cursors: CursorImageLibrary(folder: hand.folder, systemCursors: systemCursors),
        sourceSize: retinaSize,
        outputSize: retinaSize,
        untrimmed: ProjectTimeline(project: project, partDurations: [60])
    )
}

/// Neighbouring pixels whose red differs by more than 160. Doubling with linear sampling halves every step, so a 2×
/// bitmap drawn at 4 px/pt never has one; a sharp black-on-white outline does.
private func steepSteps(_ frame: Rendered) -> Int {
    let width = Int(frame.window.width)
    let height = Int(frame.window.height)
    var steep = 0
    for row in 0..<height {
        for column in 0..<width {
            let here = Int(frame.bytes[(row * width + column) * 4])
            if column + 1 < width, abs(here - Int(frame.bytes[(row * width + column + 1) * 4])) > 160 { steep += 1 }
            if row + 1 < height, abs(here - Int(frame.bytes[((row + 1) * width + column) * 4])) > 160 { steep += 1 }
        }
    }
    return steep
}

@Test(.enabled(if: installedCursors, "this Mac has no vector cursors to match"))
func aStoredSystemCursorMatchesMacOSsVectorDrawing() throws {
    let hand = try pointingHand()
    let source = try #require(CGImageSourceCreateWithURL(hand.folder.appendingPathComponent("hand.png") as CFURL, nil))
    let stored = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let pixelsPerPoint = Double(stored.width) / NSCursor.pointingHand.image.size.width
    let match = try #require(SystemCursor.matching(stored, pixelsPerPoint: pixelsPerPoint, hotspot: hand.hotspot, among: SystemCursor.installed))
    #expect(match.hotspot == hand.hotspot)
    #expect(match.size == NSCursor.pointingHand.image.size)
}

@Test func anImageNoSystemCursorDrawsHasNoVectorDrawing() throws {
    let folder = try cursorImages([("square.png", 64, 144)])
    let source = try #require(CGImageSourceCreateWithURL(folder.appendingPathComponent("square.png") as CFURL, nil))
    let stored = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(SystemCursor.matching(stored, pixelsPerPoint: 2, hotspot: CGPoint(x: 12, y: 8), among: SystemCursor.installed) == nil)
}

@Test(.enabled(if: installedCursors, "this Mac has no vector cursors to match"))
func anEnlargedSystemCursorIsDrawnSharp() throws {
    let sharp = try handRenderer(style(size: 2), systemCursors: SystemCursor.installed)
    let upscaled = try handRenderer(style(size: 2), systemCursors: [])
    // A 32 pt hand at 2 × 2 px/pt is 128 px wide; the (12, 8) pt hotspot sits on the pointer at (400, 300).
    let window = CGRect(x: 352, y: 204, width: 128, height: 128)
    let sharpFrame = Rendered(sharp.frame(screen: gray(retinaSize), camera: nil, part: 0, hostTime: 1), window: window)
    let upscaledFrame = Rendered(upscaled.frame(screen: gray(retinaSize), camera: nil, part: 0, hostTime: 1), window: window)
    #expect(steepSteps(upscaledFrame) == 0)
    #expect(steepSteps(sharpFrame) > 100, "measured 214 on macOS 27")
}

@Test(.enabled(if: installedCursors, "this Mac has no vector cursors to match"))
func sizeOneDrawsTheStoredImageEvenWhenZoomed() throws {
    let zoomed = [zoom(level: 2, spot: CGPoint(x: 0.5, y: 0.5))]
    let matched = try handRenderer(style(size: 1), systemCursors: SystemCursor.installed, zooms: zoomed)
    let stored = try handRenderer(style(size: 1), systemCursors: [], zooms: zoomed)
    for t in [0.5, 1, 5] {
        let a = render(matched.frame(screen: gray(retinaSize), camera: nil, part: 0, hostTime: t), size: retinaSize)
        let b = render(stored.frame(screen: gray(retinaSize), camera: nil, part: 0, hostTime: t), size: retinaSize)
        #expect(a.bytes == b.bytes, "frame at \(t)")
    }
}

@Test func hasCursorOnlyWhenALogHasACursorImage() throws {
    #expect(try renderer(project(), events: [arrowAt300x250]).hasCursor)
    #expect(try !renderer(project(), events: [[.pointer(t: 0, x: 300, y: 250)]]).hasCursor)
}

@Test func idleCursorFades() throws {
    let studio = try renderer(styled(style(hides: true)), events: [arrowAt300x250])
    let awake = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 0.5), size: sourceSize)
    #expect(awake.at(199, 150).isCursorBlack)
    let fading = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: CursorTuning.standard.idleDelay + OverlayStyle.exitDuration / 6), size: sourceSize)
    let mid = fading.at(199, 150)
    #expect(mid.r > 5 && mid.r < 125)
    let asleep = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 3), size: sourceSize)
    #expect(asleep.blackPixels == 0)
}

@Test func shrinkOnClick() throws {
    let events = arrowAt300x250 + [.click(t: 2, x: 300, y: 250)]
    let studio = try renderer(styled(style(effect: .shrink)), events: [events])
    let deepest = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 2 + OverlayStyle.clickPulseDuration / 3), size: sourceSize)

    // 0.8 of 8 pt is 6.4 px around the (1, 1) hotspot, x 199.2..205.6: the tip stays put and the far corner pulls in.
    #expect(deepest.at(200, 149).isCursorBlack)
    #expect(deepest.at(204, 145).isCursorBlack)
    #expect(deepest.at(206, 143).isScreenGray)
    let after = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 2 + OverlayStyle.clickPulseDuration), size: sourceSize)
    #expect(after.at(206, 143).isCursorBlack)
}

@Test func hiddenCursor() throws {
    let studio = try renderer(styled(style(visible: false)), events: [arrowAt300x250])
    let frame = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 1), size: sourceSize)
    #expect(frame.blackPixels == 0)
}

@Test func pulseOnlyForPulseEffect() throws {
    let events = arrowAt300x250 + [.click(t: 2, x: 350, y: 250)]
    func ring(_ project: RecordingProject) throws -> RGBA {
        let studio = try renderer(project, events: [events])
        return render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 2.05), size: sourceSize).at(250, 150)
    }
    let clicksOn = ProjectOverlays(clicks: true, keys: false, camera: false, clickColorHex: "#FF0000", cameraMirrored: false)
    #expect(try ring(styled(style(effect: .none), project(overlays: clicksOn))).isScreenGray)
    let pulsing = try ring(styled(style(effect: .pulse), project(overlays: quiet)))
    #expect(pulsing.r > pulsing.g + 15)

    let studio = try renderer(project(overlays: quiet), events: [events])
    studio.setCursor(style(effect: .pulse))
    let set = render(studio.frame(screen: gray(sourceSize), camera: nil, part: 0, hostTime: 2.05), size: sourceSize).at(250, 150)
    #expect(set.r > set.g + 15)
}
