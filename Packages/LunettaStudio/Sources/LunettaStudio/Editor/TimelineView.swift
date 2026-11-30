import AppKit

public final class TimelineView: NSView {
    private enum Drag {
        case start(grabbedAtX: CGFloat, from: Double)
        case end(grabbedAtX: CGFloat, from: Double)
        case scrub
    }

    private static let handleWidth: CGFloat = 8
    private static let verticalInset: CGFloat = 10
    private static let playheadWidth: CGFloat = 2
    private static let endSnapZone = handleWidth / 2

    public var onMoveStart: (Double) -> Void = { _ in }
    public var onMoveEnd: (Double) -> Void = { _ in }
    public var onScrub: (Double) -> Void = { _ in }

    private var duration: Double = 0
    private var range: ClosedRange<Double> = 0...0
    private var playhead: Double = 0
    private var drag: Drag?

    public func update(duration: Double, range: ClosedRange<Double>, playhead: Double) {
        self.duration = duration
        self.range = range
        self.playhead = playhead
        needsDisplay = true
    }

    private var track: CGRect {
        bounds.insetBy(dx: Self.handleWidth * 2, dy: Self.verticalInset)
    }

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
        let track = track
        let start = x(at: range.lowerBound)
        let end = x(at: range.upperBound)
        let corner = Self.handleWidth / 2

        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: corner, yRadius: corner).fill()
        NSColor.controlAccentColor.withAlphaComponent(0.35).setFill()
        CGRect(x: start, y: track.minY, width: end - start, height: track.height).fill()

        NSColor.controlAccentColor.setFill()
        for edge in [start - Self.handleWidth, end] {
            let handle = CGRect(x: edge, y: track.minY, width: Self.handleWidth, height: track.height)
            NSBezierPath(roundedRect: handle, xRadius: corner, yRadius: corner).fill()
        }

        NSColor.labelColor.setFill()
        let playheadX = x(at: playhead) - Self.playheadWidth / 2
        CGRect(x: playheadX, y: bounds.minY + Self.verticalInset / 2, width: Self.playheadWidth, height: bounds.height - Self.verticalInset).fill()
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
