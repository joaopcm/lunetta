import AppKit
import Carbon.HIToolbox
import XCTest

final class SmartSnapUITests: LunettaUITestCase {
    /// Pinned because the − and + keys save where they left off, and an earlier run would move the start.
    override var extraLaunchArguments: [String] { ["-smartSnapSensitivity", "4"] }

    /// From the card's top-left, in points: a magenta button in a faint ring, on a dark card.
    private let card = CGRect(x: 200, y: 200, width: 300, height: 200)
    private let button = CGRect(x: 100, y: 70, width: 100, height: 60)
    private let ringWidth: CGFloat = 10

    @MainActor func testDrawingAroundAButtonCapturesJustTheButtonOnReturn() {
        showCard()
        drawAroundTheButton()
        assertPNGCount(0)
        postKey(kVK_Return)
        let png = waitForPNGs(count: 1, after: .smartSnap)[0]

        let scale = pointerScreen.backingScaleFactor
        XCTAssertEqual(pixelSize(of: png), CGSize(width: button.width * scale, height: button.height * scale), "Smart Snap did not pick the button alone")
        let share = pixelShare(of: png) { r, g, b in r > 200 && g < 80 && b > 200 }
        XCTAssertGreaterThan(share, 0.95, "the capture is \(Int(share * 100))% magenta, not the button")
    }

    @MainActor func testPlusTakesInTheFaintRing() {
        showCard()
        drawAroundTheButton()
        for _ in 1...3 {
            postKey(kVK_ANSI_Equal)
        }
        postKey(kVK_Return)
        let png = waitForPNGs(count: 1, after: .smartSnap)[0]

        let scale = pointerScreen.backingScaleFactor
        let ring = button.insetBy(dx: -ringWidth, dy: -ringWidth)
        XCTAssertEqual(pixelSize(of: png), CGSize(width: ring.width * scale, height: ring.height * scale), "three presses of + did not take in the ring")
    }

    @MainActor private func drawAroundTheButton() {
        press(.smartSnap)
        waitForOverlay(after: .smartSnap)
        let inner = card.insetBy(dx: 20, dy: 20)
        point(onOverlayAt: CGVector(dx: inner.minX, dy: inner.minY))
            .press(forDuration: 0.1, thenDragTo: point(onOverlayAt: CGVector(dx: inner.maxX, dy: inner.maxY)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    }

    @MainActor private func showCard() {
        let screen = pointerScreen.frame
        let frame = CGRect(x: screen.minX + card.minX, y: screen.maxY - card.maxY, width: card.width, height: card.height)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.backgroundColor = NSColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1)
        window.level = .floating
        let content = NSView(frame: CGRect(origin: .zero, size: card.size))
        let flipped = { (rect: CGRect) in CGRect(x: rect.minX, y: self.card.height - rect.maxY, width: rect.width, height: rect.height) }
        content.addSubview(filled(flipped(button.insetBy(dx: -ringWidth, dy: -ringWidth)), NSColor(srgbRed: 0.14, green: 0.14, blue: 0.14, alpha: 1)))
        content.addSubview(filled(flipped(button), NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)))
        window.contentView = content
        window.orderFrontRegardless()
        addTeardownBlock { @MainActor in window.orderOut(nil) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    }

    @MainActor private func filled(_ frame: CGRect, _ color: NSColor) -> NSView {
        let view = NSView(frame: frame)
        view.wantsLayer = true
        view.layer?.backgroundColor = color.cgColor
        return view
    }
}
