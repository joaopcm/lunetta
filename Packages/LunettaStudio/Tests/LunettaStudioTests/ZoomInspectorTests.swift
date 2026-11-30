import AppKit
import LunettaCore
import Testing
@testable import LunettaStudio

private func zoom(level: Double, follow: ZoomFollow) -> ZoomSegment {
    ZoomSegment(id: UUID(), start: 1, end: 2, level: level, spot: CGPoint(x: 0.5, y: 0.5), follow: follow)
}

@MainActor struct ZoomInspectorTests {
    @Test func itShowsTheFirstZoomsLevelAndFollow() {
        let inspector = ZoomInspector(headroom: 1)
        inspector.show([zoom(level: 2, follow: .locked), zoom(level: 1.5, follow: .lockedThenPans)])

        #expect(inspector.levelSlider.doubleValue == 2)
        #expect(inspector.levelSlider.minValue == ZoomLevels.range.lowerBound && inspector.levelSlider.maxValue == ZoomLevels.range.upperBound)
        #expect(inspector.levelLabel.stringValue == "2×")
        #expect(inspector.followPopUp.titleOfSelectedItem == "Locked")
    }

    @Test func movingTheSliderReportsTheLevel() {
        let inspector = ZoomInspector(headroom: 1)
        var levels: [Double] = []
        inspector.onLevel = { levels.append($0) }

        inspector.levelSlider.doubleValue = 2.25
        inspector.levelSlider.sendAction(inspector.levelSlider.action, to: inspector.levelSlider.target)

        #expect(levels == [2.25])
        #expect(inspector.levelLabel.stringValue == "2.25×")
    }

    @Test func choosingAFollowModeReportsIt() {
        let inspector = ZoomInspector(headroom: 1)
        var follows: [ZoomFollow] = []
        inspector.onFollow = { follows.append($0) }

        inspector.followPopUp.selectItem(withTitle: "Locked, then pans")
        inspector.followPopUp.sendAction(inspector.followPopUp.action, to: inspector.followPopUp.target)

        #expect(follows == [.lockedThenPans])
    }

    @Test func theLosslessTickShowsOnlyInsideTheRange() {
        #expect(ZoomInspector(headroom: 1).losslessTick.isHidden)
        #expect(ZoomInspector(headroom: 1.2).losslessTick.isHidden, "below the lowest level every zoom upscales")
        let inspector = ZoomInspector(headroom: 1.57)
        #expect(!inspector.losslessTick.isHidden)
        #expect(inspector.losslessTick.toolTip == "Up to 1.57× stays sharp")
    }

    @Test func applyToAllReports() {
        let inspector = ZoomInspector(headroom: 1)
        var applied = 0
        inspector.onApplyToAll = { applied += 1 }

        inspector.applyToAllButton.performClick(nil)

        #expect(applied == 1)
    }
}
