import AppKit

public final class TimelineView: NSView {
    private enum Drag {
        case start(grabbedAtX: CGFloat, from: Double)
        case end(grabbedAtX: CGFloat, from: Double)
        case scrub
    }

    private static let handleWidth: CGFloat = 8
    private static let knobDiameter: CGFloat = 6
    private static let verticalInset = knobDiameter
    private static let frameThickness: CGFloat = 2
    private static let filmstripCorner: CGFloat = 6
    private static let gripHeight: CGFloat = 12
    private static let playheadWidth: CGFloat = 2
    private static let endSnapZone = handleWidth / 2

    public var onMoveStart: (Double) -> Void = { _ in }
    public var onMoveEnd: (Double) -> Void = { _ in }
    public var onScrub: (Double) -> Void = { _ in }

    private var duration: Double = 0
    private var range: ClosedRange<Double> = 0...0
    private var playhead: Double = 0
    private var drag: Drag?

    var thumbnails: [CGImage] = [] {
        didSet { needsDisplay = true }
    }

    public func update(duration: Double, range: ClosedRange<Double>, playhead: Double) {
        self.duration = duration
        self.range = range
        self.playhead = playhead
        needsDisplay = true
    }

    private var track: CGRect {
        bounds.insetBy(dx: Self.handleWidth, dy: Self.verticalInset)
    }

    var trackWidth: CGFloat { track.width }

    func x(at time: Double) -> CGFloat {
        guard duration > 0 else { return track.minX }
        return track.minX + track.width * CGFloat(time / duration)
    }

    func time(atX x: CGFloat) -> Double {
        time(0, movedBy: x - track.minX)
    }

    private func time(_ time: Double, movedBy dx: CGFloat) -> Double {
        let track = track
        guard duration > 0, track.width > 0 else { return 0 }
        let moved = time + duration * Double(dx / track.width)
        let movedX = x(at: moved)
        if movedX <= track.minX + Self.endSnapZone { return 0 }
        if movedX >= track.maxX - Self.endSnapZone { return duration }
        return moved
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let track = track
        let start = x(at: range.lowerBound)
        let end = x(at: range.upperBound)

        context.saveGState()
        context.addPath(CGPath(roundedRect: track, cornerWidth: Self.filmstripCorner, cornerHeight: Self.filmstripCorner, transform: nil))
        context.clip()
        drawFilmstrip(in: track, context: context)
        NSColor.black.withAlphaComponent(0.55).setFill()
        CGRect(x: track.minX, y: track.minY, width: start - track.minX, height: track.height).fill()
        CGRect(x: end, y: track.minY, width: track.maxX - end, height: track.height).fill()
        context.restoreGState()

        drawTrimFrame(from: start, to: end, in: track)
        drawPlayhead(at: x(at: playhead), above: track, context: context)
    }

    private func drawFilmstrip(in track: CGRect, context: CGContext) {
        guard !thumbnails.isEmpty else {
            NSColor.quaternaryLabelColor.setFill()
            track.fill()
            return
        }
        let slotWidth = track.width / CGFloat(thumbnails.count)
        for (index, image) in thumbnails.enumerated() {
            let slot = CGRect(x: track.minX + CGFloat(index) * slotWidth, y: track.minY, width: slotWidth, height: track.height)
            let fill = max(slot.width / CGFloat(image.width), slot.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * fill, height: CGFloat(image.height) * fill)
            context.saveGState()
            context.clip(to: slot)
            context.draw(image, in: CGRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height))
            context.restoreGState()
        }
    }

    private func drawTrimFrame(from start: CGFloat, to end: CGFloat, in track: CGRect) {
        let outer = CGRect(x: start - Self.handleWidth, y: track.minY, width: end - start + 2 * Self.handleWidth, height: track.height)
        let inner = CGRect(x: start, y: track.minY + Self.frameThickness, width: end - start, height: track.height - 2 * Self.frameThickness)
        let frame = NSBezierPath(roundedRect: outer, xRadius: Self.handleWidth / 2, yRadius: Self.handleWidth / 2)
        frame.append(NSBezierPath(rect: inner))
        frame.windingRule = .evenOdd
        NSColor.systemYellow.setFill()
        frame.fill()

        NSColor.black.withAlphaComponent(0.5).setFill()
        for handleMidX in [start - Self.handleWidth / 2, end + Self.handleWidth / 2] {
            CGRect(x: handleMidX - 0.5, y: track.midY - Self.gripHeight / 2, width: 1, height: Self.gripHeight).fill()
        }
    }

    private func drawPlayhead(at x: CGFloat, above track: CGRect, context: CGContext) {
        context.saveGState()
        context.setShadow(offset: .zero, blur: 1, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        NSColor.white.setFill()
        CGRect(x: x - Self.playheadWidth / 2, y: bounds.minY, width: Self.playheadWidth, height: track.maxY - bounds.minY).fill()
        let knob = CGRect(x: x - Self.knobDiameter / 2, y: track.maxY, width: Self.knobDiameter, height: Self.knobDiameter)
        NSBezierPath(ovalIn: knob).fill()
        context.restoreGState()
    }

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let start = x(at: range.lowerBound) - Self.handleWidth / 2
        let end = x(at: range.upperBound) + Self.handleWidth / 2
        let toStart = abs(point.x - start)
        let toEnd = abs(point.x - end)
        if min(toStart, toEnd) <= Self.handleWidth {
            drag = toStart < toEnd ? .start(grabbedAtX: point.x, from: range.lowerBound) : .end(grabbedAtX: point.x, from: range.upperBound)
        } else {
            drag = .scrub
            onScrub(time(atX: point.x))
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        switch drag {
        case let .start(grabbedAtX, from): onMoveStart(time(from, movedBy: x - grabbedAtX))
        case let .end(grabbedAtX, from): onMoveEnd(time(from, movedBy: x - grabbedAtX))
        case .scrub: onScrub(time(atX: x))
        case nil: break
        }
    }

    public override func mouseUp(with event: NSEvent) {
        drag = nil
    }
}
