import Foundation
import Testing
@testable import LunettaCore

struct ZoomSegmentTests {
    @Test func normalizingSortsClampsAndResolvesOverlaps() {
        let a = ZoomSegment(id: UUID(), start: 4, end: 6, level: 9, spot: CGPoint(x: 1.4, y: -1), follow: .lockedThenPans)
        let b = ZoomSegment(id: UUID(), start: 1, end: 5, level: 1, spot: CGPoint(x: 0.5, y: 0.5), follow: .locked)
        let empty = ZoomSegment(id: UUID(), start: 7, end: 7, level: 2, spot: .zero, follow: .locked)
        let result = ZoomSegment.normalized([a, b, empty])
        #expect(result.map(\.id) == [b.id, a.id])
        #expect(result[0].level == 1.25 && result[1].level == 3)
        #expect(result[1].start == 5 && result[1].spot == CGPoint(x: 1, y: 0))
    }

    @Test func aSegmentSwallowedByAnEarlierOneIsDropped() {
        let long = ZoomSegment(id: UUID(), start: 0, end: 10, level: 2, spot: .zero, follow: .locked)
        let inside = ZoomSegment(id: UUID(), start: 2, end: 4, level: 2, spot: .zero, follow: .locked)
        #expect(ZoomSegment.normalized([long, inside]).map(\.id) == [long.id])
    }
}
