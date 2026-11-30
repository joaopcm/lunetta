import CoreGraphics
import Testing
@testable import LunettaStudio

@Suite struct FilmstripLayoutTests {
    @Test func fillsTheTrackWithFramesAtTheirMidpoints() {
        let times = FilmstripLayout.times(duration: 4, trackWidth: 312, laneHeight: 44, aspect: 16.0 / 9)
        #expect(times.count == 4, "312 / 78.2 = 3.99, rounded up")
        #expect(times == [0.5, 1.5, 2.5, 3.5])
    }

    @Test func aVeryShortRecordingStillGetsOneFrame() {
        #expect(FilmstripLayout.times(duration: 0.5, trackWidth: 40, laneHeight: 44, aspect: 16.0 / 9) == [0.25])
    }

    @Test func nothingToShowAsksForNothing() {
        #expect(FilmstripLayout.times(duration: 0, trackWidth: 300, laneHeight: 44, aspect: 1).isEmpty)
        #expect(FilmstripLayout.times(duration: 4, trackWidth: 0, laneHeight: 44, aspect: 1).isEmpty)
    }
}
