import Foundation
import Testing
@testable import LunettaCore

private func project(screenStarts: [Double], trim: ClosedRange<Double>? = nil) -> RecordingProject {
    RecordingProject(
        id: UUID(),
        createdAt: Date(),
        mode: .area,
        region: CGRect(x: 0, y: 0, width: 400, height: 300),
        windowID: nil,
        parts: screenStarts.enumerated().map { index, start in
            ProjectPart(screen: "part-\(index + 1).screen.mp4", camera: nil, events: "part-\(index + 1).events.jsonl", screenStartHostTime: start, cameraStartHostTime: nil)
        },
        overlays: ProjectOverlays(clicks: false, keys: false, camera: false, clickColorHex: "#007AFF", cameraMirrored: true),
        output: ProjectOutput(file: URL(fileURLWithPath: "/tmp/out.mp4"), codec: .h264, frameRate: .thirty, capsToUHD: true),
        trim: trim
    )
}

@Test func timeCrossesIntoTheNextPartAtItsBoundary() {
    let timeline = ProjectTimeline(project: project(screenStarts: [100, 500]), partDurations: [2, 3])

    #expect(timeline.duration == 5)

    let beforeBoundary = timeline.locate(1.5)
    #expect(beforeBoundary.part == 0)
    #expect(beforeBoundary.partTime == 1.5)
    #expect(beforeBoundary.hostTime == 101.5)

    let atBoundary = timeline.locate(2)
    #expect(atBoundary.part == 1)
    #expect(atBoundary.partTime == 0)
    #expect(atBoundary.hostTime == 500)

    let inSecondPart = timeline.locate(4)
    #expect(inSecondPart.part == 1)
    #expect(inSecondPart.partTime == 2)
    #expect(inSecondPart.hostTime == 502)
}

@Test func aTrimInsideOnePartKeepsOneSegment() {
    let timeline = ProjectTimeline(project: project(screenStarts: [100, 500], trim: 2...8), partDurations: [10, 5])

    #expect(timeline.segments == [TimelineSegment(part: 0, partStart: 2, duration: 6)])
    #expect(timeline.duration == 6)
    #expect(timeline.untrimmedDuration == 15)
    #expect(timeline.locate(0).partTime == 2)
    #expect(timeline.locate(0).hostTime == 102)
}

@Test func aTrimAcrossAPauseKeepsTheTailOfOneAndTheHeadOfTheNext() {
    let timeline = ProjectTimeline(project: project(screenStarts: [100, 500], trim: 8...12), partDurations: [10, 5])

    #expect(timeline.segments == [
        TimelineSegment(part: 0, partStart: 8, duration: 2),
        TimelineSegment(part: 1, partStart: 0, duration: 2),
    ])
    let located = timeline.locate(3)
    #expect(located.part == 1)
    #expect(located.partTime == 1)
    #expect(located.hostTime == 501)
}

@Test func noTrimKeepsEveryPartWhole() {
    let timeline = ProjectTimeline(project: project(screenStarts: [100, 500]), partDurations: [10, 5])

    #expect(timeline.segments == [
        TimelineSegment(part: 0, partStart: 0, duration: 10),
        TimelineSegment(part: 1, partStart: 0, duration: 5),
    ])
    #expect(timeline.duration == 15)
}

@Test func aTrimPastTheEndIsClampedToTheRecording() {
    let timeline = ProjectTimeline(project: project(screenStarts: [100, 500], trim: 12...99), partDurations: [10, 5])

    #expect(timeline.segments == [TimelineSegment(part: 1, partStart: 2, duration: 3)])
    #expect(timeline.duration == 3)
}

@Test func untrimmedTimeAddsTheEarlierPartsWhateverTheTrim() {
    let timeline = ProjectTimeline(project: project(screenStarts: [100, 500], trim: 1.5...4), partDurations: [2, 3])
    #expect(timeline.untrimmedTime(part: 0, partTime: 1.5) == 1.5)
    #expect(timeline.untrimmedTime(part: 1, partTime: 0.5) == 2.5)
    let located = timeline.locate(1)
    #expect(timeline.untrimmedTime(part: located.part, partTime: located.partTime) == 2.5)
}
