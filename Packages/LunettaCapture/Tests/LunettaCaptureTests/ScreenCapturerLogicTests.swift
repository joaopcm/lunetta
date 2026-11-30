import CoreGraphics
import Foundation
import LunettaCore
import ScreenCaptureKit
import Synchronization
import Testing
@testable import LunettaCapture

private func window(_ id: UInt32) -> CapturableWindow {
    CapturableWindow(id: id, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
}

@Test func windowsFollowZOrderWithUnknownWindowsLast() {
    let sorted = ScreenCapturer.sortedFrontToBack([window(1), window(9), window(2), window(3)], zOrder: [3, 1, 2])
    #expect(sorted.map(\.id) == [3, 1, 2, 9])
}

private let retina = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), scale: 2)
private let external = DisplayInfo(id: 2, frame: CGRect(x: -1920, y: -200, width: 1920, height: 1080), scale: 1)

@Test func streamConfigurationMatchesAreaCapture() throws {
    let onRetina = try #require(ScreenCapturer.streamConfiguration(for: CGRect(x: 100, y: 200, width: 300, height: 400), on: retina))
    #expect(onRetina.sourceRect == CGRect(x: 100, y: 382, width: 300, height: 400))
    #expect(onRetina.width == 600 && onRetina.height == 800)

    let clipped = try #require(ScreenCapturer.streamConfiguration(for: CGRect(x: -100, y: 0, width: 300, height: 300.25), on: external))
    #expect(clipped.sourceRect == CGRect(x: 1820, y: 580, width: 100, height: 300))
    #expect(clipped.width == 100 && clipped.height == 300)

    #expect(ScreenCapturer.streamConfiguration(for: CGRect(x: 5000, y: 5000, width: 10, height: 10), on: retina) == nil)
}

@Test(arguments: [
    CGRect(x: 67.828125, y: 695.80859375, width: 990.04296875, height: 654.73046875),
    CGRect(x: 10.3, y: 20.7, width: 50.4, height: 30.6),
    CGRect(x: -1820.25, y: 680.5, width: 333.5, height: 101.75),
])
func streamOutputIsTheSourceAtExactlyItsScale(selection: CGRect) throws {
    for display in [retina, external, DisplayInfo(id: 4, frame: CGRect(x: 0, y: 0, width: 3008, height: 1692), scale: 2)] {
        guard let area = ScreenCapturer.streamConfiguration(for: selection, on: display) else { continue }
        #expect(CGFloat(area.width) == area.sourceRect.width * display.scale)
        #expect(CGFloat(area.height) == area.sourceRect.height * display.scale)
        #expect((area.sourceRect.minX * display.scale).rounded() == area.sourceRect.minX * display.scale)
        #expect((area.sourceRect.minY * display.scale).rounded() == area.sourceRect.minY * display.scale)
    }
}

@Test func scrollingStreamDeclinedByTheUserReportsMissingPermission() {
    let declined = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
    #expect(ScrollingFrames.stopError(declined) as? CaptureError == .permissionDenied)

    let other = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.attemptToStopStreamState.rawValue)
    #expect((ScrollingFrames.stopError(other) as NSError).code == other.code)
}

@Test func frameBufferKeepsTheNewestFramesWhenTheConsumerFallsBehind() async throws {
    let (buffer, frames) = FrameBuffer.make(limit: 3)
    for value in UInt8(1)...5 {
        buffer.push(Frame(width: 1, height: 1, bytesPerRow: 4, pixels: [value, value, value, 255]))
    }
    buffer.finish()

    var received: [UInt8] = []
    for try await frame in frames { received.append(frame.pixels[0]) }
    #expect(received == [3, 4, 5])
    #expect(buffer.droppedFrames == 2)
}

@Test func droppedFramesAreReportedOncePerCaptureWithTheirCount() {
    let reports = Mutex<[String]>([])
    let (buffer, frames) = FrameBuffer.make(limit: 3) { message in reports.withLock { $0.append(message) } }
    for value in UInt8(1)...5 {
        buffer.push(Frame(width: 1, height: 1, bytesPerRow: 4, pixels: [value, value, value, 255]))
    }
    #expect(reports.withLock { $0 }.isEmpty)
    buffer.finish()
    buffer.finish(throwing: CaptureError.permissionDenied)
    #expect(reports.withLock { $0 } == [
        "Scrolling capture dropped 2 frames: the consumer fell more than scrollingBufferedFrames=3 frames behind.",
    ])
    withExtendedLifetime(frames) {}
}

@Test func droppingTheFramesStreamRunsTheTerminationAction() {
    let terminated = Mutex(false)
    let buffer: FrameBuffer
    do {
        let (made, frames) = FrameBuffer.make(limit: 1)
        buffer = made
        buffer.onTermination { terminated.withLock { $0 = true } }
        withExtendedLifetime(frames) {}
    }
    #expect(terminated.withLock { $0 })
    withExtendedLifetime(buffer) {}
}

private actor StopLog {
    private(set) var events: [String] = []
    func record(_ event: String) { events.append(event) }
}

@Test func secondStopWaitsForTheStopInProgress() async {
    let stopOnce = StopOnce()
    let log = StopLog()
    let (started, signalStarted) = AsyncStream<Void>.makeStream()
    let first = Task {
        await stopOnce.run {
            signalStarted.finish()
            try? await Task.sleep(for: .milliseconds(100))
            await log.record("stream stopped")
        }
    }
    for await _ in started {}
    await stopOnce.run { await log.record("second stop ran its own work") }
    await log.record("second stop returned")
    await first.value
    #expect(await log.events == ["stream stopped", "second stop returned"])
}
