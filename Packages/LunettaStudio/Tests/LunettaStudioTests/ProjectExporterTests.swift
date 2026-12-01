import AVFoundation
import CoreImage
import Foundation
import ImageIO
import LunettaCore
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import LunettaStudio

private let fps: Int32 = 30
private let screenSize = PixelSize(width: 320, height: 240)
private let area = CGRect(x: 100, y: 100, width: 320, height: 240)
private let partStarts = [1000.0, 2000.0]
private let bubble = CGRect(x: 120, y: 120, width: 80, height: 80)
private let bt709: [String: String] = [
    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
]

struct Fixture {
    let root: URL
    var project: RecordingProject

    var folder: URL { root.appending(path: "project") }
    var output: URL { root.appending(path: "saved/Recording.mp4") }
    var scratch: URL { folder.appending(path: "render.mp4") }

    static func make(screenGrays: [Int] = [128, 128], extraEvents: [[CaptureEvent]] = [[], []]) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "LunettaExport-\(UUID().uuidString)")
        let folder = root.appending(path: "project")
        try FileManager.default.createDirectory(at: folder.appending(path: "cursors"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "saved"), withIntermediateDirectories: true)
        try writeCursor(to: folder.appending(path: "cursors/arrow.png"))
        var parts: [ProjectPart] = []
        for (index, start) in partStarts.enumerated() {
            let n = index + 1
            let part = ProjectPart(
                screen: "part-\(n).screen.mp4",
                camera: n == 1 ? "part-1.camera.mov" : nil,
                events: "part-\(n).events.jsonl",
                screenStartHostTime: start,
                cameraStartHostTime: n == 1 ? start + 0.5 : nil
            )
            try await writeScreen(to: folder.appending(path: part.screen), gray: screenGrays[index])
            try writeEvents([
                .pointer(t: start, x: 260, y: 220),
                .cursor(t: start, image: "arrow.png", hotspotX: 1, hotspotY: 1),
                .bubble(t: start, frame: bubble),
            ] + extraEvents[index], to: folder.appending(path: part.events))
            parts.append(part)
        }
        try await writeCamera(to: folder.appending(path: "part-1.camera.mov"))
        let project = RecordingProject(
            id: UUID(),
            createdAt: Date(),
            mode: .area,
            region: area,
            windowID: nil,
            parts: parts,
            overlays: ProjectOverlays(clicks: true, keys: true, camera: true, clickColorHex: "#FF0000", cameraMirrored: false),
            output: ProjectOutput(file: root.appending(path: "saved/Recording.mp4"), codec: .h264, frameRate: .thirty, capsToUHD: true)
        )
        return Fixture(root: root, project: project)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    func render(budget: MemoryBudget = .unlimited, progress: @Sendable (Double) -> Void = { _ in }) async throws(RenderError) {
        let composition = try await ProjectComposition.make(project: project, folder: folder)
        try await ProjectExporter.export(
            composition, codec: .h264, frameRate: .thirty, to: output, scratch: scratch, budget: budget, progress: progress
        )
    }

    /// The screen's gray as the raw part decodes, which the export should pass through untouched.
    fileprivate func screenPixel() async throws -> RGB {
        try await ExportedFrame(folder.appending(path: "part-1.screen.mp4"), at: 1).at(60, 60)
    }

    var leftNothingBehind: Bool {
        !FileManager.default.fileExists(atPath: output.path) && !FileManager.default.fileExists(atPath: scratch.path)
    }
}

private func writeCursor(to url: URL) throws {
    let canvas = try #require(CGContext(
        data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    canvas.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(canvas.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
}

private func writeEvents(_ events: [CaptureEvent], to url: URL) throws {
    let writer = try CaptureEventWriter(file: url)
    for event in events { try writer.append(event) }
    try writer.close()
}

private func writeScreen(to url: URL, gray: Int = 128) async throws {
    try await writeMovie(to: url, type: .mp4, size: screenSize, color: { _ in RGB(r: gray, g: gray, b: gray) }, withTone: true)
}

private func writeCamera(to url: URL, color: (_ frame: Int) -> RGB = { _ in RGB(r: 255, g: 0, b: 0) }) async throws {
    try await writeMovie(to: url, type: .mov, size: PixelSize(width: 160, height: 120), color: color, withTone: false)
}

private func writeMovie(
    to url: URL,
    type: AVFileType,
    size: PixelSize,
    codec: AVVideoCodecType = .h264,
    frames: Int = Int(fps) * 2,
    color: (_ frame: Int) -> RGB,
    withTone: Bool
) async throws {
    let sampleRate = 48_000
    let writer = try AVAssetWriter(outputURL: url, fileType: type)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: codec,
        AVVideoWidthKey: size.width,
        AVVideoHeightKey: size.height,
        AVVideoColorPropertiesKey: bt709,
    ])
    video.expectsMediaDataInRealTime = true
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: size.width,
        kCVPixelBufferHeightKey as String: size.height,
    ])
    writer.add(video)
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
    ])
    audio.expectsMediaDataInRealTime = true
    if withTone { writer.add(audio) }
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let samplesPerFrame = sampleRate / Int(fps)
    for frame in 0..<frames {
        while !video.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let fill = color(frame)
        let bgra = UInt32(fill.b) | UInt32(fill.g) << 8 | UInt32(fill.r) << 16 | 255 << 24
        for y in 0..<size.height {
            UnsafeMutableRawPointer(base + y * rowBytes).bindMemory(to: UInt32.self, capacity: size.width)
                .update(repeating: bgra, count: size.width)
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        #expect(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps)))
        if withTone {
            while !audio.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            #expect(audio.append(try tone(from: frame * samplesPerFrame, count: samplesPerFrame, sampleRate: sampleRate)))
        }
    }
    video.markAsFinished()
    if withTone { audio.markAsFinished() }
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: fps))
    await writer.finishWriting()
    #expect(writer.status == .completed, "\(writer.error?.localizedDescription ?? "")")
}

private func tone(from first: Int, count: Int, sampleRate: Int) throws -> CMSampleBuffer {
    var description = AudioStreamBasicDescription(
        mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
    )
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(
        allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
        formatDescriptionOut: &format
    )
    let samples = (first..<first + count).map { Int16(sin(2 * .pi * 1000 * Double($0) / Double(sampleRate)) * 8000) }
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil, customBlockSource: nil,
        offsetToData: 0, dataLength: count * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
    )
    let data = try #require(block)
    samples.withUnsafeBytes { bytes in
        _ = CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: data, offsetIntoDestination: 0, dataLength: count * 2)
    }
    var buffer: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: data, formatDescription: try #require(format), sampleCount: count,
        presentationTimeStamp: CMTime(value: CMTimeValue(first), timescale: CMTimeScale(sampleRate)),
        packetDescriptions: nil, sampleBufferOut: &buffer
    )
    return try #require(buffer)
}

private struct RGB {
    let r, g, b: Int

    func matches(_ other: RGB) -> Bool { abs(r - other.r) <= 3 && abs(g - other.g) <= 3 && abs(b - other.b) <= 3 }
    var isCursorBlack: Bool { r <= 30 && g <= 30 && b <= 30 }
    var isCameraRed: Bool { r >= 200 && g <= 60 && b <= 60 }
}

/// A frame of the exported file, probed in Core Image's bottom-left coordinates.
private struct ExportedFrame {
    let width, height: Int
    let bytes: [UInt8]

    init(_ url: URL, at seconds: Double) async throws {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return context != nil
        }
        #expect(drawn)
        self.bytes = bytes
    }

    func at(_ x: Int, _ y: Int) -> RGB {
        let offset = ((height - 1 - y) * width + x) * 4
        return RGB(r: Int(bytes[offset]), g: Int(bytes[offset + 1]), b: Int(bytes[offset + 2]))
    }
}

private struct CompositionFrame {
    let bytes: [UInt8]

    var cursorPixels: Int {
        stride(from: 0, to: bytes.count, by: 4).filter { bytes[$0] <= 30 && bytes[$0 + 1] <= 30 && bytes[$0 + 2] <= 30 }.count
    }

    init(_ composition: ProjectComposition, at time: CMTime) async throws {
        let generator = AVAssetImageGenerator(asset: composition.asset)
        generator.videoComposition = composition.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: time).image
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        self.bytes = bytes
    }
}

// Most tests here write movies with AVAssetWriter. Run in parallel, 18 tests stalled startWriting for 120 s, then
// crashed on a nil pixel buffer pool (measured 2026-11-28); one at a time, all of them finish in about 5 s.
@Suite(.serialized) struct ProjectExporterTests {
    @Test func overTheBudgetNamesTheBudgetTheLimitAndTheAsk() throws {
        let uhd = PixelSize(width: 3840, height: 2160)
        let error = #expect(throws: RenderError.self) {
            try MemoryBudget(limitMB: 100).check(output: uhd, footprintMB: { 150 })
        }
        #expect(error == .overMemoryBudget(limitMB: 100, usedMB: 150, output: uhd))
        let message = try #require(error?.errorDescription)
        for part in ["render memory budget", "100 MB", "150 MB", "3840x2160", "docs/perf/2026-11-28-render.md"] {
            #expect(message.contains(part), "\(message)")
        }
    }

    @Test func underTheBudgetPasses() throws {
        try MemoryBudget(limitMB: 100).check(output: screenSize, footprintMB: { 100 })
        try MemoryBudget.unlimited.check(output: screenSize)
    }

    @Test func anExportHasBothPartsBackToBackAtTheChosenFrameRate() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }

        try await fixture.render()

        let asset = AVURLAsset(url: fixture.output)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - 4) <= 1 / Double(fps) + 0.001, "\(duration)")
        let videos = try await asset.loadTracks(withMediaType: .video)
        #expect(videos.count == 1)
        let rate = try await #require(videos.first).load(.nominalFrameRate)
        #expect(abs(rate - 30) < 0.01, "\(rate)")
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        #expect(!FileManager.default.fileExists(atPath: fixture.scratch.path))
    }

    @Test func progressGoesFromZeroToOne() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let reported = Mutex<[Double]>([])

        try await fixture.render { value in reported.withLock { $0.append(value) } }

        let values = reported.withLock { $0 }
        #expect(values.first == 0)
        #expect(values.last == 1)
        #expect(values.count > 2)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func aFailedExportLeavesNothingAtTheOutput() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.folder.appending(path: "part-2.screen.mp4"))

        await #expect(throws: RenderError.missingMedia(file: "part-2.screen.mp4")) { try await fixture.render() }

        #expect(fixture.leftNothingBehind)
    }

    @Test func goingOverTheBudgetMidExportLeavesNothingBehind() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }

        let error = await #expect(throws: RenderError.self) { try await fixture.render(budget: MemoryBudget(limitMB: 1)) }

        guard case let .overMemoryBudget(limitMB, usedMB, output) = error else {
            Issue.record("expected overMemoryBudget, got \(String(describing: error))")
            return
        }
        #expect(limitMB == 1)
        #expect(usedMB > 1)
        #expect(output == screenSize)
        #expect(fixture.leftNothingBehind)
    }

    @Test func aCancelledExportLeavesNothingBehind() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let export = Mutex<Task<Void, any Error>?>(nil)
        let (go, letGo) = AsyncStream.makeStream(of: Void.self)

        let task = Task {
            for await _ in go { break }
            try await fixture.render { value in
                if value > 0 { export.withLock { $0?.cancel() } }
            }
        }
        export.withLock { $0 = task }
        letGo.yield()

        await #expect(throws: RenderError.writerFailed("cancelled")) { try await task.value }
        #expect(fixture.leftNothingBehind)
    }

    @Test func aSecondExportReplacesTheFirst() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        try Data("an older render".utf8).write(to: fixture.output)

        try await fixture.render()

        #expect(try await AVURLAsset(url: fixture.output).load(.duration).seconds > 3.9)
    }

    @Test func aFrameFromTheExportShowsTheCursor() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }

        try await fixture.render()

        // (260, 220) global is (160, 120) in the frame; the 8x8 cursor with a (1, 1) hotspot covers x 159..166, y 113..120.
        let frame = try await ExportedFrame(fixture.output, at: 1)
        let screen = try await fixture.screenPixel()
        #expect(frame.width == 320 && frame.height == 240)
        #expect(frame.at(162, 116).isCursorBlack, "\(frame.at(162, 116))")
        #expect(frame.at(162, 140).matches(screen), "\(frame.at(162, 140)) vs \(screen)")

        let secondPart = try await ExportedFrame(fixture.output, at: 3)
        #expect(secondPart.at(162, 116).isCursorBlack, "\(secondPart.at(162, 116))")
    }

    @Test func theCameraStartsWhereItsPartSaysItDid() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }

        try await fixture.render()

        // The bubble covers x 20..99, y 20..99 in the frame. The camera started 0.5 s into part 1 and part 2 has none.
        let screen = try await fixture.screenPixel()
        let before = try await ExportedFrame(fixture.output, at: 0.25)
        #expect(before.at(60, 60).matches(screen), "\(before.at(60, 60)) vs \(screen)")
        let during = try await ExportedFrame(fixture.output, at: 1)
        #expect(during.at(60, 60).isCameraRed, "\(during.at(60, 60))")
        let partWithoutCamera = try await ExportedFrame(fixture.output, at: 3)
        #expect(partWithoutCamera.at(60, 60).matches(screen), "\(partWithoutCamera.at(60, 60)) vs \(screen)")
    }

    @Test func aCameraThatStartedBeforeItsPartShowsWhereItWasAtThePartsStart() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.folder.appending(path: "part-1.camera.mov"))
        try await writeCamera(to: fixture.folder.appending(path: "part-1.camera.mov")) { frame in
            frame < Int(fps) / 2 ? RGB(r: 0, g: 0, b: 255) : RGB(r: 255, g: 0, b: 0)
        }
        fixture.project.parts[0].cameraStartHostTime = partStarts[0] - 0.5

        try await fixture.render()

        for seconds in [0.0, 0.25] {
            let frame = try await ExportedFrame(fixture.output, at: seconds)
            #expect(frame.at(60, 60).isCameraRed, "\(seconds) s: \(frame.at(60, 60))")
        }
    }

    @Test func aMissingCursorImageFailsNamingIt() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.folder.appending(path: "cursors/arrow.png"))

        await #expect(throws: RenderError.missingMedia(file: "cursors/arrow.png")) { try await fixture.render() }
        #expect(fixture.leftNothingBehind)
    }

    @Test func aMissingCameraClipFailsNamingIt() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.folder.appending(path: "part-1.camera.mov"))

        await #expect(throws: RenderError.missingMedia(file: "part-1.camera.mov")) { try await fixture.render() }
    }

    @Test func anUnreadableClickColorFails() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.overlays.clickColorHex = "#+F0000"

        let error = await #expect(throws: RenderError.self) { try await fixture.render() }
        #expect(error?.errorDescription?.contains("#+F0000") == true)
    }

    @Test func anExportedTrimLastsAsLongAsTheTrim() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.trim = 1...3

        try await fixture.render()

        let duration = try await AVURLAsset(url: fixture.output).load(.duration).seconds
        #expect(abs(duration - 2) <= 1 / Double(fps) + 0.001, "\(duration)")
    }

    @Test func aTrimAcrossAPartBoundaryExportsBothSides() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        let secondScreen = fixture.folder.appending(path: "part-2.screen.mp4")
        try FileManager.default.removeItem(at: secondScreen)
        try await writeScreen(to: secondScreen, gray: 64)
        fixture.project.trim = 1.5...2.5

        try await fixture.render()

        let duration = try await AVURLAsset(url: fixture.output).load(.duration).seconds
        #expect(abs(duration - 1) <= 1 / Double(fps) + 0.001, "\(duration)")
        let firstGray = try await ExportedFrame(fixture.folder.appending(path: "part-1.screen.mp4"), at: 1).at(250, 200)
        let secondGray = try await ExportedFrame(secondScreen, at: 1).at(250, 200)
        let early = try await ExportedFrame(fixture.output, at: 0.25)
        #expect(early.at(250, 200).matches(firstGray), "0.25 s is 1.75 s into part 1: \(early.at(250, 200)) vs \(firstGray)")
        #expect(early.at(60, 60).isCameraRed, "part 1's camera runs from 0.5 s, so 1.75 s shows it: \(early.at(60, 60))")
        let late = try await ExportedFrame(fixture.output, at: 0.75)
        #expect(late.at(250, 200).matches(secondGray), "0.75 s is 0.25 s into part 2: \(late.at(250, 200)) vs \(secondGray)")
    }

    @Test func aPreviewSizeFitsTheOutputInsideIt() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.parts[0].screen = "part-1.screen.mov"
        try await writeMovie(
            to: fixture.folder.appending(path: fixture.project.parts[0].screen), type: .mov,
            size: PixelSize(width: 6016, height: 3384), codec: .jpeg, frames: 1,
            color: { _ in RGB(r: 128, g: 128, b: 128) }, withTone: false
        )

        let composition = try await ProjectComposition.make(
            project: fixture.project, folder: fixture.folder, previewSize: PixelSize(width: 1200, height: 800)
        )

        let why = "6016x3384 caps to 3840x2160, which is 1200x675 at 1200 wide, rounded down to even"
        let fullSize = try await ProjectComposition.outputSize(project: fixture.project, folder: fixture.folder)
        #expect(fullSize == PixelSize(width: 3840, height: 2160), "6016x3384 caps to 3840x2160: \(fullSize)")
        #expect(composition.outputSize == PixelSize(width: 1200, height: 674), "\(why): \(composition.outputSize)")
        #expect(composition.videoComposition.renderSize == CGSize(width: 1200, height: 674), "\(why)")
    }

    @Test func theEventLogFollowsTheTrim() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        let secondEvents = fixture.folder.appending(path: "part-2.events.jsonl")
        try FileManager.default.removeItem(at: secondEvents)
        try writeEvents([
            .pointer(t: partStarts[1], x: 260, y: 220),
            .cursor(t: partStarts[1], image: "arrow.png", hotspotX: 1, hotspotY: 1),
            .bubble(t: partStarts[1], frame: bubble),
            .click(t: partStarts[1], x: 360, y: 300),
        ], to: secondEvents)
        let secondScreen = fixture.folder.appending(path: "part-2.screen.mp4")
        try FileManager.default.removeItem(at: secondScreen)
        try await writeScreen(to: secondScreen, gray: 64)
        fixture.project.trim = 1...3

        try await fixture.render()

        let frame = try await ExportedFrame(fixture.output, at: 1)
        let ring = frame.at(260, 200)
        #expect(ring.r > ring.g + 15, "the click 2.0 s into the recording at (360, 300) global rings 1.0 s into the trim at (260, 200): \(ring)")
        let secondGray = try await ExportedFrame(secondScreen, at: 1).at(250, 200)
        #expect(frame.at(250, 200).matches(secondGray), "the ring draws over part 2's screen: \(frame.at(250, 200)) vs \(secondGray)")
    }

    @Test func aTrimEdgeBetweenFramesKeepsInstructionsOnTheTimeline() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.trim = 1.017...2.5

        let composition = try await ProjectComposition.make(project: fixture.project, folder: fixture.folder)

        let ranges = composition.videoComposition.instructions.map(\.timeRange)
        let segments = composition.timeline.segments
        #expect(ranges.count == segments.count)
        var start = 0.0
        for (range, segment) in zip(ranges, segments) {
            #expect(abs(range.start.seconds - start) < 1e-6, "\(range.start.seconds) vs \(start)")
            #expect(abs(range.duration.seconds - segment.duration) < 1e-6, "\(range.duration.seconds) vs \(segment.duration)")
            start += segment.duration
        }
    }

    @Test(arguments: [PixelSize(width: 1, height: 800), PixelSize(width: 2, height: 1000)])
    func aPreviewTooSmallToHoldAPixelFailsNamingIt(preview: PixelSize) async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }

        let error = await #expect(throws: RenderError.self) {
            try await ProjectComposition.make(project: fixture.project, folder: fixture.folder, previewSize: preview)
        }

        #expect(error == .previewTooSmall(preview: preview, output: screenSize))
        let message = try #require(error?.errorDescription)
        #expect(message.contains("\(preview.width)x\(preview.height)") && message.contains("320x240"), "\(message)")
    }

    @Test func exportAndPreviewAgreeAcrossAPauseAndATrim() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.trim = 0.5...4
        fixture.project.zooms = [ZoomSegment(id: UUID(), start: 1, end: 3.5, level: 2, spot: CGPoint(x: 0.75, y: 0.75), follow: .lockedThenPans)]

        let export = try await ProjectComposition.make(project: fixture.project, folder: fixture.folder)
        let preview = try await ProjectComposition.makeUntrimmed(project: fixture.project, folder: fixture.folder, previewSize: nil)
        let exported = try await CompositionFrame(export, at: CMTime(value: 57, timescale: 30))
        let previewed = try await CompositionFrame(preview, at: CMTime(value: 72, timescale: 30))

        #expect(exported.cursorPixels > 2 * 64, "2.4 s is held at 2x, so the 8x8 cursor covers 4x the pixels: \(exported.cursorPixels)")
        #expect(exported.cursorPixels == previewed.cursorPixels)
        #expect(exported.bytes == previewed.bytes, "1.9 s into the trimmed export is 2.4 s into the recording, 0.4 s into part 2")
    }

    @Test func exportMatchesPreviewWithStyledCursor() async throws {
        let moves: [CaptureEvent] = [
            .pointer(t: 1000.5, x: 260, y: 220),
            .pointer(t: 1000.7, x: 330, y: 260),
            .click(t: 1001, x: 330, y: 260),
            .pointer(t: 1001.3, x: 200, y: 180),
        ]
        var fixture = try await Fixture.make(extraEvents: [moves, []])
        defer { fixture.remove() }
        fixture.project.cursor = CursorStyle(visible: true, size: 2, smoothing: 1, hidesWhenIdle: true, clickEffect: .shrink)

        let export = try await ProjectComposition.make(project: fixture.project, folder: fixture.folder)
        let preview = try await ProjectComposition.makeUntrimmed(project: fixture.project, folder: fixture.folder, previewSize: nil, includeCameraWhenHidden: true)
        #expect(preview.renderer.cursor == fixture.project.cursor)
        for frame in [21, 31, 40] {
            let exported = try await CompositionFrame(export, at: CMTime(value: CMTimeValue(frame), timescale: 30))
            let previewed = try await CompositionFrame(preview, at: CMTime(value: CMTimeValue(frame), timescale: 30))
            #expect(exported.cursorPixels > 64, "size 2 draws the 8x8 cursor bigger: \(exported.cursorPixels)")
            #expect(exported.bytes == previewed.bytes, "frame \(frame)")
        }
    }

    @Test func theEditorCompositionKeepsTheCameraWhenHidden() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.overlays.camera = false

        let export = try await ProjectComposition.make(project: fixture.project, folder: fixture.folder)
        let editor = try await ProjectComposition.makeUntrimmed(project: fixture.project, folder: fixture.folder, previewSize: nil, includeCameraWhenHidden: true)

        #expect(try await export.asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try await editor.asset.loadTracks(withMediaType: .video).count == 2)
        #expect(!editor.renderer.camera.show)
    }

    @Test func exportAndPreviewAgreeOnAPlacedCamera() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.camera = CameraLayout(placement: CameraPlacement(center: CGPoint(x: 0.7, y: 0.6), height: 0.3), shape: .roundedRectangle, border: true)

        let export = try await ProjectComposition.make(project: fixture.project, folder: fixture.folder)
        let preview = try await ProjectComposition.makeUntrimmed(project: fixture.project, folder: fixture.folder, previewSize: nil, includeCameraWhenHidden: true)
        let exported = try await CompositionFrame(export, at: CMTime(value: 30, timescale: 30))
        let previewed = try await CompositionFrame(preview, at: CMTime(value: 30, timescale: 30))

        #expect(exported.bytes == previewed.bytes)
        #expect(export.renderer.camera.layout?.placement != nil)
    }

    @Test func anUntrimmedCompositionCoversTheWholeRecording() async throws {
        var fixture = try await Fixture.make()
        defer { fixture.remove() }
        fixture.project.trim = 1...3

        let composition = try await ProjectComposition.makeUntrimmed(project: fixture.project, folder: fixture.folder, previewSize: nil)

        #expect(abs(composition.timeline.duration - 4) < 1e-6, "\(composition.timeline.duration)")
        #expect(abs(composition.timeline.untrimmedDuration - 4) < 1e-6, "\(composition.timeline.untrimmedDuration)")
        #expect(abs(composition.asset.duration.seconds - 4) < 1e-6, "\(composition.asset.duration.seconds)")
        #expect(composition.outputSize == screenSize)
    }
}
