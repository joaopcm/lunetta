import Testing
@testable import LunettaCore

@Test func handlesCantCross() {
    var selection = TrimSelection(duration: 10, frameRate: .sixty, trim: nil)
    selection.moveEnd(to: 0)
    #expect(selection.range.upperBound == 1.0 / 60)
    selection.moveStart(to: 5)
    #expect(selection.range.lowerBound == selection.range.upperBound - 1.0 / 60)
}

@Test func handlesStayInsideTheRecording() {
    var selection = TrimSelection(duration: 10, frameRate: .thirty, trim: nil)
    selection.moveStart(to: -3)
    #expect(selection.range.lowerBound == 0)
    selection.moveEnd(to: 99)
    #expect(selection.range.upperBound == 10)
}

@Test func anUntouchedSelectionSavesNoTrim() {
    let selection = TrimSelection(duration: 10, frameRate: .thirty, trim: nil)
    #expect(selection.projectTrim == nil)
    var moved = selection
    moved.moveStart(to: 1)
    #expect(moved.projectTrim == 1...10)
}

@Test func aSavedTrimReopensWhereItWas() {
    let selection = TrimSelection(duration: 10, frameRate: .thirty, trim: 2...5)
    #expect(selection.range == 2...5)
    #expect(selection.projectTrim == 2...5)
}

@Test func theLastFrameIsReachable() {
    var selection = TrimSelection(duration: 10, frameRate: .thirty, trim: 2...5)
    selection.moveEnd(to: 10)
    #expect(selection.range.upperBound == 10)
}

@Test func aHandEditedTrimIsClampedIntoTheRecording() {
    let beyond = TrimSelection(duration: 10, frameRate: .sixty, trim: 8...50)
    #expect(beyond.range == 8...10)
    let past = TrimSelection(duration: 10, frameRate: .sixty, trim: 12...20)
    #expect(past.range.upperBound == 10)
    #expect(past.range.lowerBound == 10 - 1.0 / 60)
    let negative = TrimSelection(duration: 10, frameRate: .sixty, trim: -4...3)
    #expect(negative.range == 0...3)
    let hairline = TrimSelection(duration: 10, frameRate: .sixty, trim: 4...4)
    #expect(hairline.range == 4...(4 + 1.0 / 60))
}

@Test func thePlayheadStaysInsideTheSelection() {
    let selection = TrimSelection(duration: 10, frameRate: .thirty, trim: 2...5)
    #expect(selection.clampPlayhead(1) == 2)
    #expect(selection.clampPlayhead(3) == 3)
    #expect(selection.clampPlayhead(9) == 5)
}
