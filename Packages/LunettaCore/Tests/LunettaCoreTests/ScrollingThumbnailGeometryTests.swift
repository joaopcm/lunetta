import Foundation
import Testing
@testable import LunettaCore

private let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
private let gap: CGFloat = 12

@Test func thumbnailSitsRightOfTheAreaWithItsBottomLevel() {
    let area = CGRect(x: 200, y: 300, width: 600, height: 400)
    let side = ScrollingThumbnailGeometry.side(width: 190, area: area, visible: visible, gap: gap)
    #expect(side == .right)
    let frame = ScrollingThumbnailGeometry.frame(size: CGSize(width: 190, height: 120), side: side, area: area, visible: visible, gap: gap)
    #expect(frame == CGRect(x: 812, y: 300, width: 190, height: 120))
}

@Test func thumbnailGoesLeftWhenTheScreenEndsOnTheRight() {
    let area = CGRect(x: 600, y: 300, width: 700, height: 400)
    let side = ScrollingThumbnailGeometry.side(width: 190, area: area, visible: visible, gap: gap)
    #expect(side == .left)
    let frame = ScrollingThumbnailGeometry.frame(size: CGSize(width: 150, height: 120), side: side, area: area, visible: visible, gap: gap)
    #expect(frame.maxX == area.minX - gap)
    #expect(frame.minY == area.minY)
}

@Test func thumbnailGoesInsideTheCornerOfAnAreaThatFillsTheScreen() {
    let area = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let side = ScrollingThumbnailGeometry.side(width: 190, area: area, visible: visible, gap: gap)
    #expect(side == .inside)
    let frame = ScrollingThumbnailGeometry.frame(size: CGSize(width: 190, height: 120), side: side, area: area, visible: visible, gap: gap)
    #expect(frame == CGRect(x: 1440 - gap - 190, y: gap, width: 190, height: 120))
    #expect(ScrollingThumbnailGeometry.maxHeight(side: side, area: area, visible: visible, gap: gap) == (875 - 2 * gap) / 2)
}

@Test func thumbnailGrowsNoTallerThanTheAreaBesideIt() {
    let area = CGRect(x: 200, y: 300, width: 600, height: 400)
    #expect(ScrollingThumbnailGeometry.maxHeight(side: .right, area: area, visible: visible, gap: gap) == 400)
    let tall = CGRect(x: 200, y: 0, width: 600, height: 875)
    #expect(ScrollingThumbnailGeometry.maxHeight(side: .right, area: tall, visible: visible, gap: gap) == 875 - 2 * gap)
}

@Test func thumbnailStaysOnScreenAtTheBottomAndTop() {
    let low = CGRect(x: 200, y: 0, width: 600, height: 400)
    let raised = ScrollingThumbnailGeometry.frame(size: CGSize(width: 190, height: 120), side: .right, area: low, visible: visible, gap: gap)
    #expect(raised.minY == gap)
    let high = CGRect(x: 200, y: 800, width: 600, height: 75)
    let lowered = ScrollingThumbnailGeometry.frame(size: CGSize(width: 190, height: 120), side: .right, area: high, visible: visible, gap: gap)
    #expect(lowered.maxY == visible.maxY - gap)
}
