import Foundation
import Testing
@testable import LunettaCore

struct CursorPathTests {
    private let step = 1.0 / 60

    private func samples(from start: Double, to end: Double, _ position: (Double) -> CGPoint) -> [CaptureEvent] {
        stride(from: start, through: end + 1e-9, by: step).map { t in
            let point = position(t)
            return .pointer(t: t, x: point.x, y: point.y)
        }
    }

    private func path(_ events: [CaptureEvent], span: ClosedRange<Double>, smoothing: Double) -> CursorPath {
        CursorPath(log: CaptureEventLog(events), span: span, smoothing: smoothing, frameRate: .sixty)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }

    @Test func offIsRaw() {
        let events = samples(from: 0, to: 3) { t in CGPoint(x: 300 * t + 7 * sin(40 * t), y: 50 * cos(3 * t)) }
        let log = CaptureEventLog(events)
        let off = CursorPath(log: log, span: 0...3, smoothing: 0, frameRate: .sixty)
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<100 {
            let t = Double.random(in: -0.5...3.5, using: &generator)
            #expect(off.pointer(at: t) == log.pointer(at: t))
        }
    }

    @Test func landsOnEveryClick() {
        var events = samples(from: 0, to: 0.5) { _ in CGPoint(x: 100, y: 100) }
        events += samples(from: 0.5 + step, to: 0.6) { t in CGPoint(x: 100 + 600 * (t - 0.5) / 0.1, y: 100) }
        events += samples(from: 0.6 + step, to: 1.5) { _ in CGPoint(x: 700, y: 100) }
        let click = CGPoint(x: 701, y: 99)
        events.append(.click(t: 0.65, x: click.x, y: click.y))
        events.append(.click(t: 1.2371, x: 700, y: 100))
        let smoothed = path(events, span: 0...1.5, smoothing: 1)
        #expect(smoothed.pointer(at: 0.65) == click)
        #expect(smoothed.pointer(at: 1.2371) == CGPoint(x: 700, y: 100))
        #expect(distance(smoothed.pointer(at: 0.65 - step / 4)!, click) < distance(smoothed.pointer(at: 0.6)!, click))
    }

    @Test func doubleClickNoJump() {
        var events = samples(from: 0, to: 0.5) { _ in CGPoint(x: 0, y: 0) }
        events += samples(from: 0.5 + step, to: 0.9) { t in CGPoint(x: 600 * (t - 0.5) / 0.4, y: 0) }
        events += samples(from: 0.9 + step, to: 2) { _ in CGPoint(x: 600, y: 0) }
        let first = CGPoint(x: 600, y: 0)
        let second = CGPoint(x: 602, y: 1)
        events += [.click(t: 1.0, x: first.x, y: first.y), .click(t: 1.2, x: second.x, y: second.y)]
        let log = CaptureEventLog(events)
        let smoothed = CursorPath(log: log, span: 0...2, smoothing: 1, frameRate: .sixty)
        #expect(smoothed.pointer(at: 1.0) == first)
        #expect(smoothed.pointer(at: 1.2) == second)

        let times = stride(from: 0.8, through: 1.4, by: step / 4).map { $0 }
        let largestRawMove = zip(times, times.dropFirst()).map { distance(log.pointer(at: $0)!, log.pointer(at: $1)!) }.max()!
        let outputs = times.map { smoothed.pointer(at: $0)! }
        for (a, b) in zip(outputs, outputs.dropFirst()) {
            #expect(distance(a, b) <= max(largestRawMove, 0.5))
        }
    }

    @Test func reducesShake() {
        let events = samples(from: 0, to: 2) { t in CGPoint(x: 200 * t, y: 300 + 3 * sin(2 * .pi * 12 * t)) }
        let smoothed = path(events, span: 0...2, smoothing: 1)
        for t in stride(from: 0.5, through: 2, by: step / 3) {
            #expect(abs(smoothed.pointer(at: t)!.y - 300) <= 1)
        }
        let raw = CaptureEventLog(events)
        let rawDeviation = stride(from: 0.5, through: 2, by: step / 3).map { abs(raw.pointer(at: $0)!.y - 300) }.max()!
        #expect(rawDeviation > 2.5)
    }

    @Test func followsExactlyWhileHeld() {
        var events = samples(from: 0, to: 1) { _ in CGPoint(x: 50, y: 50) }
        events += samples(from: 1 + step, to: 1.5) { t in CGPoint(x: 50 + 300 * (t - 1) / 0.5, y: 50) }
        events += samples(from: 1.5 + step, to: 3) { _ in CGPoint(x: 350, y: 50) }
        events += [.click(t: 1, x: 50, y: 50), .release(t: 1.5)]
        let log = CaptureEventLog(events)
        let smoothed = CursorPath(log: log, span: 0...3, smoothing: 1, frameRate: .sixty)
        for t in stride(from: 1, through: 1.5, by: step / 3) {
            #expect(smoothed.pointer(at: t) == log.pointer(at: t))
        }
    }

    @Test func aLostReleaseKeepsSmoothing() {
        let events = samples(from: 0, to: 3) { (t: Double) -> CGPoint in CGPoint(x: 200 * t, y: 300 + 3 * sin(2 * .pi * 12 * t)) }
            + [.click(t: 0.5, x: 100, y: 300), .click(t: 2.5, x: 500, y: 300), .release(t: 2.56)]
        let log = CaptureEventLog(events)
        let smoothed = CursorPath(log: log, span: 0...3, smoothing: 1, frameRate: .sixty)
        for t in stride(from: 1.0, through: 2.0, by: step / 3) {
            let y: Double = smoothed.pointer(at: t)!.y
            #expect(abs(y - 300) <= 1)
        }
    }

    @Test func aHeldClickOffThePathEasesOntoIt() {
        let events = samples(from: 0, to: 2) { _ in CGPoint(x: 400, y: 200) }
            + [.click(t: 1, x: 415, y: 200), .release(t: 1.08)]
        let log = CaptureEventLog(events)
        let smoothed = CursorPath(log: log, span: 0...2, smoothing: 1, frameRate: .sixty)
        #expect(smoothed.pointer(at: 1) == CGPoint(x: 415, y: 200))
        let times: [Double] = stride(from: 1.0, through: 1.1, by: 1.0 / 960).map { $0 }
        let outputs: [CGPoint] = times.map { smoothed.pointer(at: $0)! }
        for (a, b) in zip(outputs, outputs.dropFirst()) {
            #expect(distance(a, b) <= 1)
        }
        #expect(smoothed.pointer(at: 1 + 2 * step) == CGPoint(x: 400, y: 200))
    }

    @Test func doubleClickWithReleasesNoJump() {
        var events = samples(from: 0, to: 0.5) { _ in CGPoint(x: 0, y: 0) }
        events += samples(from: 0.5 + step, to: 0.9) { (t: Double) -> CGPoint in CGPoint(x: 600 * (t - 0.5) / 0.4, y: 0) }
        events += samples(from: 0.9 + step, to: 2) { _ in CGPoint(x: 600, y: 0) }
        events += [.click(t: 1.0, x: 600, y: 0), .release(t: 1.08), .click(t: 1.2, x: 602, y: 1), .release(t: 1.28)]
        let log = CaptureEventLog(events)
        let smoothed = CursorPath(log: log, span: 0...2, smoothing: 1, frameRate: .sixty)
        #expect(smoothed.pointer(at: 1.0) == CGPoint(x: 600, y: 0))
        #expect(smoothed.pointer(at: 1.2) == CGPoint(x: 602, y: 1))
        let times: [Double] = stride(from: 0.8, through: 1.4, by: 1.0 / 960).map { $0 }
        let outputs: [CGPoint] = times.map { smoothed.pointer(at: $0)! }
        for (a, b) in zip(outputs, outputs.dropFirst()) {
            #expect(distance(a, b) <= 2.5)
        }
    }

    @Test func exactAtAReleaseBetweenFrames() {
        var events = samples(from: 0, to: 1) { _ in CGPoint(x: 50, y: 50) }
        events += stride(from: 1.003, through: 3, by: 1.0 / 97).map { (t: Double) -> CaptureEvent in
            let since: Double = t - 1
            return .pointer(t: t, x: 50 + 600 * since * since, y: 50 + 90 * since)
        }
        let release = 1.5 + step * 0.37
        events += [.click(t: 1, x: 50, y: 50), .release(t: release)]
        let log = CaptureEventLog(events)
        let smoothed = CursorPath(log: log, span: 0...3, smoothing: 1, frameRate: .sixty)
        let atRelease = smoothed.pointer(at: release)!
        let raw = log.pointer(at: release)!
        #expect(distance(atRelease, raw) < 1e-9)
    }

    @Test func noGlideAcrossTeleport() {
        var events = samples(from: 0, to: 1) { _ in CGPoint(x: 0, y: 0) }
        events += samples(from: 1 + step, to: 2) { _ in CGPoint(x: 2000, y: 0) }
        let log = CaptureEventLog(events)
        let smoothed = CursorPath(log: log, span: 0...2, smoothing: 1, frameRate: .sixty)
        let next = 1 + 2 * step
        #expect(smoothed.pointer(at: next) == log.pointer(at: next))
        #expect(smoothed.pointer(at: 1.5) == CGPoint(x: 2000, y: 0))
    }

    @Test func aFastFlickAtThirtyFramesStillGlides() {
        var events = samples(from: 0, to: 1) { _ in CGPoint(x: 0, y: 0) }
        let flickStep: Double = 1.0 / 120
        events += stride(from: 1 + flickStep, through: 1 + 4 * flickStep, by: flickStep).map { (t: Double) -> CaptureEvent in
            let since: Double = t - 1
            return .pointer(t: t, x: 500 * since * 30, y: 0)
        }
        events += samples(from: 1.04, to: 2) { _ in CGPoint(x: 500, y: 0) }
        let log = CaptureEventLog(events)
        let smoothed = CursorPath(log: log, span: 0...2, smoothing: 1, frameRate: .thirty)
        let next = 1 + 2.0 / 30
        #expect(smoothed.pointer(at: next)!.x < log.pointer(at: next)!.x - 100)
    }

    @Test func startsOnTheRawPointer() {
        let events = samples(from: 4, to: 6) { t in CGPoint(x: 500 * t, y: 0) }
        let log = CaptureEventLog(events)
        let smoothed = CursorPath(log: log, span: 5...6, smoothing: 1, frameRate: .sixty)
        #expect(smoothed.pointer(at: 5) == log.pointer(at: 5))
    }

    @Test func emptyAndZeroLength() {
        let onlyClicks = path([.click(t: 1, x: 3, y: 4)], span: 0...2, smoothing: 1)
        #expect(onlyClicks.pointer(at: 1) == nil)
        #expect(onlyClicks.pointer(at: 1.5) == nil)

        let zero = path(samples(from: 4, to: 6) { _ in CGPoint(x: 1, y: 2) }, span: 5...5, smoothing: 0.7)
        #expect(zero.pointer(at: 5) == CGPoint(x: 1, y: 2))
        #expect(zero.pointer(at: 5.5) == CGPoint(x: 1, y: 2))
    }

    @Test func deterministic() {
        var events = samples(from: 0, to: 2) { t in CGPoint(x: 300 * t + 5 * sin(30 * t), y: 80 * cos(4 * t)) }
        events.append(.click(t: 1.1, x: 330, y: 0))
        let a = path(events, span: 0...2, smoothing: 0.6)
        let b = path(events, span: 0...2, smoothing: 0.6)
        for t in stride(from: 0, through: 2, by: 0.01) {
            #expect(a.pointer(at: t) == b.pointer(at: t))
        }
    }
}
