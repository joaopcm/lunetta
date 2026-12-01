import Foundation
import Testing
@testable import LunettaCore

struct CursorStyleTests {
    @Test func recordedStyleFollowsClicks() {
        let pulsing = CursorStyle.recorded(clicks: true)
        #expect(pulsing.clickEffect == .pulse)
        #expect(pulsing.visible)
        #expect(pulsing.size == 1)
        #expect(pulsing.smoothing == 0)
        #expect(!pulsing.hidesWhenIdle)
        #expect(CursorStyle.recorded(clicks: false).clickEffect == CursorClickEffect.none)
    }

    @Test func decodeClampsSizeAndSmoothing() throws {
        let json = #"{"visible": true, "size": 9, "smoothing": -1, "hidesWhenIdle": false, "clickEffect": "shrink"}"#
        let style = try JSONDecoder().decode(CursorStyle.self, from: Data(json.utf8))
        #expect(style.size == CursorStyle.sizeLimit)
        #expect(style.smoothing == 0)
        #expect(style.clickEffect == .shrink)

        let small = #"{"visible": true, "size": 0.2, "smoothing": 4, "hidesWhenIdle": true, "clickEffect": "none"}"#
        let clampedUp = try JSONDecoder().decode(CursorStyle.self, from: Data(small.utf8))
        #expect(clampedUp.size == 1)
        #expect(clampedUp.smoothing == 1)
    }

    @Test func standardTuningHasNoProblem() {
        let standard = CursorTuning.standard
        #expect(CursorTuning.problem(
            maxTimeConstant: standard.maxTimeConstant,
            catchUpTimeConstants: standard.catchUpTimeConstants,
            teleportDistance: standard.teleportDistance,
            idleDelay: standard.idleDelay,
            shrinkScale: standard.shrinkScale
        ) == nil)
    }

    @Test func tuningRejectsBadValues() throws {
        let timeConstant = try #require(CursorTuning.problem(maxTimeConstant: 0, catchUpTimeConstants: 3, teleportDistance: 400, idleDelay: 1.5, shrinkScale: 0.8))
        #expect(timeConstant.contains("maxTimeConstant") && timeConstant.contains("0"))

        let shrink = try #require(CursorTuning.problem(maxTimeConstant: 0.3, catchUpTimeConstants: 3, teleportDistance: 400, idleDelay: 1.5, shrinkScale: 1.2))
        #expect(shrink.contains("shrinkScale") && shrink.contains("1.2"))
        #expect(CursorTuning.problem(maxTimeConstant: 0.3, catchUpTimeConstants: 3, teleportDistance: 400, idleDelay: 1.5, shrinkScale: 0) != nil)
        #expect(CursorTuning.problem(maxTimeConstant: 0.3, catchUpTimeConstants: 3, teleportDistance: 400, idleDelay: 1.5, shrinkScale: 1) == nil)

        #expect(CursorTuning.problem(maxTimeConstant: 0.3, catchUpTimeConstants: 0, teleportDistance: 400, idleDelay: 1.5, shrinkScale: 0.8)?.contains("catchUpTimeConstants") == true)
        #expect(CursorTuning.problem(maxTimeConstant: 0.3, catchUpTimeConstants: 3, teleportDistance: 0, idleDelay: 1.5, shrinkScale: 0.8)?.contains("teleportDistance") == true)
        #expect(CursorTuning.problem(maxTimeConstant: 0.3, catchUpTimeConstants: 3, teleportDistance: 400, idleDelay: -1, shrinkScale: 0.8)?.contains("idleDelay") == true)
    }
}
