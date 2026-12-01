import LunettaCore

struct EditorState: Equatable {
    var selection: TrimSelection
    var zooms: [ZoomSegment]
    var camera: CameraLayout? = nil
    var showCamera = true
    var mirrorCamera = false
    var cursor = CursorStyle.recorded(clicks: true)
}

@MainActor
final class EditorDocument {
    private(set) var state: EditorState
    var onChange: () -> Void = {}
    private var saved: EditorState
    private var undoSteps: [EditorState] = []
    private var redoSteps: [EditorState] = []
    private var gestureStart: EditorState?
    private let cameraOutput: PixelSize?
    private let pixelsPerPoint: Double

    init(_ state: EditorState, cameraOutput: PixelSize? = nil, pixelsPerPoint: Double = 1) {
        self.cameraOutput = cameraOutput
        self.pixelsPerPoint = pixelsPerPoint
        let normalized = Self.normalized(state, cameraOutput: cameraOutput, pixelsPerPoint: pixelsPerPoint)
        self.state = normalized
        saved = normalized
    }

    private static func normalized(_ state: EditorState, cameraOutput: PixelSize?, pixelsPerPoint: Double) -> EditorState {
        var normalized = state
        normalized.zooms = ZoomSegment.normalized(state.zooms, duration: state.selection.duration)
        if let cameraOutput {
            normalized.camera = state.camera?.normalized(output: cameraOutput, pixelsPerPoint: pixelsPerPoint)
        }
        return normalized
    }

    var isDirty: Bool { state != saved }
    var canUndo: Bool { !undoSteps.isEmpty }
    var canRedo: Bool { !redoSteps.isEmpty }

    func apply(_ change: (inout EditorState) -> Void) {
        var next = state
        change(&next)
        next = Self.normalized(next, cameraOutput: cameraOutput, pixelsPerPoint: pixelsPerPoint)
        guard next != state else { return }
        if gestureStart == nil { record(state) }
        state = next
        onChange()
    }

    func beginGesture() {
        gestureStart = state
    }

    func endGesture() {
        guard let start = gestureStart else { return }
        gestureStart = nil
        if start != state { record(start) }
    }

    func undo() {
        guard gestureStart == nil, let previous = undoSteps.popLast() else { return }
        redoSteps.append(state)
        state = previous
        onChange()
    }

    func redo() {
        guard gestureStart == nil, let next = redoSteps.popLast() else { return }
        undoSteps.append(state)
        state = next
        onChange()
    }

    func markSaved() {
        saved = state
    }

    private func record(_ step: EditorState) {
        undoSteps.append(step)
        redoSteps.removeAll()
    }
}
