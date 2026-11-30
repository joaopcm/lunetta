import LunettaCore

struct EditorState: Equatable {
    var selection: TrimSelection
    var zooms: [ZoomSegment]
}

@MainActor
final class EditorDocument {
    private(set) var state: EditorState
    var onChange: () -> Void = {}
    private var saved: EditorState
    private var undoSteps: [EditorState] = []
    private var redoSteps: [EditorState] = []
    private var gestureStart: EditorState?

    init(_ state: EditorState) {
        var normalized = state
        normalized.zooms = ZoomSegment.normalized(state.zooms, duration: state.selection.duration)
        self.state = normalized
        saved = normalized
    }

    var isDirty: Bool { state != saved }
    var canUndo: Bool { !undoSteps.isEmpty }
    var canRedo: Bool { !redoSteps.isEmpty }

    func apply(_ change: (inout EditorState) -> Void) {
        var next = state
        change(&next)
        next.zooms = ZoomSegment.normalized(next.zooms, duration: next.selection.duration)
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
