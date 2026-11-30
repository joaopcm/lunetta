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

    private let asset: AVAsset
    private var generator: AVAssetImageGenerator?
    private var generation = 0
    private var cache: [(time: Double, image: CGImage)] = []
    private var cachedSize: CGSize = .zero
    private var images: [CGImage?] = []
    private(set) var pending = 0
    private var deliver: @MainActor ([CGImage?]) -> Void = { _ in }

    var isGenerating: Bool { pending > 0 }

    init(asset: AVAsset) {
        self.asset = asset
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
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maximumSize
        let tolerance = Self.time((first.upperBound - first.lowerBound) / 2)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        self.generator = generator
        for index in missing {
            let requested = Self.middle(of: slots[index])
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: Self.time(requested))]) { [weak self] _, image, actual, result, error in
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
        generator?.cancelAllCGImageGeneration()
        generator = nil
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
        if pending == 0 { generator = nil }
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
