import AppKit
import LunettaCore
import Testing
@testable import LunettaStudio

@MainActor
private final class Calls {
    var saved: [RecordingProject] = []
    var closes = 0
    var discardQuestions = 0
}

// Each test writes a synthetic project with AVAssetWriter, which stalls when many run at once (see ProjectExporterTests).
@MainActor @Suite(.serialized) struct RecordingEditorTests {
    private let screen = NSScreen.main ?? NSScreen.screens[0]

    private func open(_ fixture: Fixture, _ calls: Calls) async throws(RenderError) -> RecordingEditor {
        try await RecordingEditor.open(
            project: fixture.project, folder: fixture.folder, on: screen,
            onSave: { calls.saved.append($0) },
            onClose: { calls.closes += 1 }
        )
    }

    private func key(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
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

    @Test func thePreviewFitsTheOutputIntoTheScreenLikeAPinnedScreenshot() {
        let macBookAir = CGRect(x: 0, y: 0, width: 1512, height: 945)

        let area = RecordingEditor.previewArea(for: PixelSize(width: 3840, height: 2160), scale: 2, visible: macBookAir)

        #expect(area == CGSize(width: 907, height: 510), "1920x1080 pt fitted to 0.6 of 1512 wide is 907.2x510.3")
        #expect(RecordingEditor.previewArea(for: PixelSize(width: 320, height: 240), scale: 2, visible: macBookAir) == CGSize(width: 160, height: 120))
    }
}
