import AVFoundation
import CoreGraphics
import Testing
@testable import LunettaStudio

@Suite struct FilmstripLayoutTests {
    @Test func slotsAreAsWideAsAThumbnailAndCoverTheRecording() {
        let slots = FilmstripLayout.slots(duration: 5, trackWidth: 320, slotWidth: 64)
        #expect(slots == [0...1, 1...2, 2...3, 3...4, 4...5])
    }

    @Test func theLastSlotIsCutWhereTheRecordingEnds() {
        let slots = FilmstripLayout.slots(duration: 5, trackWidth: 300, slotWidth: 64)
        #expect(slots.count == 5, "300 / 64 = 4.7, rounded up")
        #expect(abs(slots[1].lowerBound - 5 * 64.0 / 300) < 1e-9)
        #expect(slots[4].upperBound == 5)
    }

    @Test func aTrackNarrowerThanOneThumbnailStillGetsOneSlot() {
        #expect(FilmstripLayout.slots(duration: 0.5, trackWidth: 40, slotWidth: 64) == [0...0.5])
    }

    @Test func nothingToShowAsksForNothing() {
        #expect(FilmstripLayout.slots(duration: 0, trackWidth: 300, slotWidth: 64).isEmpty)
        #expect(FilmstripLayout.slots(duration: 4, trackWidth: 0, slotWidth: 64).isEmpty)
        #expect(FilmstripLayout.slots(duration: 4, trackWidth: 300, slotWidth: 0).isEmpty)
    }
}

// Each test writes a synthetic project with AVAssetWriter, which stalls when many run at once (see ProjectExporterTests).
@MainActor @Suite(.serialized) struct FilmstripTests {
    private static let size = CGSize(width: 80, height: 60)

    private static let eighths = (0..<8).map { Double($0) * 0.5...Double($0 + 1) * 0.5 }

    private func filmstrip(_ fixture: Fixture, parallelism: Int = Filmstrip.parallelism) async throws -> Filmstrip {
        let composition = try await ProjectComposition.makeUntrimmed(project: fixture.project, folder: fixture.folder, previewSize: nil)
        return Filmstrip(asset: composition.screenOnly, parallelism: parallelism)
    }

    private func settle(_ filmstrip: Filmstrip) async throws {
        while filmstrip.isGenerating { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(300))
    }

    private func generate(_ filmstrip: Filmstrip, _ slots: [ClosedRange<Double>]) async throws -> [[CGImage?]] {
        var delivered: [[CGImage?]] = []
        filmstrip.refresh(slots: slots, maximumSize: Self.size) { delivered.append($0) }
        let deadline = ContinuousClock.now + .seconds(10)
        while filmstrip.isGenerating, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!filmstrip.isGenerating, "a generation finishing far past 10 s is stuck")
        return delivered
    }

    private func gray(at image: CGImage) -> (r: Int, g: Int, b: Int) {
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
        }
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    @Test func thumbnailsShowTheScreenOfEachPartNotTheCamera() async throws {
        let fixture = try await Fixture.make(screenGrays: [200, 60])
        defer { fixture.remove() }

        let strip = try await generate(try await filmstrip(fixture), [0.9...1.1, 2.9...3.1])

        let images = try #require(strip.last)
        let first = gray(at: try #require(images[0]))
        let second = gray(at: try #require(images[1]))
        #expect(abs(first.r - 200) <= 15 && abs(first.g - 200) <= 15 && abs(first.b - 200) <= 15, "part 1, where the camera is on: \(first)")
        #expect(abs(second.r - 60) <= 15 && abs(second.g - 60) <= 15 && abs(second.b - 60) <= 15, "part 2: \(second)")
    }

    @Test func eachThumbnailAppearsAsSoonAsItIsReady() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }

        let strip = try await generate(try await filmstrip(fixture), [0...1, 1...2, 2...3, 3...4])

        #expect(strip.map { $0.compactMap { $0 }.count } == [0, 1, 2, 3, 4])
    }

    @Test func thumbnailsThatCannotBeMadeLeaveTheirSlotsEmptyInPlace() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let broken = fixture.folder.appending(path: "broken.mp4")
        try Data(repeating: 7, count: 4096).write(to: broken)

        let strip = try await generate(Filmstrip(asset: AVURLAsset(url: broken)), [0...1, 1...2, 2...3])

        let images = try #require(strip.last)
        #expect(images.count == 3, "slots stay where the handles and playhead expect them")
        #expect(images.allSatisfy { $0 == nil })
    }

    @Test func aResizeFillsEverySlotAtOnceFromWhatIsCachedAndOnlyAsksForTheRest() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let filmstrip = try await filmstrip(fixture)
        let quarters: [ClosedRange<Double>] = [0...1, 1...2, 2...3, 3...4]
        _ = try await generate(filmstrip, quarters)

        var delivered: [[CGImage?]] = []
        filmstrip.refresh(slots: quarters, maximumSize: Self.size) { delivered.append($0) }
        #expect(!filmstrip.isGenerating, "every slot already has a frame")
        #expect(delivered.map { $0.allSatisfy { $0 != nil } } == [true])

        filmstrip.refresh(slots: Self.eighths, maximumSize: Self.size) { delivered.append($0) }
        #expect(delivered.last?.count == 8)
        #expect(delivered.last?.allSatisfy { $0 != nil } == true, "the nearest cached frame stands in until its own arrives")
        #expect(filmstrip.pending == 4, "the four eighths holding a quarter's frame aren't asked for again")
        filmstrip.cancel()
    }

    @Test func aFrameOnTheEdgeBetweenTwoSlotsFillsOnlyOne() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let filmstrip = try await filmstrip(fixture)
        _ = try await generate(filmstrip, [0...1, 1...2, 2...3, 3...4])

        let strip = try await generate(filmstrip, Self.eighths)

        let images = try #require(strip.last).compactMap { $0 }
        #expect(images.count == 8)
        #expect(Set(images.map(ObjectIdentifier.init)).count == 8, "every eighth shows its own frame")
    }

    @Test func aShortLastSlotIsAskedForWithinItsOwnSpan() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let filmstrip = try await filmstrip(fixture)

        filmstrip.refresh(slots: [0...1.3, 1.3...2.6, 2.6...3.9, 3.9...4], maximumSize: Self.size) { _ in }

        let tolerances = filmstrip.generators.map { $0.requestedTimeToleranceBefore.seconds }.sorted()
        #expect(tolerances == [0.05, 0.65, 0.65, 0.65], "each slot's tolerance is half its own width")
        #expect(filmstrip.generators.allSatisfy { $0.requestedTimeToleranceAfter == $0.requestedTimeToleranceBefore })
        filmstrip.cancel()
    }

    @Test func fillingFromTheCacheAsksForNothingAndForgetsNothing() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let filmstrip = try await filmstrip(fixture)
        _ = try await generate(filmstrip, Self.eighths)

        var delivered: [[CGImage?]] = []
        filmstrip.refresh(slots: [0...1, 1...2, 2...3, 3...4], maximumSize: Self.size, generatingMissing: false) { delivered.append($0) }
        #expect(!filmstrip.isGenerating)
        #expect(delivered.count == 1)
        #expect(delivered.last?.count == 4)
        #expect(delivered.last?.allSatisfy { $0 != nil } == true)

        filmstrip.refresh(slots: Self.eighths, maximumSize: Self.size) { _ in }
        #expect(!filmstrip.isGenerating, "frames the narrower strip didn't show are still cached for the wider one")
    }

    @Test func aStaleStripNeverReplacesANewerOne() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let filmstrip = try await filmstrip(fixture)
        var stale: [Int] = []
        var current: [Int] = []

        filmstrip.refresh(slots: [0...1, 1...2, 2...3, 3...4], maximumSize: Self.size) { stale.append($0.count) }
        filmstrip.refresh(slots: [1.5...2.5], maximumSize: Self.size) { current.append($0.count) }
        try await settle(filmstrip)

        #expect(stale == [4], "only the immediate fill, before the newer refresh")
        #expect(current == [1, 1])
    }

    @Test func parallelGeneratorsFillEverySlotExactlyOnce() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let filmstrip = try await filmstrip(fixture, parallelism: 3)
        var delivered: [[CGImage?]] = []

        filmstrip.refresh(slots: Self.eighths, maximumSize: Self.size) { delivered.append($0) }
        #expect(filmstrip.generators.count == 3)
        try await settle(filmstrip)

        let filled = zip(delivered, delivered.dropFirst()).map { before, after in
            after.indices.filter { before[$0] !== after[$0] }
        }
        #expect(filled.allSatisfy { $0.count == 1 }, "each delivery fills one slot: \(filled)")
        #expect(filled.flatMap { $0 }.sorted() == Array(0..<8))
        #expect(delivered.last?.allSatisfy { $0 != nil } == true)
        #expect(filmstrip.generators.isEmpty)
    }

    @Test func aNewerStripCancelsEveryGeneratorOfTheOlderOne() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let filmstrip = try await filmstrip(fixture, parallelism: 3)
        var stale: [Int] = []
        var current: [Int] = []

        filmstrip.refresh(slots: Self.eighths, maximumSize: Self.size) { stale.append($0.count) }
        let older = filmstrip.generators
        filmstrip.refresh(slots: [1.5...2.5], maximumSize: Self.size) { current.append($0.count) }
        #expect(older.count == 3)
        #expect(!filmstrip.generators.contains { newer in older.contains { $0 === newer } })
        try await settle(filmstrip)

        #expect(stale == [8], "only the immediate fill, before the newer refresh")
        #expect(current == [1, 1])
    }

    @Test func cancellingStopsEveryGenerator() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.remove() }
        let filmstrip = try await filmstrip(fixture, parallelism: 3)
        var deliveries = 0

        filmstrip.refresh(slots: Self.eighths, maximumSize: Self.size) { _ in deliveries += 1 }
        #expect(filmstrip.generators.count == 3)
        filmstrip.cancel()
        #expect(filmstrip.generators.isEmpty)
        #expect(!filmstrip.isGenerating)
        try await settle(filmstrip)

        #expect(deliveries == 1, "only the immediate fill")
    }
}
