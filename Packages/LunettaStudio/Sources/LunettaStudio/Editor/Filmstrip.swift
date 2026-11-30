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

    func refresh(
        slots: [ClosedRange<Double>], maximumSize: CGSize, generatingMissing: Bool = true, deliver: @escaping @MainActor ([CGImage?]) -> Void
    ) {
        cancel()
        if maximumSize != cachedSize {
            cache = []
            cachedSize = maximumSize
        }
        self.deliver = deliver
        var unclaimed = cache
        let own = slots.indices.map { index in
            unclaimed.firstIndex { Self.span(index, of: slots, holds: $0.time) }.map { unclaimed.remove(at: $0).image }
        }
        images = slots.indices.map { own[$0] ?? nearestCached(to: Self.middle(of: slots[$0])) }
        deliver(images)
        guard generatingMissing else { return }

        cache.removeAll { entry in !images.contains { $0 === entry.image } }
        let missing = slots.indices.filter { own[$0] == nil }
        guard !missing.isEmpty else { return }
        let current = generation
        pending = missing.count
        for (tolerance, group) in Dictionary(grouping: missing, by: { Self.tolerance(of: slots[$0]) }) {
            let lanes = (0..<min(parallelism, group.count)).map { _ in
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = maximumSize
                generator.requestedTimeToleranceBefore = tolerance
                generator.requestedTimeToleranceAfter = tolerance
                return generator
            }
            generators += lanes
            for (order, index) in group.enumerated() {
                let requested = Self.middle(of: slots[index])
                lanes[order % lanes.count].generateCGImagesAsynchronously(forTimes: [NSValue(time: Self.time(requested))]) { [weak self] _, image, actual, result, error in
                    let failure = result == .succeeded ? nil : error?.localizedDescription ?? "no image"
                    Task { @MainActor in
                        self?.received(image, at: index, actual: actual.seconds, of: current, failure: failure, requested: requested)
                    }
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

    private static func span(_ index: Int, of slots: [ClosedRange<Double>], holds time: Double) -> Bool {
        let slot = slots[index]
        let isLast = index == slots.count - 1
        return slot.lowerBound <= time && (time < slot.upperBound || isLast && time == slot.upperBound)
    }

    private static func tolerance(of slot: ClosedRange<Double>) -> CMTime {
        let halfWidth = (slot.upperBound - slot.lowerBound) / 2
        return CMTime(value: CMTimeValue((halfWidth * Double(ProjectComposition.nanoseconds)).rounded()), timescale: ProjectComposition.nanoseconds)
    }

    private static func middle(of slot: ClosedRange<Double>) -> Double {
        (slot.lowerBound + slot.upperBound) / 2
    }

    private static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: ProjectComposition.nanoseconds)
    }
}
