import AppKit
import LunettaCapture
import LunettaCore
import Testing
@testable import Lunetta

@MainActor struct ScrollingStageTests {
    let display = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
    let area = CGRect(x: 200, y: 300, width: 600, height: 400)

    @Test func thumbnailPixelSizeIsTheCardsImageInPixelsOfTheAreasDisplay() {
        let stage = ScrollingStage()
        stage.prepare(area, on: display)
        defer { stage.dismiss() }

        #expect(stage.thumbnailPixelSize.width == Int((ScrollingStage.thumbnailWidth - 10) * 2))
        #expect(stage.thumbnailPixelSize.maxHeight == Int((area.height - 10) * 2))
    }

    @Test func thumbnailSitsOutsideTheAreasBottomRightCornerAndGrowsWithTheCapture() throws {
        let stage = ScrollingStage()
        stage.prepare(area, on: display)
        defer { stage.dismiss() }
        let thumbnail = try #require(stage.windows.dropFirst().first)

        #expect(thumbnail.ignoresMouseEvents)
        #expect(thumbnail.alphaValue == 0)

        stage.show(StitchUpdate(state: .tracking, height: 1000, appendedRows: 200), thumbnail: image(width: 360, height: 200))
        #expect(thumbnail.frame == CGRect(x: area.maxX + 12, y: area.minY, width: 190, height: 110))

        stage.show(StitchUpdate(state: .tracking, height: 1400, appendedRows: 400), thumbnail: image(width: 360, height: 280))
        #expect(thumbnail.frame == CGRect(x: area.maxX + 12, y: area.minY, width: 190, height: 150))
    }

    @Test func stagedWindowsAreChromeUntilTheStageCloses() {
        let stage = ScrollingStage()
        stage.prepare(area, on: display)
        let ids = stage.windows.map { UInt32($0.windowNumber) }

        #expect(stage.windows.count == 3)
        #expect(Set(ids).isSubset(of: Set(CaptureChrome.windowIDs())))

        stage.finish()

        #expect(stage.windows.isEmpty)
    }

    @Test func outlineLetsThePointerThroughAndControlsNeverTakeTheKeyboard() throws {
        let stage = ScrollingStage()
        stage.prepare(area, on: display)
        defer { stage.dismiss() }
        let outline = try #require(stage.windows.first)
        let controls = try #require(stage.windows.last)

        #expect(outline.ignoresMouseEvents)
        #expect(outline.frame == display.frame)
        #expect(!controls.canBecomeKey)
        #expect(controls.styleMask.contains(.nonactivatingPanel))
        #expect(controls.isVisible && outline.isVisible)
    }

    @Test func doneResolvesTheDecisionAndOrdersTheWindowsOutAtOnce() async {
        let stage = ScrollingStage()
        stage.prepare(area, on: display)
        let windows = stage.windows

        stage.finish()

        #expect(windows.allSatisfy { !$0.isVisible })
        #expect(await stage.decision() == .done)
    }

    @Test func cancelResolvesCancelled() async {
        let stage = ScrollingStage()
        stage.prepare(area, on: display)
        stage.cancel()

        #expect(await stage.decision() == .cancelled)
    }

    @Test func dismissResolvesAPendingDecisionWithCancelled() async {
        let stage = ScrollingStage()
        stage.prepare(area, on: display)
        let waiting = Task { await stage.decision() }
        await Task.yield()

        stage.dismiss()

        #expect(await waiting.value == .cancelled)
    }

    @Test func aClosedStageStaysClosed() async {
        let stage = ScrollingStage()
        stage.prepare(area, on: display)
        stage.dismiss()
        stage.finish()

        #expect(await stage.decision() == .cancelled)
        #expect(stage.windows.isEmpty)
    }

    @Test func showUpdatesHeightAndLostOverlapUntilTheDecision() {
        let stage = ScrollingStage()
        stage.prepare(area, on: display)

        stage.show(StitchUpdate(state: .lostOverlap, height: 1600, appendedRows: 0), thumbnail: nil)
        #expect(stage.heightText == "800 pt")
        #expect(stage.isLostOverlap)

        stage.show(StitchUpdate(state: .tracking, height: 1700, appendedRows: 100), thumbnail: nil)
        #expect(!stage.isLostOverlap)

        stage.show(StitchUpdate(state: .lostOverlap, height: 1700, appendedRows: 0), thumbnail: nil)
        stage.finish()
        stage.show(StitchUpdate(state: .tracking, height: 4000, appendedRows: 10), thumbnail: nil)
        #expect(stage.heightText == "850 pt")
        #expect(stage.isLostOverlap)
    }

    @Test func aGrowingHeightWidensTheControlsOfANarrowArea() throws {
        let stage = ScrollingStage()
        stage.prepare(CGRect(x: 200, y: 300, width: 120, height: 400), on: display)
        defer { stage.dismiss() }
        let controls = try #require(stage.windows.last)
        let width = controls.frame.width

        stage.show(StitchUpdate(state: .tracking, height: 40_000, appendedRows: 39_200), thumbnail: nil)

        #expect(controls.frame.width > width)
    }

    @Test func heightIsShownInPointsOfTheDisplay() {
        #expect(ScrollingStage.heightLabel(pixels: 3000, scale: 2) == "1500 pt")
        #expect(ScrollingStage.heightLabel(pixels: 333, scale: 1) == "333 pt")
    }

    @Test func aNewCaptureStartsAFreshStage() async {
        let stage = ScrollingStage()
        stage.prepare(area, on: display)
        stage.cancel()
        stage.prepare(area, on: display)
        stage.finish()

        #expect(await stage.decision() == .done)
    }

    private func image(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }
}
