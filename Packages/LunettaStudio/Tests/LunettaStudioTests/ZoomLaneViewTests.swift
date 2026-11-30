import AppKit
import LunettaCore
import Testing
@testable import LunettaStudio

private func zoom(_ start: Double, _ end: Double, level: Double = 2) -> ZoomSegment {
    ZoomSegment(id: UUID(), start: start, end: end, level: level, spot: CGPoint(x: 0.5, y: 0.5), follow: .lockedThenPans)
}

@MainActor
private final class Lane {
    let view = ZoomLaneView()
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 416 + 2 * TimelineView.handleWidth, height: 44), styleMask: [], backing: .buffered, defer: true)
    var changes: [[ZoomSegment]] = []
    var selections: [Set<UUID>] = []
    var added: [Double] = []
    var gesturesBegan = 0
    var gesturesEnded = 0

    // 400 pt of track over 4 s: 100 pt per second, starting at x = handleWidth.
    init(_ zooms: [ZoomSegment]) {
        view.frame = CGRect(x: 0, y: 0, width: 400 + 2 * TimelineView.handleWidth, height: 44)
        window.contentView?.addSubview(view)
        view.duration = 4
        view.zooms = zooms
        view.onChange = { [unowned self] in changes.append($0) }
        view.onSelect = { [unowned self] in selections.append($0) }
        view.onAdd = { [unowned self] in added.append($0) }
        view.onGestureBegan = { [unowned self] in gesturesBegan += 1 }
        view.onGestureEnded = { [unowned self] in gesturesEnded += 1 }
    }

    func x(_ t: Double) -> CGFloat { view.axis.x(at: t) }

    func event(_ type: NSEvent.EventType, atX x: CGFloat, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(CGPoint(x: x, y: view.bounds.midY), to: nil), modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
        ))
    }

    func drag(fromX start: CGFloat, by dx: CGFloat) throws {
        view.mouseDown(with: try event(.leftMouseDown, atX: start))
        view.mouseDragged(with: try event(.leftMouseDragged, atX: start + dx / 2))
        view.mouseDragged(with: try event(.leftMouseDragged, atX: start + dx))
        view.mouseUp(with: try event(.leftMouseUp, atX: start + dx))
    }

    func key(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
    }
}

@MainActor struct ZoomLaneViewTests {
    @Test func theAxisMatchesTheFilmstripsTrack() {
        let lane = Lane([])
        #expect(lane.x(0) == TimelineView.handleWidth && lane.x(4) == TimelineView.handleWidth + 400)
        #expect(lane.view.axis.time(atX: lane.x(0) + 150) == 1.5)
    }

    @Test func draggingABlockMovesItAndKeepsItsLength() throws {
        let block = zoom(1, 2)
        let lane = Lane([block])

        try lane.drag(fromX: lane.x(1.5), by: 50)

        let moved = try #require(lane.changes.last?.first)
        #expect(moved.id == block.id && moved.start == 1.5 && moved.end == 2.5)
        #expect(lane.selections.last == [block.id])
    }

    @Test func movingStopsAtANeighbourAndTheEnds() throws {
        let lane = Lane([zoom(1, 2), zoom(3, 3.5)])

        try lane.drag(fromX: lane.x(1.5), by: 300)
        #expect(lane.changes.last?.map(\.start) == [2, 3] && lane.changes.last?.map(\.end) == [3, 3.5])
        try lane.drag(fromX: lane.x(1.5), by: -300)
        #expect(lane.changes.last?.map(\.start) == [0, 3])
    }

    @Test func draggingAnEdgeResizesButNotPastANeighbour() throws {
        let lane = Lane([zoom(1, 2), zoom(3, 3.5)])

        try lane.drag(fromX: lane.x(2) - 2, by: 300)
        #expect(lane.changes.last?.map(\.start) == [1, 3] && lane.changes.last?.map(\.end) == [3, 3.5])

        try lane.drag(fromX: lane.x(3) + 2, by: -250)
        #expect(lane.changes.last?.map(\.start) == [1, 2], "the lane hasn't been told about the first resize, so its neighbour still ends at 2")
    }

    @Test func aNarrowBlockStillMovesFromItsMiddle() throws {
        let block = zoom(100, 104)
        let lane = Lane([block])
        lane.view.duration = 400

        try lane.drag(fromX: lane.x(102), by: 50)

        #expect(lane.changes.last?.first?.start == 150 && lane.changes.last?.first?.end == 154)
    }

    @Test func aBlockCantBeShorterThanHalfASecond() throws {
        let lane = Lane([zoom(1, 2)])

        try lane.drag(fromX: lane.x(2) - 2, by: -90)
        #expect(lane.changes.last?.first?.end == 1.5)
        try lane.drag(fromX: lane.x(1) + 2, by: 90)
        #expect(lane.changes.last?.first?.start == 1.5)
    }

    @Test func doubleClickingEmptyLaneAsksToAddAtThatTime() throws {
        let lane = Lane([zoom(1, 2)])

        lane.view.mouseDown(with: try lane.event(.leftMouseDown, atX: lane.x(3), clicks: 2))
        lane.view.mouseUp(with: try lane.event(.leftMouseUp, atX: lane.x(3), clicks: 2))
        lane.view.mouseDown(with: try lane.event(.leftMouseDown, atX: lane.x(1.5), clicks: 2))

        #expect(lane.added == [3])
    }

    @Test func clickingEmptyLaneClearsTheSelection() throws {
        let block = zoom(1, 2)
        let lane = Lane([block])
        lane.view.selection = [block.id]

        lane.view.mouseDown(with: try lane.event(.leftMouseDown, atX: lane.x(3)))

        #expect(lane.selections.last == [])
    }

    @Test func shiftClickAddsToTheSelection() throws {
        let a = zoom(1, 2), b = zoom(3, 3.5)
        let lane = Lane([a, b])
        lane.view.selection = [a.id]

        lane.view.mouseDown(with: try lane.event(.leftMouseDown, atX: lane.x(3.25), modifiers: .shift))

        #expect(lane.selections.last == [a.id, b.id])
    }

    @Test func deleteRemovesTheSelection() throws {
        let a = zoom(1, 2), b = zoom(3, 3.5)
        let lane = Lane([a, b])
        lane.view.selection = [a.id]

        lane.view.keyDown(with: try lane.key("\u{7f}", keyCode: 51))

        #expect(lane.changes.last == [b])
        #expect(lane.selections.last == [])
    }

    @Test func commandASelectsEveryBlock() throws {
        let a = zoom(1, 2), b = zoom(3, 3.5)
        let lane = Lane([a, b])
        #expect(!lane.view.performKeyEquivalent(with: try lane.key("a", keyCode: 0, modifiers: .command)), "only while the lane has focus")
        lane.window.makeFirstResponder(lane.view)

        #expect(lane.view.performKeyEquivalent(with: try lane.key("a", keyCode: 0, modifiers: .command)))

        #expect(lane.selections.last == [a.id, b.id])
    }

    @Test func aDragReportsOneGesture() throws {
        let lane = Lane([zoom(1, 2)])

        try lane.drag(fromX: lane.x(1.5), by: 50)

        #expect(lane.gesturesBegan == 1 && lane.gesturesEnded == 1)
        #expect(lane.changes.count == 2)
    }

    @Test func blocksAreLabelledWithTheirLevel() {
        #expect(ZoomLaneView.label(for: 2) == "2×")
        #expect(ZoomLaneView.label(for: 1.25) == "1.25×")
        #expect(ZoomLaneView.label(for: 1.3) == "1.3×")
    }
}
