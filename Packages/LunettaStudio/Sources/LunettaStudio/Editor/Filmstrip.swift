import AVFoundation
import os

enum FilmstripLayout {
    static func slots(duration: Double, trackWidth: CGFloat, slotWidth: CGFloat) -> [ClosedRange<Double>] {
        guard duration > 0, trackWidth > 0, slotWidth > 0 else { return [] }
        let count = max(1, Int((trackWidth / slotWidth).rounded(.up)))
        let slotDuration = duration * Double(slotWidth / trackWidth)
        return (0..<count).map { Double($0) * slotDuration...min(Double($0 + 1) * slotDuration, duration) }
    }
}

@MainActor
final class Filmstrip {
    private nonisolated static let log = Logger(subsystem: "com.joaopcm.lunetta", category: "filmstrip")

    // Fewest within 10% of the fastest of 1-8 generators on a 5112x2466 60 fps recording, M4 Pro: 27 frames 1.44 s, 45 frames 2.02 s.
    static let parallelism = 4

    private let asset: AVAsset
    private let parallelism: Int
    private(set) var generators: [AVAssetImageGenerator] = []
    private var generation = 0
    private var cache: [(time: Double, image: CGImage)] = []
    private var cachedSize: CGSize = .zero
    private var images: [CGImage?] = []
    private(set) var pending = 0
    private var deliver: @MainActor ([CGImage?]) -> Void = { _ in }

    var isGenerating: Bool { pending > 0 }

    init(asset: AVAsset, parallelism: Int = Filmstrip.parallelism) {
        self.asset = asset
        self.parallelism = parallelism
    }

    func refresh(slots: [ClosedRange<Double>], maximumSize: CGSize, deliver: @escaping @MainActor ([CGImage?]) -> Void) {
        cancel()
        if maximumSize != cachedSize {
            cache = []
            cachedSize = maximumSize
        }
        self.deliver = deliver
        let own = slots.map { slot in cache.first { slot.contains($0.time) } }
        images = zip(slots, own).map { slot, own in own?.image ?? nearestCached(to: Self.middle(of: slot)) }
        cache.removeAll { entry in !images.contains { $0 === entry.image } }
        deliver(images)

        let missing = slots.indices.filter { own[$0] == nil }
        guard let first = slots.first, !missing.isEmpty else { return }
        let current = generation
        pending = missing.count
        let tolerance = Self.time((first.upperBound - first.lowerBound) / 2)
        generators = (0..<min(parallelism, missing.count)).map { _ in
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = maximumSize
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            return generator
        }
        for (order, index) in missing.enumerated() {
            let requested = Self.middle(of: slots[index])
            generators[order % generators.count].generateCGImagesAsynchronously(forTimes: [NSValue(time: Self.time(requested))]) { [weak self] _, image, actual, result, error in
                let failure = result == .succeeded ? nil : error?.localizedDescription ?? "no image"
                Task { @MainActor in
                    self?.received(image, at: index, actual: actual.seconds, of: current, failure: failure, requested: requested)
                }
            }
        }
    }

    func cancel() {
        generation += 1
        pending = 0
        for generator in generators { generator.cancelAllCGImageGeneration() }
        generators = []
    }

    private func received(_ image: CGImage?, at index: Int, actual: Double, of generation: Int, failure: String?, requested: Double) {
        guard generation == self.generation else { return }
        if let image, failure == nil {
            images[index] = image
            cache.append((actual, image))
        } else {
            images[index] = nil
            Self.log.error("No filmstrip frame at \(requested, privacy: .public) s: \(failure ?? "no image", privacy: .public)")
        }
        pending -= 1
        if pending == 0 { generators = [] }
        deliver(images)
    }

    private func nearestCached(to time: Double) -> CGImage? {
        cache.min { abs($0.time - time) < abs($1.time - time) }?.image
    }

    private static func middle(of slot: ClosedRange<Double>) -> Double {
        (slot.lowerBound + slot.upperBound) / 2
    }

    private static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: ProjectComposition.nanoseconds)
    }
}
