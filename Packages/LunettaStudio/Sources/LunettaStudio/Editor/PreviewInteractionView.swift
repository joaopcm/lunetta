import AppKit
import LunettaCore
import LunettaUI

final class PreviewInteractionView: NSView {
    // ZoomLaneView turns any movement into a drag; 3 pt keeps a click with a little hand shake from moving the camera.
    static let dragThreshold: CGFloat = 3
    static let snapDistance: CGFloat = 8
    private static let outlineWidth: CGFloat = 2
    private static let deleteKeys: Set<UInt16> = [51, 117]

    private enum Mode {
        case move
        case resize
    }

    private struct Press {
        let start: CGPoint
        let rect: CGRect
        let mode: Mode
        var dragging = false
    }

    var cameraFrame: () -> CGRect? = { nil }
    var cameraShape: CameraShape = .circle
    var snapInset: () -> CGFloat = { 0 }
    var isCameraSelected = false {
        didSet { needsDisplay = true }
    }
    var showsOutline = true {
        didSet { needsDisplay = true }
    }
    var onCameraPressed: () -> Void = {}
    var onCameraReleased: () -> Void = {}
    var onCameraChange: (CGRect) -> Void = { _ in }
    var onGestureBegan: () -> Void = {}
    var onGestureEnded: () -> Void = {}
    var onClick: (CGPoint) -> Void = { _ in }
    var onDelete: () -> Void = {}

    private var press: Press?
    private var clickedElsewhere = false
    private var pointerVelocity = PointerVelocity()
    private var glide: (motion: CameraGlide, ticker: FrameTicker)?

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    func cameraRect() -> CGRect? {
        guard let frame = cameraFrame(), bounds.width > 0, bounds.height > 0 else { return nil }
        return CGRect(x: frame.minX * bounds.width, y: frame.minY * bounds.height, width: frame.width * bounds.width, height: frame.height * bounds.height)
    }

    override func mouseDown(with event: NSEvent) {
        settle()
        let point = convert(event.locationInWindow, from: nil)
        guard let rect = cameraRect(), contains(point, in: rect) else {
            press = nil
            clickedElsewhere = true
            return
        }
        clickedElsewhere = false
        let band = min(CameraBubbleGeometry.edgeWidth, min(rect.width, rect.height) / 3)
        press = Press(start: point, rect: rect, mode: contains(point, in: rect.insetBy(dx: band, dy: band)) ? .move : .resize)
        pointerVelocity = PointerVelocity()
        pointerVelocity.add(point, at: event.timestamp)
        window?.makeFirstResponder(self)
        onCameraPressed()
    }

    override func mouseDragged(with event: NSEvent) {
        guard var current = press else { return }
        let point = convert(event.locationInWindow, from: nil)
        pointerVelocity.add(point, at: event.timestamp)
        if !current.dragging {
            guard hypot(point.x - current.start.x, point.y - current.start.y) > Self.dragThreshold else { return }
            current.dragging = true
            press = current
            onGestureBegan()
        }
        let moved = switch current.mode {
        case .move: current.rect.offsetBy(dx: point.x - current.start.x, dy: point.y - current.start.y)
        case .resize: resized(current.rect, from: current.start, to: point)
        }
        let snapped = current.mode == .move && !event.modifierFlags.contains(.command) ? snap(moved) : moved
        onCameraChange(unit(snapped))
    }

    override func mouseUp(with event: NSEvent) {
        if let current = press {
            press = nil
            if current.dragging, !startGlide(after: current, releasedAt: event.timestamp) { onGestureEnded() }
            onCameraReleased()
        } else if clickedElsewhere {
            clickedElsewhere = false
            onClick(convert(event.locationInWindow, from: nil))
        }
    }

    /// The glide stays part of the drag's gesture, so one undo takes back the drag and the slide after it.
    private func startGlide(after press: Press, releasedAt time: TimeInterval) -> Bool {
        guard press.mode == .move, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let rect = cameraRect(),
              let motion = CameraGlide(frame: rect, velocity: pointerVelocity.velocity(releasedAt: time), within: bounds)
        else { return false }
        let ticker = FrameTicker(on: self) { [weak self] seconds in self?.advanceGlide(by: seconds) ?? false }
        glide = (motion, ticker)
        return true
    }

    private func advanceGlide(by seconds: Double) -> Bool {
        guard var motion = glide?.motion, bounds.width > 0, bounds.height > 0 else {
            settle()
            return false
        }
        motion.advance(by: seconds)
        glide?.motion = motion
        onCameraChange(unit(motion.frame))
        if motion.isResting { settle() }
        return !motion.isResting
    }

    private func settle() {
        guard let glide else { return }
        self.glide = nil
        glide.ticker.stop()
        onGestureEnded()
    }

    private func unit(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX / bounds.width, y: rect.minY / bounds.height, width: rect.width / bounds.width, height: rect.height / bounds.height)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if isCameraSelected, modifiers.isEmpty, Self.deleteKeys.contains(event.keyCode) { return onDelete() }
        if isCameraSelected, modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "a" { return }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isCameraSelected, showsOutline, let rect = cameraRect() else { return }
        let path = outline(of: rect.insetBy(dx: -Self.outlineWidth / 2, dy: -Self.outlineWidth / 2))
        path.lineWidth = Self.outlineWidth
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }

    override func resetCursorRects() {
        guard let rect = cameraRect() else { return }
        addCursorRect(rect, cursor: .openHand)
    }

    private func outline(of rect: CGRect) -> NSBezierPath {
        switch cameraShape {
        case .circle: NSBezierPath(ovalIn: rect)
        case .roundedSquare, .roundedRectangle:
            NSBezierPath(
                roundedRect: rect,
                xRadius: StudioFrameRenderer.cameraCornerShare * min(rect.width, rect.height),
                yRadius: StudioFrameRenderer.cameraCornerShare * min(rect.width, rect.height)
            )
        }
    }

    private func contains(_ point: CGPoint, in rect: CGRect) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        return outline(of: rect).contains(point)
    }

    private func resized(_ rect: CGRect, from start: CGPoint, to point: CGPoint) -> CGRect {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let grabbed = hypot(start.x - center.x, start.y - center.y)
        guard grabbed > 0 else { return rect }
        let scale = hypot(point.x - center.x, point.y - center.y) / grabbed
        let size = CGSize(width: rect.width * scale, height: rect.height * scale)
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    private func snap(_ rect: CGRect) -> CGRect {
        let inset = snapInset()
        let dx = Self.nearestShift(edges: (rect.minX, rect.midX, rect.maxX), targets: (inset, bounds.midX, bounds.maxX - inset))
        let dy = Self.nearestShift(edges: (rect.minY, rect.midY, rect.maxY), targets: (inset, bounds.midY, bounds.maxY - inset))
        return rect.offsetBy(dx: dx, dy: dy)
    }

    private static func nearestShift(edges: (CGFloat, CGFloat, CGFloat), targets: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
        let shifts = [targets.0 - edges.0, targets.1 - edges.1, targets.2 - edges.2]
        guard let nearest = shifts.min(by: { abs($0) < abs($1) }), abs(nearest) <= snapDistance else { return 0 }
        return nearest
    }
}
