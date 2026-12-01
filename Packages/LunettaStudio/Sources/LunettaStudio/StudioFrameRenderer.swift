import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import LunettaCore
import Synchronization

public struct CameraState: Equatable, Sendable {
    public var layout: CameraLayout?
    public var show: Bool
    public var mirrored: Bool

    public init(layout: CameraLayout?, show: Bool, mirrored: Bool) {
        self.layout = layout
        self.show = show
        self.mirrored = mirrored
    }
}

private struct CursorRendering: Sendable {
    var style: CursorStyle
    var paths: [CursorPath]
}

public final class StudioFrameRenderer: Sendable {
    private static let macOSDefaultAccent = CIColor(red: 0, green: 122 / 255, blue: 1)
    private static let edgeSoftness: CGFloat = 1
    static let cameraCornerShare: CGFloat = 0.22

    private let project: RecordingProject
    private let logs: [CaptureEventLog]
    private let cursors: CursorImageLibrary
    private let sourceSize: PixelSize
    private let outputSize: PixelSize
    private let clickTint: CIColor
    private let untrimmed: ProjectTimeline
    private let keyCapsules = Mutex<[String: KeyCapsule]>([:])
    private let zoomState: Mutex<(zooms: [ZoomSegment], path: ZoomPath)>
    private let cursorState: Mutex<CursorRendering>
    private let partSpans: [ClosedRange<Double>]
    private let appearances: [CursorAppearance]
    private let cameraState: Mutex<CameraState>
    private let cameraMasks = Mutex<[CameraMaskKey: CameraMask]>([:])

    public init(project: RecordingProject, logs: [CaptureEventLog], cursors: CursorImageLibrary, sourceSize: PixelSize, outputSize: PixelSize, untrimmed: ProjectTimeline) {
        precondition(
            logs.count == project.parts.count,
            "A renderer needs one event log per part: the project has \(project.parts.count) parts, got \(logs.count) logs."
        )
        self.project = project
        self.logs = logs
        self.cursors = cursors
        self.sourceSize = sourceSize
        self.outputSize = outputSize
        self.untrimmed = untrimmed
        clickTint = SRGBColor(hex: project.overlays.clickColorHex).map { CIColor(red: $0.red, green: $0.green, blue: $0.blue) } ?? Self.macOSDefaultAccent
        let style = project.cursor ?? .recorded(clicks: project.overlays.clicks)
        let spans = Self.partSpans(of: project, untrimmed: untrimmed)
        let paths = Self.cursorPaths(smoothing: style.smoothing, project: project, logs: logs, spans: spans)
        partSpans = spans
        appearances = logs.map { CursorAppearance(log: $0) }
        cursorState = Mutex(CursorRendering(style: style, paths: paths))
        zoomState = Mutex((project.zooms, Self.path(for: project.zooms, project: project, logs: logs, paths: paths, untrimmed: untrimmed)))
        cameraState = Mutex(CameraState(layout: project.camera, show: project.overlays.camera, mirrored: project.overlays.cameraMirrored))
    }

    public var camera: CameraState {
        cameraState.withLock { $0 }
    }

    public func setCamera(_ layout: CameraLayout?, show: Bool, mirrored: Bool) {
        cameraState.withLock { $0 = CameraState(layout: layout, show: show, mirrored: mirrored) }
    }

    public var hasCamera: Bool {
        project.parts.contains { $0.camera != nil }
    }

    public func cameraFrame(at t: Double) -> CGRect? {
        guard hasCamera else { return nil }
        let layout = camera.layout ?? .recorded
        let located = untrimmed.locate(t)
        let canvas = Canvas(region: region(in: logs[located.part], at: located.hostTime), source: sourceSize, output: outputSize)
        let rect: CGRect
        if let placed = Self.placedRect(layout, output: canvas.outputBounds) {
            rect = placed
        } else if project.parts[located.part].camera != nil, let frame = logs[located.part].bubbleFrame(at: located.hostTime) {
            rect = Self.followingRect(canvas.rect(frame), aspect: CGFloat(layout.shape.aspect))
        } else if let first = project.parts.indices.first(where: { project.parts[$0].camera != nil && logs[$0].firstBubbleFrame != nil }),
                  let frame = logs[first].firstBubbleFrame {
            let start = Canvas(region: region(in: logs[first], at: project.parts[first].screenStartHostTime), source: sourceSize, output: outputSize)
            rect = Self.followingRect(start.rect(frame), aspect: CGFloat(layout.shape.aspect))
        } else {
            let frame = CameraBubbleGeometry.initialFrame(in: canvas.region)
            rect = Self.followingRect(canvas.rect(frame), aspect: CGFloat(layout.shape.aspect))
        }
        let output = canvas.outputBounds
        return CGRect(x: rect.minX / output.width, y: rect.minY / output.height, width: rect.width / output.width, height: rect.height / output.height)
    }

    public var cursor: CursorStyle {
        cursorState.withLock { $0.style }
    }

    public func setCursor(_ style: CursorStyle) {
        guard style.smoothing != cursor.smoothing else {
            cursorState.withLock { $0.style = style }
            return
        }
        let paths = Self.cursorPaths(smoothing: style.smoothing, project: project, logs: logs, spans: partSpans)
        let zooms = self.zooms
        let path = Self.path(for: zooms, project: project, logs: logs, paths: paths, untrimmed: untrimmed)
        cursorState.withLock { $0 = CursorRendering(style: style, paths: paths) }
        zoomState.withLock { $0 = (zooms, path) }
    }

    public var hasCursor: Bool {
        logs.contains { !$0.cursorImageNames.isEmpty }
    }

    /// Sizes that never upscale a cursor image past its own pixels at the export's `pixelsPerPoint`: the least sharp
    /// image the recording uses decides, capped at `CursorStyle.sizeLimit`.
    public func cursorSizeRange(pixelsPerPoint: Double) -> ClosedRange<Double> {
        let names = logs.reduce(into: Set<String>()) { $0.formUnion($1.cursorImageNames) }
        guard pixelsPerPoint > 0, let least = names.compactMap({ cursors.pixelsPerPoint(named: $0) }).min() else { return 1...1 }
        return 1...max(1, min(CursorStyle.sizeLimit, least / pixelsPerPoint))
    }

    public var zooms: [ZoomSegment] {
        zoomState.withLock { $0.zooms }
    }

    public func setZooms(_ zooms: [ZoomSegment]) {
        let paths = cursorState.withLock { $0.paths }
        let path = Self.path(for: zooms, project: project, logs: logs, paths: paths, untrimmed: untrimmed)
        zoomState.withLock { $0 = (zooms, path) }
    }

    public func visibleRect(at t: Double) -> CGRect {
        zoomState.withLock { $0.path }.visibleRect(at: t)
    }

    public func pointerSpot(at t: Double) -> CGPoint? {
        let located = untrimmed.locate(t)
        let log = logs[located.part]
        let region = region(in: log, at: located.hostTime)
        let paths = cursorState.withLock { $0.paths }
        guard let pointer = paths[located.part].pointer(at: located.hostTime), region.contains(pointer) else { return nil }
        return CGPoint(x: (pointer.x - region.minX) / region.width, y: (pointer.y - region.minY) / region.height)
    }

    public func autoZoomInput() -> AutoZoomInput {
        AutoZoomInput.from(logs: logs, timeline: untrimmed) { [project, logs] part, hostTime in
            Self.region(of: project, in: logs[part], at: hostTime)
        }
    }

    public func frame(screen: CIImage, camera: CIImage?, part: Int, hostTime: Double) -> CIImage {
        let log = logs[part]
        let region = region(in: log, at: hostTime)
        let canvas = Canvas(region: region, source: sourceSize, output: outputSize)
        let t = untrimmed.untrimmedTime(part: part, partTime: hostTime - project.parts[part].screenStartHostTime)
        let zoomed = Canvas(region: region, visible: visibleRect(at: t), source: sourceSize, output: outputSize)
        let cursorSetup = cursorState.withLock { $0 }
        var layers: [CIImage] = []
        if cursorSetup.style.clickEffect == .pulse { layers += clickRings(in: log, at: hostTime, on: zoomed) }
        if project.overlays.keys, let keys = keysCapsule(in: log, at: hostTime, on: canvas) { layers.append(keys) }
        let cameraSetup = self.camera
        if cameraSetup.show, let camera {
            if let layout = cameraSetup.layout {
                if let shaped = shapedCamera(camera, layout: layout, mirrored: cameraSetup.mirrored, log: log, at: hostTime, on: canvas) {
                    layers.append(shaped)
                }
            } else if let frame = log.bubbleFrame(at: hostTime), let bubble = bubble(camera, in: frame, mirrored: cameraSetup.mirrored, on: canvas) {
                layers.append(bubble)
            }
        }
        if let cursor = cursorImage(part: part, at: hostTime, on: zoomed, setup: cursorSetup) { layers.append(cursor) }
        return layers
            .reduce(screen.transformed(by: zoomed.sourceToOutput)) { $1.composited(over: $0) }
            .cropped(to: canvas.outputBounds)
    }

    private static func path(for zooms: [ZoomSegment], project: RecordingProject, logs: [CaptureEventLog], paths: [CursorPath], untrimmed: ProjectTimeline) -> ZoomPath {
        ZoomPath(zooms: zooms, duration: untrimmed.untrimmedDuration, frameRate: project.output.frameRate) { t in
            let located = untrimmed.locate(t)
            let log = logs[located.part]
            return ZoomScene(region: region(of: project, in: log, at: located.hostTime), pointer: paths[located.part].pointer(at: located.hostTime))
        }
    }

    private static func partSpans(of project: RecordingProject, untrimmed: ProjectTimeline) -> [ClosedRange<Double>] {
        project.parts.indices.map { part in
            let offset = untrimmed.untrimmedTime(part: part, partTime: 0)
            let end = part + 1 < project.parts.count ? untrimmed.untrimmedTime(part: part + 1, partTime: 0) : untrimmed.untrimmedDuration
            let start = project.parts[part].screenStartHostTime
            return start...(start + max(0, end - offset))
        }
    }

    private static func cursorPaths(smoothing: Double, project: RecordingProject, logs: [CaptureEventLog], spans: [ClosedRange<Double>]) -> [CursorPath] {
        zip(logs, spans).map { log, span in
            CursorPath(log: log, span: span, smoothing: smoothing, frameRate: project.output.frameRate)
        }
    }

    private func region(in log: CaptureEventLog, at t: Double) -> CGRect {
        Self.region(of: project, in: log, at: t)
    }

    private static func region(of project: RecordingProject, in log: CaptureEventLog, at t: Double) -> CGRect {
        switch project.mode {
        case .area: project.region
        case .window: log.windowFrame(at: t) ?? project.region
        }
    }

    private func clickRings(in log: CaptureEventLog, at t: Double, on canvas: Canvas) -> [CIImage] {
        log.clicks(in: (t - OverlayStyle.clickPulseDuration)...t)
            .filter { canvas.region.contains($0.point) }
            .map { click in
                let eased = EaseOut.value(at: (t - click.t) / OverlayStyle.clickPulseDuration)
                let scale = OverlayStyle.clickStartScale + (1 - OverlayStyle.clickStartScale) * eased
                return Self.disc(
                    at: canvas.point(click.point),
                    radius: canvas.length(OverlayStyle.clickDiameter * scale / 2),
                    color: Self.color(clickTint, alpha: OverlayStyle.clickFillAlpha * (1 - eased))
                )
            }
    }

    private func keysCapsule(in log: CaptureEventLog, at t: Double, on canvas: Canvas) -> CIImage? {
        guard let key = log.key(at: t) else { return nil }
        let capsule = keysCapsuleImage(key.label, pixelsPerPoint: canvas.length(1))
        let bottomCenter = canvas.point(CGPoint(x: canvas.region.midX, y: canvas.region.minY + OverlayStyle.keysBottomInset))
        let placed = capsule.transformed(by: CGAffineTransform(
            translationX: (bottomCenter.x - capsule.extent.width / 2).rounded(),
            y: bottomCenter.y.rounded()
        ))
        let fadingFor = key.age - OverlayStyle.keysLinger
        guard fadingFor > 0 else { return placed }
        let opacity = max(0, 1 - fadingFor / OverlayStyle.exitDuration)
        return placed.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity)])
    }

    private func keysCapsuleImage(_ label: String, pixelsPerPoint: CGFloat) -> CIImage {
        if let cached = keyCapsules.withLock({ $0[label] }), cached.pixelsPerPoint == pixelsPerPoint { return cached.image }
        let image = Self.drawKeysCapsule(label, pixelsPerPoint: pixelsPerPoint)
        keyCapsules.withLock { $0[label] = KeyCapsule(pixelsPerPoint: pixelsPerPoint, image: image) }
        return image
    }

    private func bubble(_ camera: CIImage, in frame: CGRect, mirrored: Bool, on canvas: Canvas) -> CIImage? {
        let video = camera.extent
        guard !video.isEmpty, !video.isInfinite else { return nil }
        let bounds = canvas.rect(frame)
        return Self.circled(Self.filled(camera, into: bounds, mirrored: mirrored), in: bounds, border: true, ringWidth: canvas.length(OverlayStyle.bubbleBorderWidth))
    }

    private func shapedCamera(_ camera: CIImage, layout: CameraLayout, mirrored: Bool, log: CaptureEventLog, at t: Double, on canvas: Canvas) -> CIImage? {
        let video = camera.extent
        guard !video.isEmpty, !video.isInfinite else { return nil }
        let aspect = CGFloat(layout.shape.aspect)
        let unsnapped: CGRect
        if let placed = Self.placedRect(layout, output: canvas.outputBounds) {
            unsnapped = placed
        } else if let frame = log.bubbleFrame(at: t) {
            unsnapped = Self.followingRect(canvas.rect(frame), aspect: aspect)
        } else {
            return nil
        }
        let bounds = CGRect(x: Self.even(unsnapped.minX), y: Self.even(unsnapped.minY), width: Self.even(unsnapped.width), height: Self.even(unsnapped.height))
        guard bounds.width >= 1, bounds.height >= 1 else { return nil }
        let filled = Self.filled(camera, into: bounds, mirrored: mirrored)
        let ringWidth = canvas.length(OverlayStyle.bubbleBorderWidth)
        guard layout.shape != .circle else {
            return Self.circled(filled, in: bounds, border: layout.border, ringWidth: ringWidth)
        }
        let mask = cameraMask(width: Int(bounds.width), height: Int(bounds.height), ringWidth: ringWidth)
        let place = CGAffineTransform(translationX: bounds.minX, y: bounds.minY)
        let masked = filled.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: mask.fill.transformed(by: place),
        ])
        return layout.border ? mask.ring.transformed(by: place).composited(over: masked) : masked
    }

    private static func filled(_ camera: CIImage, into bounds: CGRect, mirrored: Bool) -> CIImage {
        let video = camera.extent
        let fill = max(bounds.width / video.width, bounds.height / video.height)
        return camera.transformed(by: CGAffineTransform(translationX: -video.midX, y: -video.midY)
            .concatenating(CGAffineTransform(scaleX: mirrored ? -fill : fill, y: fill))
            .concatenating(CGAffineTransform(translationX: bounds.midX, y: bounds.midY)))
    }

    private static func circled(_ filled: CIImage, in bounds: CGRect, border: Bool, ringWidth: CGFloat) -> CIImage {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) / 2
        let white = CIColor(red: 1, green: 1, blue: 1)
        let circle = filled.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: disc(at: center, radius: radius, color: white),
        ])
        guard border else { return circle }
        let inside = disc(at: center, radius: radius - ringWidth, color: white)
        let ring = disc(at: center, radius: radius, color: color(white, alpha: OverlayStyle.bubbleBorderAlpha))
            .applyingFilter("CISourceOutCompositing", parameters: [kCIInputBackgroundImageKey: inside])
        return ring.composited(over: circle)
    }

    private static func placedRect(_ layout: CameraLayout, output: CGRect) -> CGRect? {
        guard let placement = layout.placement else { return nil }
        let height = CGFloat(placement.height) * output.height
        let width = height * CGFloat(layout.shape.aspect)
        return CGRect(x: placement.center.x * output.width - width / 2, y: placement.center.y * output.height - height / 2, width: width, height: height)
    }

    /// A recorded bubble is a square in screen points, but a recorded window can scale differently on each axis, so the
    /// shape is built from its shorter side to stay round. It isn't pulled inside the frame: the recorded bubble isn't either,
    /// and the outline has to sit on the pixels.
    private static func followingRect(_ bubble: CGRect, aspect: CGFloat) -> CGRect {
        let height = min(bubble.width, bubble.height)
        let width = height * aspect
        return CGRect(x: bubble.midX - width / 2, y: bubble.midY - height / 2, width: width, height: height)
    }

    /// 4:2:0 output shares each chroma sample across a 2×2 block, so an odd edge left a 1–2 px colour fringe (review on a
    /// 3840-wide export).
    private static func even(_ value: CGFloat) -> CGFloat {
        (value / 2).rounded() * 2
    }

    private func cameraMask(width: Int, height: Int, ringWidth: CGFloat) -> CameraMask {
        let key = CameraMaskKey(width: width, height: height, ringWidth: ringWidth)
        if let cached = cameraMasks.withLock({ $0[key] }) { return cached }
        let mask = CameraMask(
            fill: Self.drawRoundedRect(width: width, height: height, ringWidth: nil),
            ring: Self.drawRoundedRect(width: width, height: height, ringWidth: ringWidth)
        )
        cameraMasks.withLock { $0[key] = mask }
        return mask
    }

    private static func drawRoundedRect(width: Int, height: Int, ringWidth: CGFloat?) -> CIImage {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return .empty() }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let corner = cameraCornerShare * min(bounds.width, bounds.height)
        if let ringWidth {
            let inset = bounds.insetBy(dx: ringWidth / 2, dy: ringWidth / 2)
            let insetCorner = max(0, corner - ringWidth / 2)
            context.addPath(CGPath(roundedRect: inset, cornerWidth: insetCorner, cornerHeight: insetCorner, transform: nil))
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: OverlayStyle.bubbleBorderAlpha))
            context.setLineWidth(ringWidth)
            context.strokePath()
        } else {
            context.addPath(CGPath(roundedRect: bounds, cornerWidth: corner, cornerHeight: corner, transform: nil))
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fillPath()
        }
        return context.makeImage().map { CIImage(cgImage: $0) } ?? .empty()
    }

    private func cursorImage(part: Int, at t: Double, on canvas: Canvas, setup: CursorRendering) -> CIImage? {
        let log = logs[part]
        let style = setup.style
        guard style.visible, log.cursorVisible(at: t), let pointer = setup.paths[part].pointer(at: t), let shape = log.cursor(at: t),
              let image = cursors.image(named: shape.image)
        else {
            return nil
        }
        if project.mode == .window, !canvas.region.contains(pointer) { return nil }
        let opacity = style.hidesWhenIdle ? appearances[part].idleOpacity(at: t) : 1
        guard opacity > 0 else { return nil }
        let shrink = style.clickEffect == .shrink ? appearances[part].clickScale(at: t) : 1
        let scale = canvas.length(1) * style.size * shrink
        let tip = canvas.point(pointer)
        let top = tip.y + shape.hotspot.y * scale
        let placed = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(
            translationX: tip.x - shape.hotspot.x * scale,
            y: top - image.extent.height * scale
        )))
        guard opacity < 1 else { return placed }
        let fade = CIFilter.colorMatrix()
        fade.inputImage = placed
        fade.aVector = CIVector(x: 0, y: 0, z: 0, w: opacity)
        return fade.outputImage ?? placed
    }

    private static func disc(at center: CGPoint, radius: CGFloat, color: CIColor) -> CIImage {
        let gradient = CIFilter.radialGradient()
        gradient.center = center
        gradient.radius0 = Float(max(0, radius - edgeSoftness / 2))
        gradient.radius1 = Float(max(0, radius + edgeSoftness / 2))
        gradient.color0 = color
        gradient.color1 = Self.color(color, alpha: 0)
        let reach = radius + edgeSoftness
        return gradient.outputImage?.cropped(to: CGRect(x: center.x - reach, y: center.y - reach, width: reach * 2, height: reach * 2)) ?? .empty()
    }

    private static func drawKeysCapsule(_ label: String, pixelsPerPoint scale: CGFloat) -> CIImage {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): keysFont(size: OverlayStyle.keysFontSize * scale),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        ]))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let size = CGSize(
            width: (textWidth + OverlayStyle.keysHorizontalPadding * scale).rounded(.up),
            height: (OverlayStyle.keysHeight * scale).rounded(.up)
        )
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return .empty() }
        let corner = OverlayStyle.keysCornerRadius * scale
        context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: OverlayStyle.keysBackgroundAlpha))
        context.fillPath()
        context.textPosition = CGPoint(x: (size.width - textWidth) / 2, y: (size.height - ascent - descent) / 2 + descent)
        CTLineDraw(line, context)
        return context.makeImage().map { CIImage(cgImage: $0) } ?? .empty()
    }

    /// Core Text has no public way to ask for the system font's rounded design; AppKit's font descriptor has one.
    private static func keysFont(size: CGFloat) -> CTFont {
        let base = NSFont.systemFont(ofSize: size, weight: .semibold)
        let rounded = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        return rounded as CTFont
    }

    private static func color(_ color: CIColor, alpha: Double) -> CIColor {
        CIColor(red: color.red, green: color.green, blue: color.blue, alpha: alpha)
    }
}

private struct KeyCapsule {
    let pixelsPerPoint: CGFloat
    let image: CIImage
}

private struct CameraMaskKey: Hashable {
    let width: Int
    let height: Int
    let ringWidth: CGFloat
}

private struct CameraMask {
    let fill: CIImage
    let ring: CIImage
}

private struct Canvas {
    let region: CGRect
    let sourceToOutput: CGAffineTransform
    let outputBounds: CGRect
    private let pixelsPerPoint: (x: CGFloat, y: CGFloat)

    private let origin: CGPoint

    init(region: CGRect, visible: CGRect = ZoomPath.whole, source: PixelSize, output: PixelSize) {
        self.region = region
        origin = CGPoint(x: region.minX + visible.minX * region.width, y: region.minY + visible.minY * region.height)
        let sourcePerPoint = CGFloat(source.width) / region.width
        let outputPerSource = (
            x: CGFloat(output.width) / (CGFloat(source.width) * visible.width),
            y: CGFloat(output.height) / (CGFloat(source.height) * visible.height)
        )
        sourceToOutput = CGAffineTransform(translationX: -visible.minX * CGFloat(source.width), y: -visible.minY * CGFloat(source.height))
            .concatenating(CGAffineTransform(scaleX: outputPerSource.x, y: outputPerSource.y))
        outputBounds = CGRect(x: 0, y: 0, width: output.width, height: output.height)
        pixelsPerPoint = (sourcePerPoint * outputPerSource.x, sourcePerPoint * outputPerSource.y)
    }

    func point(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - origin.x) * pixelsPerPoint.x, y: (point.y - origin.y) * pixelsPerPoint.y)
    }

    func rect(_ rect: CGRect) -> CGRect {
        CGRect(origin: point(rect.origin), size: CGSize(width: rect.width * pixelsPerPoint.x, height: rect.height * pixelsPerPoint.y))
    }

    func length(_ points: Double) -> CGFloat {
        points * pixelsPerPoint.x
    }
}
