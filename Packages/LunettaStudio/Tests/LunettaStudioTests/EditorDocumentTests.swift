import Foundation
import LunettaCore
import Testing
@testable import LunettaStudio

private func zoom(start: Double, end: Double) -> ZoomSegment {
    ZoomSegment(id: UUID(), start: start, end: end, level: 2, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)
}

private let original = EditorState(selection: TrimSelection(duration: 10, frameRate: .thirty, trim: nil), zooms: [])

@MainActor struct EditorDocumentTests {
    @Test func cameraChangesUndoAndRedo() {
        let document = EditorDocument(original)
        let layout = CameraLayout(placement: CameraPlacement(center: CGPoint(x: 0.3, y: 0.3), height: 0.3), shape: .roundedSquare, border: false)
        document.apply { $0.camera = layout }
        document.apply { $0.mirrorCamera = true }

        document.undo()
        #expect(document.state.camera == layout && !document.state.mirrorCamera)
        document.undo()
        #expect(document.state == original)
        document.redo()
        #expect(document.state.camera == layout)
    }

    @Test func cursorChangesUndoAndRedo() {
        let document = EditorDocument(original)
        let style = CursorStyle(visible: true, size: 1.5, smoothing: 0.7, hidesWhenIdle: true, clickEffect: .shrink)
        document.apply { $0.cursor = style }
        #expect(document.isDirty)

        document.undo()
        #expect(document.state == original)
        document.redo()
        #expect(document.state.cursor == style)
    }

    @Test func aCameraPlacementIsNormalizedToTheOutput() {
        let output = PixelSize(width: 3024, height: 1964)
        let document = EditorDocument(original, cameraOutput: output, pixelsPerPoint: 2)
        document.apply { $0.camera = CameraLayout(placement: CameraPlacement(center: CGPoint(x: 0.5, y: 0.5), height: 0.9), shape: .circle, border: true) }

        #expect(document.state.camera?.placement?.height == CameraLayout.heightRange(shape: .circle, output: output, pixelsPerPoint: 2).upperBound)
    }

    @Test func undoAndRedoWalkTheHistory() {
        let document = EditorDocument(original)
        let added = zoom(start: 2, end: 4)
        document.apply { $0.selection.moveStart(to: 1) }
        document.apply { $0.zooms.append(added) }

        document.undo()
        #expect(document.state.zooms.isEmpty && document.state.selection.range == 1...10)
        document.undo()
        #expect(document.state == original)
        #expect(!document.canUndo && document.canRedo)
        document.redo()
        document.redo()
        #expect(document.state.zooms == [added] && document.state.selection.range == 1...10)
        #expect(!document.canRedo)
    }

    @Test func aDragIsOneUndoStep() {
        let document = EditorDocument(original)
        document.apply { $0.zooms.append(zoom(start: 1, end: 2)) }
        let beforeDrag = document.state

        document.beginGesture()
        for step in 1...30 { document.apply { $0.zooms[0].start = 1 + Double(step) / 100 } }
        document.endGesture()
        #expect(document.state.zooms[0].start == 1.3)

        document.undo()
        #expect(document.state == beforeDrag)
    }

    @Test func aGestureThatChangesNothingAddsNoStep() {
        let document = EditorDocument(original)
        document.beginGesture()
        document.endGesture()
        #expect(!document.canUndo)
    }

    @Test func undoingBackToTheSavedStateIsNotDirty() {
        let document = EditorDocument(original)
        document.apply { $0.selection.moveEnd(to: 8) }
        document.markSaved()
        #expect(!document.isDirty)
        document.apply { $0.selection.moveEnd(to: 6) }
        #expect(document.isDirty)
        document.undo()
        #expect(!document.isDirty)
        document.undo()
        #expect(document.isDirty)
    }

    @Test func undoAndRedoWaitForAGestureToEnd() {
        let document = EditorDocument(original)
        document.apply { $0.selection.moveEnd(to: 8) }
        let beforeDrag = document.state

        document.beginGesture()
        document.apply { $0.selection.moveEnd(to: 6) }
        document.undo()
        document.endGesture()
        #expect(document.state.selection.range == 0...6)

        document.undo()
        #expect(document.state == beforeDrag)
        document.undo()
        #expect(document.state == original)
    }

    @Test func aNewChangeAfterUndoDropsRedo() {
        let document = EditorDocument(original)
        document.apply { $0.selection.moveEnd(to: 8) }
        document.apply { $0.selection.moveEnd(to: 6) }
        document.undo()
        document.apply { $0.selection.moveEnd(to: 5) }
        #expect(!document.canRedo)
    }

    @Test func zoomsAreNormalizedToTheRecording() {
        let document = EditorDocument(original)
        document.apply { $0.zooms = [zoom(start: 8, end: 30), zoom(start: 1, end: 3)] }
        #expect(document.state.zooms.map(\.start) == [1, 8] && document.state.zooms.map(\.end) == [3, 10])
    }

    @Test func everyChangeIsAnnounced() {
        let document = EditorDocument(original)
        var changes = 0
        document.onChange = { changes += 1 }
        document.apply { $0.selection.moveEnd(to: 8) }
        document.apply { $0.selection.moveEnd(to: 8) }
        document.undo()
        document.redo()
        #expect(changes == 3)
    }

    @Test func aStepWithTwoHundredZoomsStaysSmall() {
        let bytes = MemoryLayout<EditorState>.stride + 200 * MemoryLayout<ZoomSegment>.stride
        // Measured 2026-11-30: 12,840 bytes (40 for the state, 64 per zoom). 64 KiB is the tripwire for a state that grew by accident.
        #expect(bytes <= 65_536, "a 200-zoom undo step is \(bytes) bytes")
    }
}
