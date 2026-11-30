import Foundation
import Testing
@testable import LunettaCore

private func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

private func input(clicks: [(Double, CGPoint)] = [], typing: [Double] = [], duration: Double = 60) -> AutoZoomInput {
    AutoZoomInput(clicks: clicks.map { (t: $0.0, spot: $0.1) }, typing: typing, duration: duration)
}

private func segment(start: Double, end: Double) -> ZoomSegment {
    ZoomSegment(id: UUID(), start: start, end: end, level: 2, spot: p(0.5, 0.5), follow: .locked)
}

private extension CGPoint {
    func isClose(to other: CGPoint) -> Bool { abs(x - other.x) < 1e-9 && abs(y - other.y) < 1e-9 }
}

struct AutoZoomTests {
    @Test func clicksCloseTogetherBecomeOneZoom() {
        let made = AutoZoom.segments(input(clicks: [(2, p(0.4, 0.5)), (3, p(0.45, 0.5)), (4.5, p(0.5, 0.5))]), existing: [])
        #expect(made.count == 1)
        #expect(made[0].start == 1.5 && made[0].end == 6)
        #expect(made[0].spot.isClose(to: p(0.45, 0.5)) && made[0].level == 1.5)
        #expect(made[0].follow == .lockedThenPans)
    }

    @Test func farApartClicksAreSeparateZooms() {
        #expect(AutoZoom.segments(input(clicks: [(2, p(0.5, 0.5)), (10, p(0.5, 0.5))]), existing: []).count == 2)
    }

    @Test func typingAfterAClickExtendsItsZoom() {
        let made = AutoZoom.segments(input(clicks: [(2, p(0.5, 0.5))], typing: [3, 4, 6.5]), existing: [])
        #expect(made.map(\.end) == [8])
    }

    @Test func typingWithoutAClickDoesNotZoom() {
        #expect(AutoZoom.segments(input(typing: [3, 4]), existing: []).isEmpty)
    }

    @Test func noClicksMeansNoZooms() {
        #expect(AutoZoom.segments(input(), existing: []).isEmpty)
    }

    @Test func aSpreadOutGroupZoomsLessAndATooWideOneIsSkipped() {
        let spread = AutoZoom.segments(input(clicks: [(2, p(0.3, 0.5)), (3, p(0.82, 0.5))]), existing: [])
        #expect(spread.count == 1 && spread[0].level < 1.5 && spread[0].level >= 1.25)
        let size = 1 / spread[0].level
        #expect(0.52 <= size * (1 - 2 * ZoomTuning.standard.edgeMargin))
        #expect(AutoZoom.segments(input(clicks: [(2, p(0.05, 0.5)), (3, p(0.95, 0.5))]), existing: []).isEmpty)
    }

    @Test func itOnlyFillsGaps() {
        let existing = [segment(start: 1, end: 5)]
        let made = AutoZoom.segments(input(clicks: [(2, p(0.5, 0.5)), (20, p(0.5, 0.5))]), existing: existing)
        #expect(made.map(\.start) == [19.5])
    }

    @Test func aPartlyCoveredZoomIsTrimmedToTheGap() {
        let made = AutoZoom.segments(input(clicks: [(4, p(0.5, 0.5)), (6, p(0.5, 0.5))]), existing: [segment(start: 1, end: 4)])
        #expect(made.map(\.start) == [4] && made.map(\.end) == [7.5])
    }

    @Test func aZoomIsAtLeastTheMinimumLengthAndInsideTheRecording() {
        let tuning = AutoZoomTuning(mergeGap: 3, lead: 0.1, hold: 0.1, minimumLength: 1.5)
        #expect(AutoZoom.segments(input(clicks: [(5, p(0.5, 0.5))]), existing: [], tuning: tuning).map(\.end) == [6.4])
        let edges = AutoZoom.segments(input(clicks: [(0.2, p(0.5, 0.5)), (9.5, p(0.5, 0.5))], duration: 10), existing: [])
        #expect(edges.map(\.start) == [0, 9] && edges.map(\.end) == [1.7, 10])
    }

    @Test func inputComesFromEachPartsLogOnTheUntrimmedTimeline() {
        let project = twoPartProject(trim: nil)
        let timeline = ProjectTimeline(project: project, partDurations: [2, 3])
        let logs = [
            CaptureEventLog([.click(t: 101, x: 100, y: 75), .key(t: 101.5, label: "a"), .cursorVisible(t: 101.6, visible: false), .click(t: 103, x: 0, y: 0)]),
            CaptureEventLog([.click(t: 501, x: 300, y: 225), .click(t: 502, x: 900, y: 225), .cursorVisible(t: 502.5, visible: false)]),
        ]
        let made = AutoZoomInput.from(logs: logs, timeline: timeline) { _, _ in CGRect(x: 0, y: 0, width: 400, height: 300) }
        #expect(made.clicks.map(\.t) == [1, 3])
        #expect(made.clicks.map(\.spot) == [p(0.25, 0.25), p(0.75, 0.75)])
        #expect(made.typing == [1.5, 4.5])
        #expect(made.duration == 5)
    }
}

private func twoPartProject(trim: ClosedRange<Double>?) -> RecordingProject {
    RecordingProject(
        id: UUID(),
        createdAt: Date(),
        mode: .area,
        region: CGRect(x: 0, y: 0, width: 400, height: 300),
        windowID: nil,
        parts: [100.0, 500].enumerated().map { index, start in
            ProjectPart(screen: "part-\(index + 1).screen.mp4", camera: nil, events: "part-\(index + 1).events.jsonl", screenStartHostTime: start, cameraStartHostTime: nil)
        },
        overlays: ProjectOverlays(clicks: false, keys: false, camera: false, clickColorHex: "#007AFF", cameraMirrored: true),
        output: ProjectOutput(file: URL(fileURLWithPath: "/tmp/out.mp4"), codec: .h264, frameRate: .thirty, capsToUHD: true),
        trim: trim
    )
}
