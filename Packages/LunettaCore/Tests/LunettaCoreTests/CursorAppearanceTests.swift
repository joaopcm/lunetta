import Foundation
import Testing
@testable import LunettaCore

struct CursorAppearanceTests {
    private let tuning = CursorTuning.standard

    private func appearance(_ events: [CaptureEvent]) -> CursorAppearance {
        CursorAppearance(log: CaptureEventLog(events), tuning: tuning)
    }

    @Test func idleCursorFadesOutThenBackIn() {
        let last = 2.0
        let next = 6.0
        let look = appearance([
            .pointer(t: 1, x: 0, y: 0),
            .pointer(t: last, x: 10, y: 0),
            .pointer(t: next, x: 20, y: 0),
        ])
        #expect(look.idleOpacity(at: last + tuning.idleDelay - 0.01) == 1)
        let fading = look.idleOpacity(at: last + tuning.idleDelay + OverlayStyle.exitDuration / 2)
        #expect(fading > 0 && fading < 1)
        #expect(look.idleOpacity(at: last + tuning.idleDelay + OverlayStyle.exitDuration) == 0)
        #expect(look.idleOpacity(at: next - 0.01) == 0)
        let waking = look.idleOpacity(at: next + OverlayStyle.enterDuration / 2)
        #expect(waking > 0 && waking < 1)
        #expect(look.idleOpacity(at: next + OverlayStyle.enterDuration) == 1)
    }

    @Test func fadeInIsNotRestartedByTheMovesThatFollowTheWake() {
        let wake = 6.0
        var events: [CaptureEvent] = [.pointer(t: 1, x: 0, y: 0)]
        events += stride(from: wake, through: wake + 1, by: 1.0 / 60).map { .pointer(t: $0, x: $0, y: 0) }
        let look = appearance(events)
        let early = look.idleOpacity(at: wake + 0.05)
        let later = look.idleOpacity(at: wake + 0.1)
        #expect(early < later && later < 1)
    }

    @Test func aClickAloneCountsAsActivity() {
        let look = appearance([.pointer(t: 1, x: 0, y: 0), .click(t: 5, x: 0, y: 0)])
        #expect(look.idleOpacity(at: 4.9) == 0)
        #expect(look.idleOpacity(at: 5 + OverlayStyle.enterDuration) == 1)
        #expect(look.idleOpacity(at: 5 + tuning.idleDelay - 0.01) == 1)
    }

    @Test func clickShrinksThenReturns() {
        let click = 3.0
        let duration = OverlayStyle.clickPulseDuration
        let look = appearance([.pointer(t: 1, x: 0, y: 0), .click(t: click, x: 0, y: 0)])
        #expect(look.clickScale(at: click - 0.01) == 1)
        #expect(look.clickScale(at: click + duration / 3) == tuning.shrinkScale)
        let dipping = look.clickScale(at: click + duration / 6)
        #expect(dipping < 1 && dipping > tuning.shrinkScale)
        #expect(look.clickScale(at: click + duration) == 1)
    }

    @Test func aSecondClickDipsFromWhereTheFirstLeftOff() {
        let look = appearance([.pointer(t: 1, x: 0, y: 0), .click(t: 3, x: 0, y: 0), .click(t: 3.2, x: 0, y: 0)])
        let before = look.clickScale(at: 3.2 - 1e-6)
        let at = look.clickScale(at: 3.2)
        #expect(before < 1)
        #expect(abs(before - at) < 1e-3)
    }
}
