import AppKit
import ImageIO
import LunettaCore
import Testing
import UniformTypeIdentifiers
@testable import LunettaStudio

@MainActor
private final class Calls {
    var saved: [RecordingProject] = []
    var closes = 0
    var discardQuestions = 0
    var saveSucceeds = true
}

// Each test writes a synthetic project with AVAssetWriter, which stalls when many run at once (see ProjectExporterTests).
@MainActor @Suite(.serialized) struct RecordingEditorTests {
    private let screen = NSScreen.main ?? NSScreen.screens[0]

    private func open(_ fixture: Fixture, _ calls: Calls) async throws(RenderError) -> RecordingEditor {
        try await RecordingEditor.open(
            project: fixture.project, folder: fixture.folder, on: screen,
            onSave: {
                calls.saved.append($0)
                return calls.saveSucceeds
            },
            onClose: { calls.closes += 1 }
        )
    }

    private func key(
        _ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], isARepeat: Bool = false, in window: NSWindow
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: keyCode
        ))
    }

    private func mouse(_ type: NSEvent.EventType, atX x: CGFloat, on timeline: TimelineView) throws -> NSEvent {
        let window = try #require(timeline.window)
        return try #require(NSEvent.mouseEvent(
            with: type, location: timeline.convert(CGPoint(x: x, y: timeline.bounds.midY), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    private func drag(_ timeline: TimelineView, fromX start: CGFloat, toX end: CGFloat) throws {
        timeline.mouseDown(with: try mouse(.leftMouseDown, atX: start, on: timeline))
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, atX: end, on: timeline))
        timeline.mouseUp(with: try mouse(.leftMouseUp, atX: end, on: timeline))
    }

    // Real playback of a sub-second stretch; 10 s is far past it, so only a stuck player reaches the deadline.
    private func wait(until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !done(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func openingShowsTheWholeRecordingAndNoTrim() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }

        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        #expect(editor.selection.range == 0...4)
        #expect(!editor.isDirty)
    }

    @Test func movingAHandleMakesTheEditorDirtyAndSaveHandsBackTheTrim() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let calls = Calls()
        let editor = try await open(fixture, calls)
        defer { editor.close() }

        editor.timeline.onMoveStart(1)
        #expect(editor.isDirty)
        editor.save()

        #expect(calls.saved.map(\.trim) == [1...4])
        #expect(calls.closes == 0, "the caller closes the window once the save is under way")
        #expect(!editor.isDirty)
    }

    @Test func aSaveThatFailsKeepsTheTrimUnsavedSoClosingStillAsks() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let calls = Calls()
        calls.saveSucceeds = false
        let editor = try await open(fixture, calls)
        defer { editor.close() }
        editor.confirmDiscard = {
            calls.discardQuestions += 1
            return .keepEditing
        }

        editor.timeline.onMoveStart(1)
        editor.save()
        editor.window.sendEvent(try key("\u{1b}", keyCode: 53, in: editor.window))

        #expect(calls.saved.map(\.trim) == [1...4])
        #expect(editor.isDirty)
        #expect(calls.discardQuestions == 1)
        #expect(calls.closes == 0)
    }

    @Test func aSavedTrimReopensAtItsHandles() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.trim = 1...3

        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        #expect(editor.selection.range == 1...3)
        #expect(!editor.isDirty)
    }

    @Test func aProjectMissingItsMediaRefusesToOpenAndNamesTheFile() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.folder.appending(path: "part-1.screen.mp4"))

        await #expect(throws: RenderError.missingMedia(file: "part-1.screen.mp4")) {
            _ = try await open(fixture, Calls())
        }
    }

    @Test func commandZUndoesATrim() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.timeline.onMoveStart(1)
        #expect(editor.window.performKeyEquivalent(with: try key("z", keyCode: 6, modifiers: .command, in: editor.window)))
        #expect(editor.selection.range == 0...4)
        #expect(!editor.isDirty)

        #expect(editor.window.performKeyEquivalent(with: try key("Z", keyCode: 6, modifiers: [.command, .shift], in: editor.window)))
        #expect(editor.selection.range == 1...4)
    }

    @Test func aHandleDragIsOneUndoStep() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        let timeline = editor.timeline
        let grab = timeline.x(at: 4) + 4

        timeline.mouseDown(with: try mouse(.leftMouseDown, atX: grab, on: timeline))
        for x in [grab - 10, grab - 20, timeline.x(at: 2) + 4] {
            timeline.mouseDragged(with: try mouse(.leftMouseDragged, atX: x, on: timeline))
        }
        timeline.mouseUp(with: try mouse(.leftMouseUp, atX: timeline.x(at: 2) + 4, on: timeline))
        #expect(abs(editor.selection.range.upperBound - 2) < 1e-9)

        editor.undo()
        #expect(editor.selection.range == 0...4)
    }

    @Test func undoMovesThePlaybackEndWithTheTrim() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.timeline.onMoveEnd(3)
        editor.undo()

        #expect(editor.playbackEnd == 4)
    }

    @Test func savingWritesZoomsIntoTheProject() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let calls = Calls()
        let editor = try await open(fixture, calls)
        defer { editor.close() }

        editor.document.apply { $0.zooms.append(ZoomSegment(id: UUID(), start: 1, end: 2, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)) }
        #expect(editor.isDirty)
        editor.save()

        #expect(calls.saved.last?.zooms.count == 1)
        #expect(calls.saved.last?.zooms == editor.zooms)
        #expect(!editor.isDirty)
    }

    @Test func aSavedProjectsZoomsReopenUnchanged() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.zooms = [ZoomSegment(id: UUID(), start: 1, end: 2, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)]

        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        #expect(editor.zooms == fixture.project.zooms)
        #expect(!editor.isDirty)
    }

    @Test func theZoomLaneSitsUnderTheFilmstripOnTheSameAxis() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        let block = ZoomSegment(id: UUID(), start: 1, end: 2, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)
        fixture.project.zooms = [block]
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        editor.window.contentView?.layoutSubtreeIfNeeded()

        let lane = editor.zoomLane
        let filmstrip = editor.timeline
        #expect(lane.zooms == [block])
        #expect(lane.frame.maxY < filmstrip.frame.minY)
        let laneX = lane.convert(CGPoint(x: lane.axis.x(at: 2.5), y: 0), to: nil).x
        let filmstripX = filmstrip.convert(CGPoint(x: filmstrip.x(at: 2.5), y: 0), to: nil).x
        #expect(abs(laneX - filmstripX) < 1e-9)
    }

    @Test func draggingAZoomInTheLaneIsOneUndoStepAndSelectsIt() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        let block = ZoomSegment(id: UUID(), start: 1, end: 2, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)
        fixture.project.zooms = [block]
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        editor.window.contentView?.layoutSubtreeIfNeeded()
        let lane = editor.zoomLane
        func event(_ type: NSEvent.EventType, at t: Double) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: lane.convert(CGPoint(x: lane.axis.x(at: t), y: lane.bounds.midY), to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: editor.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }

        lane.mouseDown(with: try event(.leftMouseDown, at: 1.5))
        lane.mouseDragged(with: try event(.leftMouseDragged, at: 2))
        lane.mouseDragged(with: try event(.leftMouseDragged, at: 2.5))
        lane.mouseUp(with: try event(.leftMouseUp, at: 2.5))

        #expect(abs(editor.zooms[0].start - 2) < 1e-9 && abs(editor.zooms[0].end - 3) < 1e-9)
        #expect(lane.zooms == editor.zooms)
        #expect(lane.selection == [block.id])
        editor.undo()
        #expect(editor.zooms == [block])
    }

    private func lockedZoom(_ start: Double, _ end: Double) -> ZoomSegment {
        ZoomSegment(id: UUID(), start: start, end: end, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)
    }

    private func pressZ(_ editor: RecordingEditor) throws {
        editor.window.sendEvent(try key("z", keyCode: 6, in: editor.window))
    }

    @Test func addZoomPutsADefaultZoomAtThePlayhead() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.timeline.onScrub(1)
        try pressZ(editor)

        let added = try #require(editor.zooms.first)
        #expect(editor.zooms.count == 1)
        #expect(added.start == 1 && added.end == 4 && added.level == ZoomLevels.defaultLevel && added.follow == .lockedThenPans)
        #expect(editor.selectedZooms == [added.id])
        // The fixture's pointer sits at (260, 220) in a (100, 100, 320, 240) area.
        #expect(abs(added.spot.x - 0.5) < 1e-9 && abs(added.spot.y - 0.5) < 1e-9)
    }

    @Test func zIsTheLetterWhereverTheKeyboardPutsIt() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        editor.timeline.onScrub(0.5)

        editor.window.sendEvent(try key("w", keyCode: 6, in: editor.window))
        #expect(editor.zooms.isEmpty, "QWERTZ/AZERTY: the Z key position types another letter")
        editor.window.sendEvent(try key("z", keyCode: 13, in: editor.window))
        #expect(editor.zooms.count == 1, "AZERTY's Z sits where QWERTY has W")
        editor.timeline.onScrub(3.6)
        editor.window.sendEvent(try key("z", keyCode: 6, isARepeat: true, in: editor.window))
        #expect(editor.zooms.count == 1, "a held Z adds once")
    }

    @Test func aTrimEditKeepsTheCompositorAndAZoomEditRedrawsIt() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        let opened = try #require(editor.videoComposition)

        editor.timeline.onMoveEnd(3)
        #expect(editor.videoComposition === opened)

        try pressZ(editor)
        #expect(editor.videoComposition !== opened)
    }

    @Test func addZoomStopsAtTheNextZoomAndSkipsWhenThereIsNoRoom() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.zooms = [lockedZoom(2.5, 3.5)]
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.timeline.onScrub(1)
        editor.transport.addZoomButton.performClick(nil)
        #expect(editor.zooms.map(\.start) == [1, 2.5] && editor.zooms.map(\.end) == [2.5, 3.5])

        editor.timeline.onScrub(3.7)
        try pressZ(editor)
        #expect(editor.zooms.count == 2, "0.3 s before the end is too little room")
        editor.timeline.onScrub(3)
        try pressZ(editor)
        #expect(editor.zooms.count == 2, "inside a zoom there is no room")
    }

    @Test func autoZoomAddsZoomsAsOneUndoStep() async throws {
        let fixture = try await Fixture.make(extraEvents: [[.click(t: 1000.5, x: 200, y: 200), .click(t: 1001, x: 240, y: 200)], []])
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.transport.autoZoomButton.performClick(nil)
        #expect(editor.zooms.count == 1)
        #expect(editor.selectedZooms == Set(editor.zooms.map(\.id)))

        #expect(editor.window.performKeyEquivalent(with: try key("z", keyCode: 6, modifiers: .command, in: editor.window)))
        #expect(editor.zooms.isEmpty)
    }

    @Test func deleteRemovesAnAddedZoomWithoutClickingTheLane() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        try pressZ(editor)
        #expect(editor.zooms.count == 1)
        editor.window.sendEvent(try key("\u{7f}", keyCode: 51, in: editor.window))

        #expect(editor.zooms.isEmpty)
    }

    @Test func commandASelectsEveryZoomAfterAutoZoomWithoutClickingTheLane() async throws {
        var fixture = try await Fixture.make(extraEvents: [[.click(t: 1000.5, x: 200, y: 200), .click(t: 1001, x: 240, y: 200)], []])
        defer { fixture.remove() }
        fixture.project.zooms = [lockedZoom(3.4, 3.9)]
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.transport.autoZoomButton.performClick(nil)
        #expect(editor.zooms.count == 2 && editor.selectedZooms.count == 1)
        #expect(editor.window.performKeyEquivalent(with: try key("a", keyCode: 0, modifiers: .command, in: editor.window)))
        #expect(editor.selectedZooms.count == 2)
        editor.window.sendEvent(try key("\u{7f}", keyCode: 51, in: editor.window))

        #expect(editor.zooms.isEmpty)
    }

    @Test func autoZoomWithNothingToZoomSaysSo() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.transport.autoZoomButton.performClick(nil)

        #expect(editor.zooms.isEmpty)
        #expect(editor.caption == "No clicks to zoom into")
        #expect(!editor.document.canUndo)
    }

    @Test func selectingAZoomShowsTheInspectorAndSeeksIntoIt() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        let block = lockedZoom(1, 3)
        fixture.project.zooms = [block]
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        #expect(editor.previewTrailing.constant == 0)

        editor.zoomLane.onSelect([block.id])

        #expect(editor.previewTrailing.constant == -252)
        #expect(abs(editor.playhead - 1.6) < 1e-9)
        #expect(!editor.isPlaying)
        editor.zoomLane.onSelect([])
        #expect(editor.previewTrailing.constant == 0)
    }

    @Test func theInspectorsLevelChangesEverySelectedZoom() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.zooms = [lockedZoom(0.5, 1), lockedZoom(1.5, 2), lockedZoom(3, 3.5)]
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.zoomLane.onSelect(Set(editor.zooms.prefix(2).map(\.id)))
        editor.inspector.onLevel(2.5)
        #expect(editor.zooms.map(\.level) == [2.5, 2.5, 2])

        editor.inspector.onFollow(.lockedThenPans)
        #expect(editor.zooms.map(\.follow) == [.lockedThenPans, .lockedThenPans, .locked])

        editor.inspector.onApplyToAll()
        #expect(editor.zooms.map(\.level) == [2.5, 2.5, 2.5])
    }

    @Test func clickingThePreviewSetsTheSpot() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        let block = lockedZoom(1, 3)
        fixture.project.zooms = [block]
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        editor.zoomLane.onSelect([block.id])
        editor.timeline.onScrub(2)

        editor.previewClicked(at: CGPoint(x: editor.previewFrame.width, y: editor.previewFrame.height))

        let spot = try #require(editor.zooms.first?.spot)
        #expect(abs(spot.x - 0.75) < 1e-6 && abs(spot.y - 0.75) < 1e-6, "\(spot)")
    }

    @Test func clickingThePreviewWithoutOneSelectedZoomChangesNothing() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.zooms = [lockedZoom(1, 3)]
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.previewClicked(at: .zero)

        #expect(editor.zooms == fixture.project.zooms)
    }

    @Test func editsReachTheRenderer() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        try pressZ(editor)
        #expect(!editor.zooms.isEmpty && editor.renderer.zooms == editor.zooms)
        editor.undo()
        #expect(editor.renderer.zooms.isEmpty)
    }

    @Test func theUndoButtonsFollowTheHistory() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        let transport = editor.transport
        #expect(!transport.undoButton.isEnabled && !transport.redoButton.isEnabled)

        editor.timeline.onMoveEnd(3)
        #expect(transport.undoButton.isEnabled && !transport.redoButton.isEnabled)
        transport.undoButton.performClick(nil)
        #expect(editor.selection.range == 0...4)
        #expect(!transport.undoButton.isEnabled && transport.redoButton.isEnabled)
        transport.redoButton.performClick(nil)
        #expect(editor.selection.range == 0...3)
    }

    @Test func savingWithNoChangesJustCloses() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let calls = Calls()
        let editor = try await open(fixture, calls)

        editor.save()

        #expect(calls.saved.isEmpty)
        #expect(calls.closes == 1)
    }

    @Test func handlesDraggedToOrPastTheEndsLandExactlyOnThemAndLeaveNoTrim() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        let timeline = editor.timeline

        timeline.onMoveStart(1)
        timeline.onMoveEnd(3)
        timeline.onMoveStart(timeline.time(atX: timeline.bounds.minX - 40))
        timeline.onMoveEnd(timeline.time(atX: timeline.bounds.maxX))

        #expect(editor.selection.range == 0...4)
        #expect(editor.selection.projectTrim == nil)
        #expect(!editor.isDirty)
    }

    @Test func cancellingADirtyTrimAsksFirstAndKeepEditingKeepsTheWindow() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let calls = Calls()
        let editor = try await open(fixture, calls)
        var answer = DiscardChoice.keepEditing
        editor.confirmDiscard = {
            calls.discardQuestions += 1
            return answer
        }
        editor.timeline.onMoveEnd(2)

        editor.window.sendEvent(try key("\u{1b}", keyCode: 53, in: editor.window))
        #expect(calls.discardQuestions == 1)
        #expect(calls.closes == 0)
        #expect(editor.selection.range == 0...2)

        answer = .discard
        #expect(editor.window.performKeyEquivalent(with: try key("w", keyCode: 13, modifiers: .command, in: editor.window)))
        #expect(calls.discardQuestions == 2)
        #expect(calls.closes == 1)
        #expect(calls.saved.isEmpty)
    }

    @Test func cancellingAnUntouchedEditorClosesWithoutAsking() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let calls = Calls()
        let editor = try await open(fixture, calls)
        editor.confirmDiscard = {
            calls.discardQuestions += 1
            return .keepEditing
        }

        editor.window.sendEvent(try key("\u{1b}", keyCode: 53, in: editor.window))

        #expect(calls.discardQuestions == 0)
        #expect(calls.closes == 1)
    }

    @Test func spacePlaysAndPausesAndCommandSSaves() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let calls = Calls()
        let editor = try await open(fixture, calls)
        defer { editor.close() }
        let space = try key(" ", keyCode: 49, in: editor.window)

        editor.window.sendEvent(space)
        #expect(editor.isPlaying)
        editor.window.sendEvent(space)
        #expect(!editor.isPlaying)

        editor.timeline.onMoveEnd(3)
        #expect(editor.window.performKeyEquivalent(with: try key("s", keyCode: 1, modifiers: .command, in: editor.window)))
        #expect(calls.saved.map(\.trim) == [0...3])
    }

    @Test func theTimeLabelShowsOutputTimeInsideTheTrim() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.timeline.onMoveStart(1)
        editor.timeline.onScrub(3.5)
        #expect(editor.transport.timeText == "00:02 / 00:03")

        editor.timeline.onScrub(0.5)
        #expect(editor.transport.timeText == "00:00 / 00:03", "a scrub before the start handle stops at it")
    }

    @Test func holdingSpaceDoesNotToggleOnEveryRepeat() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.window.sendEvent(try key(" ", keyCode: 49, in: editor.window))
        editor.window.sendEvent(try key(" ", keyCode: 49, isARepeat: true, in: editor.window))

        #expect(editor.isPlaying)
    }

    @Test func playbackEndsAtTheEndHandle() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        #expect(editor.playbackEnd == 4)

        editor.timeline.onMoveEnd(3)
        #expect(editor.playbackEnd == 3)
        editor.timeline.onMoveEnd(3.5)
        #expect(editor.playbackEnd == 3.5)
    }

    @Test func playingFromTheEndHandleStartsAgainFromTheStartHandle() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        editor.timeline.onMoveStart(1)
        editor.timeline.onMoveEnd(3)
        #expect(editor.playhead == 3)

        editor.window.sendEvent(try key(" ", keyCode: 49, in: editor.window))

        #expect(editor.isPlaying)
        #expect(editor.playhead == 1)
    }

    @Test func playbackStopsAtTheEndHandleAndParksThePlayheadOnIt() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        editor.timeline.onMoveEnd(0.5)

        editor.window.sendEvent(try key(" ", keyCode: 49, in: editor.window))
        try await wait { !editor.isPlaying && editor.playhead == 0.5 }

        #expect(!editor.isPlaying)
        #expect(editor.playhead == 0.5)
        #expect(editor.transport.timeText == "00:00 / 00:00")
    }

    @Test func pausingLeavesThePlayheadWhereThePlayerStopped() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        let space = try key(" ", keyCode: 49, in: editor.window)

        editor.window.sendEvent(space)
        try await wait { editor.playerTime > 0.3 }
        editor.window.sendEvent(space)
        let pausedAt = editor.playhead
        try await wait { editor.playerTime == pausedAt }

        #expect(!editor.isPlaying)
        #expect(editor.playhead == pausedAt)
        #expect(editor.playhead == editor.selection.clampPlayhead(editor.playerTime))
    }

    @Test func aHandleGrabbedOffCentreMovesByTheDragNotToTheCursor() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        let timeline = editor.timeline
        timeline.onMoveStart(1)
        timeline.onMoveEnd(3)
        let grab = timeline.x(at: 1) - 6

        try drag(timeline, fromX: grab, toX: grab)
        #expect(editor.selection.range == 1...3)

        try drag(timeline, fromX: grab, toX: grab + timeline.x(at: 2) - timeline.x(at: 1))
        #expect(abs(editor.selection.range.lowerBound - 2) < 1e-9, "\(editor.selection.range)")
    }

    @Test func releasingAHandleJustInsideATrackEndLandsExactlyOnIt() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        let timeline = editor.timeline
        timeline.onMoveStart(1)
        timeline.onMoveEnd(3)

        try drag(timeline, fromX: timeline.x(at: 1) - 4, toX: timeline.x(at: 0) - 4 + 3)
        try drag(timeline, fromX: timeline.x(at: 3) + 4, toX: timeline.x(at: 4) + 4 - 3)

        #expect(editor.selection.range == 0...4)
        #expect(!editor.isDirty)
        #expect(timeline.time(atX: timeline.x(at: 0) + 3) == 0)
        #expect(timeline.time(atX: timeline.x(at: 4) - 3) == 4)
        #expect(timeline.time(atX: timeline.x(at: 0) + 8) > 0)
    }

    @Test func theDockHasPlayAndSaveAndNoCancel() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let calls = Calls()
        let editor = try await open(fixture, calls)
        defer { editor.close() }

        let titles = editor.transport.allSubviews.compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty }
        #expect(titles == ["Save"])
        #expect(editor.transport.playButton.accessibilityLabel() == "Play")

        editor.timeline.onMoveEnd(3)
        editor.transport.saveButton.performClick(nil)
        #expect(calls.saved.map(\.trim) == [0...3])
    }

    @Test func thePlayButtonLabelFollowsPlayback() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.transport.playButton.performClick(nil)
        #expect(editor.isPlaying)
        #expect(editor.transport.playButton.accessibilityLabel() == "Pause")
    }

    @Test func theWindowLooksLikeAnnotate() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        let window = editor.window

        #expect(window.styleMask.isSuperset(of: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]))
        #expect(window.titlebarAppearsTransparent)
        #expect(window.titleVisibility == .hidden)
        #expect(window.title == fixture.project.output.file.lastPathComponent)
        #expect(window.tabbingMode == .disallowed)
        #expect(window.contentMinSize == RecordingEditor.minimumContentSize)
    }

    @Test func theMinimumWindowStillFitsTheChrome() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.window.setContentSize(RecordingEditor.minimumContentSize)
        editor.window.contentView?.layoutSubtreeIfNeeded()

        #expect(editor.window.contentView?.frame.size == RecordingEditor.minimumContentSize)
        let preview = editor.previewFrame
        #expect(preview.width > 0 && preview.height > 0)
        #expect(editor.timelinePanel.frame.minY >= editor.transport.frame.maxY)
        #expect(preview.minY >= editor.timelinePanel.frame.maxY)
        #expect(preview.maxY <= editor.window.contentLayoutRect.maxY)
    }

    @Test(arguments: [CGSize(width: 1600, height: 500), CGSize(width: 500, height: 1200)])
    func thePreviewKeepsTheVideosShapeSoNoBarsAreDrawn(window size: CGSize) async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.window.setContentSize(size)
        editor.window.contentView?.layoutSubtreeIfNeeded()

        let preview = editor.previewFrame
        let output = CGFloat(320) / 240
        // AppKit rounds each edge to a backing pixel: on CI's 1× screen a preview centred at y 462.5, 375 tall came out
        // (0, 463, 500, 374), 1 pt short in height but 1.33 pt off when read as width (run 46463220385).
        let offByWidth = abs(preview.width - preview.height * output)
        let offByHeight = abs(preview.height - preview.width / output)
        #expect(min(offByWidth, offByHeight) <= 1, "\(preview)")
        #expect(preview.minX >= 0 && preview.maxX <= size.width)
        #expect(preview.minY >= editor.timelinePanel.frame.maxY)
        #expect(preview.maxY <= editor.window.contentLayoutRect.maxY)
        let available = CGSize(width: size.width, height: editor.window.contentLayoutRect.maxY - editor.timelinePanel.frame.maxY - 16)
        #expect(abs(preview.width - available.width) <= 1 || abs(preview.height - available.height) <= 1, "fills one side: \(preview) in \(available)")
        #expect(editor.transport.frame.height == editor.transport.fittingSize.height, "the dock keeps its height: \(editor.transport.frame)")
        #expect(editor.transport.frame.minY == 16, "the chrome stays at the bottom")
    }

    @Test func thePreviewIsRenderedForTheWholeScreenSoGrowingTheWindowStaysSharp() {
        let macBookAir = CGRect(x: 0, y: 0, width: 1512, height: 945)

        #expect(RecordingEditor.compositionSize(for: PixelSize(width: 3840, height: 2160), scale: 2, visible: macBookAir) == PixelSize(width: 3024, height: 1700))
        #expect(RecordingEditor.compositionSize(for: PixelSize(width: 1280, height: 720), scale: 2, visible: macBookAir) == PixelSize(width: 1280, height: 720), "never upscales")
        #expect(RecordingEditor.compositionSize(for: PixelSize(width: 1080, height: 1920), scale: 2, visible: macBookAir) == PixelSize(width: 1062, height: 1890), "a tall recording fits the height")
        #expect(RecordingEditor.compositionSize(for: PixelSize(width: 3840, height: 2160), scale: 1, visible: macBookAir) == PixelSize(width: 1512, height: 850), "a non-Retina screen")
    }

    private func show(_ editor: RecordingEditor) {
        _ = NSApplication.shared
        editor.show(on: screen)
    }

    @Test func theFilmstripWaitsForTheWindowToBeOnScreenThenFillsIn() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        #expect(!editor.filmstrip.isGenerating, "before show(on:) the window's scale isn't the screen's yet")

        show(editor)
        try await wait { !editor.filmstrip.isGenerating && editor.timeline.thumbnails.contains { $0 != nil } }

        #expect(editor.timeline.thumbnails.allSatisfy { $0 != nil })
    }

    @Test func thumbnailsAreSizedForTheTrackTheyAreDrawnIn() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        show(editor)
        try await wait { !editor.filmstrip.isGenerating && editor.timeline.thumbnails.contains { $0 != nil } }

        let track = editor.timeline.trackSize
        let aspect = CGFloat(320) / 240
        #expect(track.height == editor.timeline.bounds.height - 12, "the track sits inside the lane, clear of the playhead knob")
        #expect(editor.timeline.thumbnails.count == Int((track.width / (track.height * aspect)).rounded(.up)))
        let image = try #require(editor.timeline.thumbnails.first ?? nil)
        #expect(abs(CGFloat(image.height) - track.height * editor.window.backingScaleFactor) <= 1, "\(image.width)x\(image.height)")
    }

    @Test func zoomingTheWindowRefillsTheFilmstripForItsNewWidth() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        show(editor)
        try await wait { !editor.filmstrip.isGenerating && editor.timeline.thumbnails.contains { $0 != nil } }
        let before = editor.timeline.thumbnails.count

        editor.window.setContentSize(CGSize(width: editor.window.frame.width * 2, height: editor.window.frame.height))

        #expect(editor.timeline.thumbnails.count > before)
        #expect(editor.timeline.thumbnails.allSatisfy { $0 != nil }, "cached frames fill the new slots while theirs are made")
        try await wait { !editor.filmstrip.isGenerating }
        #expect(!editor.filmstrip.isGenerating)
    }

    private func slotCount(_ editor: RecordingEditor) -> Int {
        let track = editor.timeline.trackSize
        return FilmstripLayout.slots(duration: editor.selection.duration, trackWidth: track.width, slotWidth: editor.timeline.thumbnailSize.width).count
    }

    @Test func aLiveResizeLaysTheFilmstripOutForEachWidthFromCachedFramesThenMakesTheMissingOnesAtTheEnd() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        show(editor)
        try await wait { !editor.filmstrip.isGenerating && editor.timeline.thumbnails.contains { $0 != nil } }
        let before = editor.timeline.thumbnails.count

        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: editor.window)
        editor.window.setContentSize(CGSize(width: editor.window.frame.width * 2, height: editor.window.frame.height))

        #expect(editor.timeline.thumbnails.count > before)
        #expect(editor.timeline.thumbnails.count == slotCount(editor), "a slot for every thumbnail width of the track as it is now")
        #expect(editor.timeline.thumbnails.allSatisfy { $0 != nil }, "cached frames stand in")
        #expect(!editor.filmstrip.isGenerating, "nothing is made while the mouse is down")

        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: editor.window)
        #expect(editor.filmstrip.isGenerating)
        try await wait { !editor.filmstrip.isGenerating }
        #expect(editor.timeline.thumbnails.count == slotCount(editor))
    }

    @Test func restoringAMinimizedWindowCatchesTheFilmstripUp() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        show(editor)
        try await wait { !editor.filmstrip.isGenerating && editor.timeline.thumbnails.contains { $0 != nil } }

        editor.window.orderOut(nil)
        editor.window.setContentSize(CGSize(width: editor.window.frame.width * 2, height: editor.window.frame.height))
        #expect(editor.timeline.thumbnails.count != slotCount(editor), "a hidden window isn't refreshed")
        editor.window.orderFront(nil)
        NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: editor.window)

        #expect(editor.timeline.thumbnails.count == slotCount(editor))
        try await wait { !editor.filmstrip.isGenerating }
    }

    @Test func aResizeAfterClosingStartsNothing() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())

        editor.close()
        editor.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: editor.window))
        editor.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: editor.window))

        #expect(!editor.filmstrip.isGenerating)
    }

    @Test func arrowsStepOneFrameAndShiftArrowsOneSecond() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        let frame = 1 / Double(editor.selection.frameRate.rawValue)
        editor.timeline.onScrub(1)

        editor.window.sendEvent(try key("\u{F703}", keyCode: 124, in: editor.window))
        #expect(abs(editor.playhead - (1 + frame)) < 1e-9)
        editor.window.sendEvent(try key("\u{F702}", keyCode: 123, modifiers: .shift, in: editor.window))
        #expect(abs(editor.playhead - frame) < 1e-9)
    }

    @Test func steppingStopsAtTheTrimHandles() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }
        editor.timeline.onMoveStart(1)
        editor.timeline.onMoveEnd(3)

        editor.window.sendEvent(try key("\u{F703}", keyCode: 124, modifiers: .shift, in: editor.window))
        #expect(editor.playhead == editor.selection.clampPlayhead(4))
        editor.timeline.onScrub(1)
        editor.window.sendEvent(try key("\u{F702}", keyCode: 123, in: editor.window))
        #expect(editor.playhead == 1)
    }

    @Test func steppingWhilePlayingPausesFirst() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture, Calls())
        defer { editor.close() }

        editor.window.sendEvent(try key(" ", keyCode: 49, in: editor.window))
        editor.window.sendEvent(try key("\u{F703}", keyCode: 124, in: editor.window))

        #expect(!editor.isPlaying)
    }

    @Test func thePreviewFitsTheOutputIntoTheScreenLikeAPinnedScreenshot() {
        let macBookAir = CGRect(x: 0, y: 0, width: 1512, height: 945)

        let area = RecordingEditor.previewArea(for: PixelSize(width: 3840, height: 2160), scale: 2, visible: macBookAir)

        #expect(area == CGSize(width: 907, height: 510), "1920x1080 pt fitted to 0.6 of 1512 wide is 907.2x510.3")
        #expect(RecordingEditor.previewArea(for: PixelSize(width: 320, height: 240), scale: 2, visible: macBookAir) == CGSize(width: 160, height: 120))
    }
}


@MainActor @Suite(.serialized) struct CameraEditingTests {
    private let screen = NSScreen.main ?? NSScreen.screens[0]
    private static let placedInTheMiddle = CameraLayout(placement: CameraPlacement(center: CGPoint(x: 0.5, y: 0.5), height: 0.45), shape: .circle, border: true)

    private func open(_ fixture: Fixture, _ calls: CameraCalls = CameraCalls()) async throws(RenderError) -> RecordingEditor {
        try await RecordingEditor.open(
            project: fixture.project, folder: fixture.folder, on: screen,
            onSave: {
                calls.saved.append($0)
                return true
            },
            onClose: {}
        )
    }

    private func event(_ type: NSEvent.EventType, at point: CGPoint, on view: NSView, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let window = try #require(view.window)
        return try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    private func click(_ view: NSView, at point: CGPoint) throws {
        view.mouseDown(with: try event(.leftMouseDown, at: point, on: view))
        view.mouseUp(with: try event(.leftMouseUp, at: point, on: view))
    }

    private func drag(_ view: NSView, from start: CGPoint, to end: CGPoint, modifiers: NSEvent.ModifierFlags = []) throws {
        view.mouseDown(with: try event(.leftMouseDown, at: start, on: view, modifiers: modifiers))
        view.mouseDragged(with: try event(.leftMouseDragged, at: end, on: view, modifiers: modifiers))
        view.mouseUp(with: try event(.leftMouseUp, at: end, on: view, modifiers: modifiers))
    }

    private func key(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
    }

    private func cameraCenter(_ editor: RecordingEditor) throws -> CGPoint {
        let rect = try #require(editor.interaction.cameraRect())
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    private func zoom(_ start: Double, _ end: Double) -> ZoomSegment {
        ZoomSegment(id: UUID(), start: start, end: end, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)
    }

    @Test func aClickOnTheCameraSelectsItWithoutPlacingIt() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture)
        defer { editor.close() }

        try click(editor.interaction, at: try cameraCenter(editor))

        #expect(editor.isCameraSelected)
        #expect(editor.document.state.camera == nil)
        #expect(!editor.cameraInspector.isHidden)
        #expect(editor.previewTrailing.constant == -(ZoomInspector.width + 32))
        #expect(!editor.isDirty)
    }

    @Test func draggingTheCameraPlacesItAndOneUndoFollowsTheRecordingAgain() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture)
        defer { editor.close() }
        let start = try cameraCenter(editor)

        try drag(editor.interaction, from: start, to: CGPoint(x: start.x + 40, y: start.y + 30), modifiers: .command)

        let placement = try #require(editor.document.state.camera?.placement)
        #expect(placement.center.x > 0.15)
        #expect(editor.renderer.camera.layout?.placement == placement)
        #expect(editor.window.performKeyEquivalent(with: try key("z", keyCode: 6, modifiers: .command, in: editor.window)))
        #expect(editor.document.state.camera == nil)
        #expect(!editor.isDirty)
    }

    @Test func draggingTheEdgeResizesAroundTheCentreWithinTheRange() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.camera = Self.placedInTheMiddle
        let editor = try await open(fixture)
        defer { editor.close() }
        // CI's 1× screen gave a preview small enough that a 5% pull stayed under the 3 pt drag threshold (run 46543980955).
        editor.window.setContentSize(CGSize(width: 1200, height: 900))
        editor.window.contentView?.layoutSubtreeIfNeeded()
        let rect = try #require(editor.interaction.cameraRect())
        #expect(rect.width * 0.05 > 2 * PreviewInteractionView.dragThreshold, "\(rect)")
        let grab = CGPoint(x: rect.maxX - 4, y: rect.midY)
        let pulled = CGPoint(x: rect.midX + (grab.x - rect.midX) * 0.95, y: rect.midY)

        try drag(editor.interaction, from: grab, to: pulled, modifiers: .command)

        let placement = try #require(editor.document.state.camera?.placement)
        #expect(abs(placement.height - 0.45 * 0.95) < 2e-3, "\(placement.height)")
        #expect(abs(placement.center.x - 0.5) < 1e-6 && abs(placement.center.y - 0.5) < 1e-6)
    }

    @Test func resizingWithoutCommandKeepsTheCentre() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.camera = CameraLayout(placement: CameraPlacement(center: CGPoint(x: 0.3, y: 0.3), height: 0.45), shape: .circle, border: true)
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.window.setContentSize(CGSize(width: 1200, height: 900))
        editor.window.contentView?.layoutSubtreeIfNeeded()
        let before = try #require(editor.document.state.camera?.placement)
        let rect = try #require(editor.interaction.cameraRect())
        let grab = CGPoint(x: rect.maxX - 3, y: rect.midY)

        try drag(editor.interaction, from: grab, to: CGPoint(x: grab.x - 0.1 * (grab.x - rect.midX), y: grab.y))

        let after = try #require(editor.document.state.camera?.placement)
        #expect(after.height < before.height)
        #expect(abs(after.center.x - before.center.x) < 1e-6 && abs(after.center.y - before.center.y) < 1e-6, "\(before.center) → \(after.center)")
    }

    @Test func itSnapsToTheMiddleAndCommandSkipsSnapping() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.camera = CameraLayout(placement: CameraPlacement(center: CGPoint(x: 0.4, y: 0.5), height: 0.4), shape: .circle, border: true)
        let editor = try await open(fixture)
        defer { editor.close() }
        let start = try cameraCenter(editor)
        let width = editor.interaction.bounds.width
        let nearlyMiddle = CGPoint(x: start.x + 0.1 * width - 5, y: start.y)

        try drag(editor.interaction, from: start, to: nearlyMiddle)
        let snapped = try #require(editor.document.state.camera?.placement)
        #expect(abs(snapped.center.x - 0.5) < 1e-6, "\(snapped.center.x)")

        editor.undo()
        try drag(editor.interaction, from: start, to: nearlyMiddle, modifiers: .command)
        let free = try #require(editor.document.state.camera?.placement)
        #expect(abs(free.center.x - (0.5 - 5 / width)) < 1e-3, "\(free.center.x)")
    }

    @Test func aClickOutsideTheCameraWithOneZoomSelectedSetsTheSpot() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        let block = zoom(1, 3)
        fixture.project.zooms = [block]
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.zoomLane.onSelect([block.id])
        editor.timeline.onScrub(2)

        let bounds = editor.interaction.bounds
        try click(editor.interaction, at: CGPoint(x: bounds.maxX - 0.5, y: bounds.maxY - 0.5))

        let spot = try #require(editor.zooms.first?.spot)
        #expect(abs(spot.x - 0.75) < 3e-3 && abs(spot.y - 0.75) < 3e-3, "\(spot)")
        #expect(!editor.isCameraSelected)
    }

    @Test func aClickOutsideWithNoZoomSelectedDeselectsTheCamera() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.selectCamera()
        #expect(editor.isCameraSelected)

        let bounds = editor.interaction.bounds
        try click(editor.interaction, at: CGPoint(x: bounds.maxX - 2, y: bounds.maxY - 2))

        #expect(!editor.isCameraSelected)
        #expect(editor.previewTrailing.constant == 0)
    }

    @Test func selectingTheCameraDeselectsZoomsAndTheReverse() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        let block = zoom(1, 3)
        fixture.project.zooms = [block]
        let editor = try await open(fixture)
        defer { editor.close() }

        editor.zoomLane.onSelect([block.id])
        editor.selectCamera()
        #expect(editor.selectedZooms.isEmpty && editor.isCameraSelected)
        #expect(editor.inspector.isHidden && !editor.cameraInspector.isHidden)

        editor.zoomLane.onSelect([block.id])
        #expect(!editor.isCameraSelected && editor.selectedZooms == [block.id])
        #expect(!editor.inspector.isHidden && editor.cameraInspector.isHidden)
    }

    @Test func mouseDownOnTheCameraPausesPlayback() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture)
        defer { editor.close() }
        let center = try cameraCenter(editor)
        editor.window.sendEvent(try key(" ", keyCode: 49, in: editor.window))
        #expect(editor.isPlaying)

        editor.interaction.mouseDown(with: try event(.leftMouseDown, at: center, on: editor.interaction))
        #expect(!editor.isPlaying)
        editor.interaction.mouseUp(with: try event(.leftMouseUp, at: center, on: editor.interaction))
    }

    @Test func theCameraButtonSelectsTheCameraAndOpensItsInspector() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture)
        defer { editor.close() }
        #expect(editor.transport.cameraButton.isEnabled)

        editor.transport.cameraButton.performClick(nil)

        #expect(editor.isCameraSelected && !editor.cameraInspector.isHidden)
        #expect(editor.transport.cameraButton.state == .on)
        #expect(editor.transport.cursorButton.state == .off)

        editor.transport.cameraButton.performClick(nil)

        #expect(!editor.isCameraSelected && editor.cameraInspector.isHidden)
        #expect(editor.transport.cameraButton.state == .off)
        #expect(editor.previewTrailing.constant == 0)
    }

    @Test func aRecordingWithoutCameraDisablesTheButton() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.parts[0].camera = nil
        fixture.project.parts[0].cameraStartHostTime = nil
        let editor = try await open(fixture)
        defer { editor.close() }

        #expect(!editor.transport.cameraButton.isEnabled)
        #expect(editor.transport.cameraButton.toolTip == "This recording has no camera")
        #expect(editor.interaction.cameraRect() == nil)
    }

    @Test func inspectorShapeBorderMirrorAndShowChangeTheLayout() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.selectCamera()

        editor.cameraInspector.onShape(.roundedRectangle)
        editor.cameraInspector.onBorder(false)
        editor.cameraInspector.onMirror(true)
        editor.cameraInspector.onShow(false)

        let state = editor.document.state
        #expect(state.camera == CameraLayout(placement: nil, shape: .roundedRectangle, border: false))
        #expect(state.mirrorCamera && !state.showCamera)
        #expect(editor.renderer.camera == CameraState(layout: state.camera, show: false, mirrored: true))
        #expect(editor.cameraInspector.shapeControl.selectedSegment == 2)
    }

    @Test func useRecordedPositionClearsOnlyThePlacement() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.camera = CameraLayout(placement: CameraPlacement(center: CGPoint(x: 0.5, y: 0.5), height: 0.45), shape: .roundedSquare, border: false)
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.selectCamera()
        #expect(editor.cameraInspector.useRecordedButton.isEnabled)

        editor.cameraInspector.onUseRecordedPosition()

        #expect(editor.document.state.camera == CameraLayout(placement: nil, shape: .roundedSquare, border: false))
        #expect(!editor.cameraInspector.useRecordedButton.isEnabled)
    }

    @Test func theSizeSliderEndsAtTheNoUpscaleCap() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.selectCamera()

        let range = CameraLayout.heightRange(shape: .circle, output: PixelSize(width: 320, height: 240), pixelsPerPoint: 1)
        #expect(editor.cameraInspector.sizeSlider.maxValue == range.upperBound)
        #expect(editor.cameraInspector.sizeSlider.minValue == range.lowerBound)
    }

    @Test func deleteHidesTheCameraAndSaysSo() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.selectCamera()

        editor.window.sendEvent(try key("\u{7f}", keyCode: 51, in: editor.window))

        #expect(!editor.document.state.showCamera)
        #expect(editor.caption == "Camera hidden")
        #expect(editor.isDirty)
        editor.undo()
        #expect(editor.document.state.showCamera)
    }

    @Test func savingWritesTheCameraLayout() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let calls = CameraCalls()
        let editor = try await open(fixture, calls)
        defer { editor.close() }
        editor.selectCamera()
        editor.cameraInspector.onShape(.roundedSquare)
        editor.cameraInspector.onMirror(true)
        editor.cameraInspector.onShow(false)

        editor.save()

        let saved = try #require(calls.saved.last)
        #expect(saved.camera == CameraLayout(placement: nil, shape: .roundedSquare, border: true))
        #expect(saved.overlays.cameraMirrored && !saved.overlays.camera)
        #expect(!editor.isDirty)
    }

    @Test func theMinimumWindowFitsEitherInspector() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        let block = zoom(1, 3)
        fixture.project.zooms = [block]
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.window.setContentSize(RecordingEditor.minimumContentSize)

        for open in [{ editor.selectCamera() }, { editor.zoomLane.onSelect([block.id]) }] as [() -> Void] {
            open()
            editor.window.contentView?.layoutSubtreeIfNeeded()
            let shown = editor.cameraInspector.isHidden ? editor.inspector as NSView : editor.cameraInspector
            let why = "inspector \(shown.frame), fitting \(shown.fittingSize), timeline top \(editor.timelinePanel.frame.maxY), content \(editor.window.contentLayoutRect)"
            #expect(editor.window.contentView?.frame.size == RecordingEditor.minimumContentSize, "\(why)")
            #expect(shown.frame.minY >= editor.timelinePanel.frame.maxY + 15.5, "\(why)")
            #expect(shown.frame.maxY <= editor.window.contentLayoutRect.maxY + 0.5, "\(why)")
            #expect(abs(shown.frame.height - shown.fittingSize.height) < 0.5, "\(why)")
        }
    }
}

@MainActor @Suite(.serialized) struct CursorEditingTests {
    private let screen = NSScreen.main ?? NSScreen.screens[0]

    private func open(_ fixture: Fixture, _ calls: CameraCalls = CameraCalls()) async throws(RenderError) -> RecordingEditor {
        try await RecordingEditor.open(
            project: fixture.project, folder: fixture.folder, on: screen,
            onSave: {
                calls.saved.append($0)
                return true
            },
            onClose: {}
        )
    }

    private func retinaCursor(in fixture: Fixture) throws {
        let canvas = try #require(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        canvas.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let url = fixture.folder.appending(path: "cursors/arrow.png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(canvas.makeImage()), [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test func theCursorButtonOpensTheCursorInspectorAndClosesTheOthers() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        let block = ZoomSegment(id: UUID(), start: 1, end: 3, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)
        fixture.project.zooms = [block]
        let editor = try await open(fixture)
        defer { editor.close() }
        #expect(editor.transport.cursorButton.isEnabled)

        editor.selectCamera()
        #expect(editor.transport.cameraButton.state == .on)
        editor.transport.cursorButton.performClick(nil)
        #expect(!editor.cursorInspector.isHidden)
        #expect(editor.cameraInspector.isHidden && !editor.isCameraSelected)
        #expect(editor.previewTrailing.constant == -(ZoomInspector.width + 32))
        #expect(editor.transport.cursorButton.state == .on && editor.transport.cameraButton.state == .off)

        editor.zoomLane.onSelect([block.id])
        #expect(editor.cursorInspector.isHidden)
        #expect(!editor.inspector.isHidden)
        #expect(editor.transport.cursorButton.state == .off && editor.transport.cameraButton.state == .off)

        editor.transport.cursorButton.performClick(nil)
        #expect(!editor.cursorInspector.isHidden && editor.inspector.isHidden)
        #expect(editor.selectedZooms.isEmpty)
        editor.transport.cursorButton.performClick(nil)
        #expect(editor.cursorInspector.isHidden)
        #expect(editor.previewTrailing.constant == 0)
        #expect(editor.transport.cursorButton.state == .off)
    }

    @Test func eachControlChangesTheCursorStyle() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        try retinaCursor(in: fixture)
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.transport.cursorButton.performClick(nil)
        let inspector = editor.cursorInspector
        #expect(editor.document.state.cursor == .recorded(clicks: true))
        #expect(inspector.effectPopUp.indexOfSelectedItem == 1)

        inspector.onShow(false)
        inspector.onSize(1.5)
        inspector.onSmoothing(0.6)
        inspector.onHidesWhenIdle(true)
        inspector.onClickEffect(.shrink)

        let expected = CursorStyle(visible: false, size: 1.5, smoothing: 0.6, hidesWhenIdle: true, clickEffect: .shrink)
        #expect(editor.document.state.cursor == expected)
        #expect(editor.renderer.cursor == expected)
        #expect(inspector.showSwitch.state == .off)
        #expect(inspector.sizeSlider.doubleValue == 1.5)
        #expect(inspector.smoothnessSlider.doubleValue == 0.6)
        #expect(inspector.idleSwitch.state == .on)
        #expect(inspector.effectPopUp.indexOfSelectedItem == 2)
        editor.undo()
        #expect(editor.renderer.cursor.clickEffect == .pulse)
    }

    @Test func theSizeSliderSpansTheWholeRangeForARetinaCursor() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        try retinaCursor(in: fixture)
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.transport.cursorButton.performClick(nil)

        #expect(editor.cursorInspector.sizeSlider.minValue == 1)
        #expect(editor.cursorInspector.sizeSlider.maxValue == CursorStyle.sizeLimit)
        #expect(editor.cursorInspector.sizeSlider.isEnabled)
        editor.cursorInspector.onSize(5)
        #expect(editor.document.state.cursor.size == CursorStyle.sizeLimit)
        editor.cursorInspector.onSize(0.5)
        #expect(editor.document.state.cursor.size == 1)
    }

    @Test func aSizeSliderDragIsOneUndoStep() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        try retinaCursor(in: fixture)
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.transport.cursorButton.performClick(nil)
        let inspector = editor.cursorInspector

        inspector.onGestureBegan()
        inspector.onSize(1.2)
        inspector.onSize(1.6)
        inspector.onSize(1.9)
        inspector.onGestureEnded()
        #expect(editor.document.state.cursor.size == 1.9)

        editor.undo()
        #expect(editor.document.state.cursor.size == 1)
        #expect(!editor.document.canUndo)
    }

    @Test func savingWritesTheCursorAndKeepsClicksInStep() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let calls = CameraCalls()
        let editor = try await open(fixture, calls)
        defer { editor.close() }
        editor.transport.cursorButton.performClick(nil)

        editor.cursorInspector.onClickEffect(.shrink)
        editor.cursorInspector.onSmoothing(0.4)
        editor.save()

        let saved = try #require(calls.saved.last)
        #expect(saved.cursor == CursorStyle(visible: true, size: 1, smoothing: 0.4, hidesWhenIdle: false, clickEffect: .shrink))
        #expect(!saved.overlays.clicks)
        #expect(saved.schemaVersion == 5)

        editor.cursorInspector.onClickEffect(.pulse)
        editor.save()
        #expect(try #require(calls.saved.last).overlays.clicks)
    }

    @Test func aRecordingWithoutCursorImagesDisablesTheButton() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        for part in fixture.project.parts {
            let line = try JSONEncoder().encode(CaptureEvent.pointer(t: part.screenStartHostTime, x: 260, y: 220))
            try (line + Data("\n".utf8)).write(to: fixture.folder.appending(path: part.events))
        }
        let editor = try await open(fixture)
        defer { editor.close() }

        #expect(!editor.transport.cursorButton.isEnabled)
        #expect(editor.transport.cursorButton.toolTip == "This recording has no cursor")
    }

    @Test func theMinimumWindowFitsTheCursorInspector() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let editor = try await open(fixture)
        defer { editor.close() }
        editor.window.setContentSize(RecordingEditor.minimumContentSize)
        editor.transport.cursorButton.performClick(nil)
        editor.window.contentView?.layoutSubtreeIfNeeded()

        let shown = editor.cursorInspector
        let why = "inspector \(shown.frame), fitting \(shown.fittingSize), timeline top \(editor.timelinePanel.frame.maxY), content \(editor.window.contentLayoutRect)"
        #expect(editor.window.contentView?.frame.size == RecordingEditor.minimumContentSize, "\(why)")
        #expect(shown.frame.minY >= editor.timelinePanel.frame.maxY + 15.5, "\(why)")
        #expect(shown.frame.maxY <= editor.window.contentLayoutRect.maxY + 0.5, "\(why)")
        #expect(abs(shown.frame.height - shown.fittingSize.height) < 0.5, "\(why)")
    }
}

@MainActor
private final class CameraCalls {
    var saved: [RecordingProject] = []
}

extension NSView {
    var allSubviews: [NSView] {
        subviews + subviews.flatMap(\.allSubviews)
    }
}
