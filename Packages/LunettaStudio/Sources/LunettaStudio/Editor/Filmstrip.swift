import AVFoundation
import os

enum FilmstripLayout {
    static func times(duration: Double, trackWidth: CGFloat, laneHeight: CGFloat, aspect: CGFloat) -> [Double] {
        guard duration > 0, trackWidth > 0, laneHeight > 0, aspect > 0 else { return [] }
        let count = max(1, Int((trackWidth / (laneHeight * aspect)).rounded(.up)))
        let slice = duration / Double(count)
        return (0..<count).map { (Double($0) + 0.5) * slice }
    }
}

@MainActor
final class Filmstrip {
    private nonisolated static let log = Logger(subsystem: "com.joaopcm.lunetta", category: "filmstrip")

    private let asset: AVAsset
    private let videoComposition: AVVideoComposition
    private var generator: AVAssetImageGenerator?
    private var generation = 0
    private var frames: [CGImage?] = []
    private var remaining = 0
    private var deliver: @MainActor ([CGImage]) -> Void = { _ in }

    init(asset: AVAsset, videoComposition: AVVideoComposition) {
        self.asset = asset
        self.videoComposition = videoComposition
    }

    func refresh(times: [Double], maximumSize: CGSize, deliver: @escaping @MainActor ([CGImage]) -> Void) {
        cancel()
        guard !times.isEmpty else { return deliver([]) }
        let current = generation
        frames = Array(repeating: nil, count: times.count)
        remaining = times.count
        self.deliver = deliver

        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = videoComposition
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maximumSize
        self.generator = generator
        let requested = times.map { NSValue(time: CMTime(seconds: $0, preferredTimescale: ProjectComposition.nanoseconds)) }
        generator.generateCGImagesAsynchronously(forTimes: requested) { [weak self] requestedTime, image, _, result, error in
            let index = times.firstIndex { abs($0 - requestedTime.seconds) < 1e-6 }
            let failure = result == .failed ? error?.localizedDescription ?? "unknown error" : nil
            Task { @MainActor in
                self?.received(image, at: index, of: current, failure: failure, requested: requestedTime.seconds)
            }
        }
    }

    func cancel() {
        generation += 1
        generator?.cancelAllCGImageGeneration()
        generator = nil
    }

    private func received(_ image: CGImage?, at index: Int?, of generation: Int, failure: String?, requested: Double) {
        guard generation == self.generation, let index else { return }
        if let failure {
            Self.log.error("No filmstrip frame at \(requested, privacy: .public) s: \(failure, privacy: .public)")
        }
        frames[index] = image
        remaining -= 1
        if remaining == 0 { deliver(frames.compactMap { $0 }) }
    }
}
