import AppKit
import LunettaCore

final class ZoomLaneView: NSView {
    private enum Drag {
        case move, resizeStart, resizeEnd
    }

    private struct Grab {
        let drag: Drag
        let x: CGFloat
        let index: Int
        let zooms: [ZoomSegment]
    }

    private static let edgeZone: CGFloat = 6
    static let minimumLength = 0.5
    private static let blockInset: CGFloat = 6
    private static let deleteKey: UInt16 = 51
    private static let forwardDeleteKey: UInt16 = 117

    var zooms: [ZoomSegment] = [] {
        didSet { needsDisplay = true }
    }

    var selection: Set<UUID> = [] {
        didSet { needsDisplay = true }
    }

    var duration: Double = 0 {
        didSet { needsDisplay = true }
    }

    var onSelect: (Set<UUID>) -> Void = { _ in }
    var onChange: ([ZoomSegment]) -> Void = { _ in }
    var onGestureBegan: () -> Void = {}
    var onGestureEnded: () -> Void = {}
    var onAdd: (Double) -> Void = { _ in }

    private var grab: Grab?

    var axis: TimelineAxis {
        TimelineAxis(duration: duration, track: bounds.insetBy(dx: TimelineView.handleWidth, dy: 0))
    }

    override var acceptsFirstResponder: Bool { true }

    static func label(for level: Double) -> String {
        String(format: "%g×", level)
    }

    override func draw(_ dirtyRect: NSRect) {
        let axis = axis
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        for zoom in zooms {
            let block = CGRect(x: axis.x(at: zoom.start), y: bounds.minY + Self.blockInset, width: axis.x(at: zoom.end) - axis.x(at: zoom.start), height: bounds.height - 2 * Self.blockInset)
            NSColor.controlAccentColor.withAlphaComponent(selection.contains(zoom.id) ? 0.8 : 0.35).setFill()
            NSBezierPath(roundedRect: block, xRadius: block.height / 2, yRadius: block.height / 2).fill()
            let label = NSAttributedString(string: Self.label(for: zoom.level), attributes: attributes)
            let size = label.size()
            guard size.width + block.height <= block.width else { continue }
            label.draw(at: CGPoint(x: block.midX - size.width / 2, y: block.midY - size.height / 2))
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let x = convert(event.locationInWindow, from: nil).x
        guard let index = zoomIndex(atX: x) else {
            if event.clickCount == 2 { onAdd(axis.time(atX: x)) } else { onSelect([]) }
            return
        }
        let id = zooms[index].id
        onSelect(event.modifierFlags.contains(.shift) ? selection.union([id]) : [id])
        grab = Grab(drag: drag(atX: x, on: zooms[index]), x: x, index: index, zooms: zooms)
        onGestureBegan()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab else { return }
        let axis = axis
        let dt = axis.time(atX: convert(event.locationInWindow, from: nil).x) - axis.time(atX: grab.x)
        var zooms = grab.zooms
        let original = zooms[grab.index]
        let earliest = grab.index > 0 ? zooms[grab.index - 1].end : 0
        let latest = grab.index + 1 < zooms.count ? zooms[grab.index + 1].start : duration
        switch grab.drag {
        case .move:
            let length = original.end - original.start
            let start = min(max(original.start + dt, earliest), latest - length)
            zooms[grab.index].start = start
            zooms[grab.index].end = start + length
        case .resizeStart:
            zooms[grab.index].start = max(min(original.start + dt, original.end - Self.minimumLength), earliest)
        case .resizeEnd:
            zooms[grab.index].end = min(max(original.end + dt, original.start + Self.minimumLength), latest)
        }
        onChange(zooms)
    }

    override func mouseUp(with event: NSEvent) {
        guard grab != nil else { return }
        grab = nil
        onGestureEnded()
    }

    override func keyDown(with event: NSEvent) {
        guard [Self.deleteKey, Self.forwardDeleteKey].contains(event.keyCode), !selection.isEmpty else { return super.keyDown(with: event) }
        onChange(zooms.filter { !selection.contains($0.id) })
        onSelect([])
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
              event.charactersIgnoringModifiers == "a"
        else { return super.performKeyEquivalent(with: event) }
        onSelect(Set(zooms.map(\.id)))
        return true
    }

    private func zoomIndex(atX x: CGFloat) -> Int? {
        let axis = axis
        let distances = zooms.indices.map { index in
            let start = axis.x(at: zooms[index].start)
            let end = axis.x(at: zooms[index].end)
            return (index: index, distance: x < start ? start - x : x > end ? x - end : 0)
        }
        return distances.filter { $0.distance <= Self.edgeZone }.min { $0.distance < $1.distance }?.index
    }

    private func drag(atX x: CGFloat, on zoom: ZoomSegment) -> Drag {
        let start = axis.x(at: zoom.start)
        let end = axis.x(at: zoom.end)
        let grip = min(Self.edgeZone, (end - start) / 3)
        if x < start + grip { return .resizeStart }
        if x > end - grip { return .resizeEnd }
        return .move
    }
}
