import AVFoundation
import LunettaCore

public struct ProjectComposition {
    static let nanoseconds: CMTimeScale = 1_000_000_000

    public let asset: AVComposition
    public let screenOnly: AVComposition
    public let videoComposition: AVVideoComposition
    public let audioMix: AVAudioMix?
    public let outputSize: PixelSize
    public let fullOutputSize: PixelSize
    public let pixelsPerPoint: Double
    public let timeline: ProjectTimeline
    public let renderer: StudioFrameRenderer
    public let losslessHeadroom: Double

    /// Checks every file and value the renderer would otherwise quietly draw without, so a broken project fails here,
    /// naming what's wrong, instead of rendering without its cursor or camera.
    public static func make(
        project: RecordingProject, folder: URL, previewSize: PixelSize? = nil, includeCameraWhenHidden: Bool = false
    ) async throws(RenderError) -> ProjectComposition {
        do {
            return try await build(project: project, folder: folder, previewSize: previewSize, includeCameraWhenHidden: includeCameraWhenHidden)
        } catch let error as RenderError {
            throw error
        } catch {
            throw .readerFailed(error.localizedDescription)
        }
    }

    public static func makeUntrimmed(
        project: RecordingProject, folder: URL, previewSize: PixelSize?, includeCameraWhenHidden: Bool = false
    ) async throws(RenderError) -> ProjectComposition {
        var whole = project
        whole.trim = nil
        return try await make(project: whole, folder: folder, previewSize: previewSize, includeCameraWhenHidden: includeCameraWhenHidden)
    }

    public static func outputSize(project: RecordingProject, folder: URL) async throws(RenderError) -> PixelSize {
        guard let first = project.parts.first else { throw .readerFailed("the project has no recorded parts") }
        do {
            return outputSize(of: try await Media.load(first.screen, in: folder), for: project)
        } catch let error as RenderError {
            throw error
        } catch {
            throw .readerFailed(error.localizedDescription)
        }
    }

    private static func outputSize(of firstScreen: Media, for project: RecordingProject) -> PixelSize {
        RenderSize.output(for: firstScreen.pixelSize, capsToUHD: project.output.capsToUHD)
    }

    public static func pixelsPerPoint(of project: RecordingProject, output: PixelSize) -> Double {
        project.region.width > 0 ? Double(output.width) / Double(project.region.width) : 1
    }

    private static func build(project: RecordingProject, folder: URL, previewSize: PixelSize?, includeCameraWhenHidden: Bool) async throws -> ProjectComposition {
        guard SRGBColor(hex: project.overlays.clickColorHex) != nil else {
            throw RenderError.readerFailed("the project's click color \"\(project.overlays.clickColorHex)\" isn't a #RRGGBB color")
        }
        var screens: [Media] = []
        for part in project.parts {
            screens.append(try await Media.load(part.screen, in: folder))
        }
        guard let firstScreen = screens.first else { throw RenderError.readerFailed("the project has no recorded parts") }
        let timeline = ProjectTimeline(project: project, partDurations: screens.map(\.videoRange.duration.seconds))

        let composition = AVMutableComposition()
        let screenTrack = try addTrack(.video, to: composition)
        let screenOnly = AVMutableComposition()
        let screenOnlyTrack = try addTrack(.video, to: screenOnly)
        var cameraTrack: AVMutableCompositionTrack?
        var audioTracks: [Int: AVMutableCompositionTrack] = [:]
        var segmentRanges: [(range: CMTimeRange, hasCamera: Bool)] = []
        var segmentStart = CMTime.zero

        for segment in timeline.segments {
            let part = project.parts[segment.part]
            let screen = screens[segment.part]
            let kept = CMTimeRange(
                start: CMTime(seconds: segment.partStart, preferredTimescale: nanoseconds),
                end: CMTime(seconds: segment.partStart + segment.duration, preferredTimescale: nanoseconds)
            ).intersection(CMTimeRange(start: .zero, duration: screen.videoRange.duration))
            guard !kept.isEmpty else { continue }
            let range = CMTimeRange(start: screen.videoRange.start + kept.start, duration: kept.duration)
            try screen.insert(range, of: screen.video, into: screenTrack, at: segmentStart)
            try screen.insert(range, of: screen.video, into: screenOnlyTrack, at: segmentStart)

            for (index, audio) in screen.audio.enumerated() {
                let heard = audio.range.intersection(range)
                guard !heard.isEmpty else { continue }
                let track = try audioTracks[index] ?? addTrack(.audio, to: composition)
                audioTracks[index] = track
                try screen.insert(heard, of: audio.track, into: track, at: segmentStart + (heard.start - range.start))
            }

            var hasCamera = false
            if project.overlays.camera || includeCameraWhenHidden, let file = part.camera, let cameraStart = part.cameraStartHostTime {
                let camera = try await Media.load(file, in: folder)
                let offset = CMTime(seconds: cameraStart - part.screenStartHostTime, preferredTimescale: camera.timeScale)
                let shown = CMTimeRange(start: offset, duration: camera.videoRange.duration).intersection(kept)
                if !shown.isEmpty {
                    let track = try cameraTrack ?? addTrack(.video, to: composition)
                    cameraTrack = track
                    try camera.insert(
                        CMTimeRange(start: camera.videoRange.start + shown.start - offset, duration: shown.duration),
                        of: camera.video,
                        into: track,
                        at: segmentStart + (shown.start - kept.start)
                    )
                    hasCamera = true
                }
            }

            segmentRanges.append((CMTimeRange(start: segmentStart, duration: kept.duration), hasCamera))
            segmentStart = segmentStart + kept.duration
        }

        let logs = try project.parts.map { try events($0.events, in: folder) }
        let cursors = CursorImageLibrary(folder: folder.appending(path: "cursors"))
        let cursorNames = logs.reduce(into: Set<String>()) { $0.formUnion($1.cursorImageNames) }
        for name in cursorNames.sorted() where cursors.image(named: name) == nil {
            throw RenderError.missingMedia(file: "cursors/\(name)")
        }

        let source = firstScreen.pixelSize
        let fullSize = outputSize(of: firstScreen, for: project)
        let output = previewSize.map { RenderSize.fitting(fullSize, inside: $0) } ?? fullSize
        if let previewSize, output.width == 0 || output.height == 0 {
            throw RenderError.previewTooSmall(preview: previewSize, output: fullSize)
        }
        var whole = project
        whole.trim = nil
        let untrimmed = ProjectTimeline(project: whole, partDurations: screens.map(\.videoRange.duration.seconds))
        let pointScale = Self.pixelsPerPoint(of: project, output: fullSize)
        var drawn = project
        drawn.camera = project.camera?.normalized(output: fullSize, pixelsPerPoint: pointScale)
        let renderer = StudioFrameRenderer(project: drawn, logs: logs, cursors: cursors, sourceSize: source, outputSize: output, untrimmed: untrimmed)
        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = StudioCompositor.self
        videoComposition.renderSize = CGSize(width: output.width, height: output.height)
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(project.output.frameRate.rawValue))
        videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        videoComposition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        videoComposition.instructions = segmentRanges.map { segment in
            StudioInstruction(
                timeRange: segment.range,
                screenTrackID: screenTrack.trackID,
                cameraTrackID: segment.hasCamera ? cameraTrack?.trackID : nil,
                renderer: renderer,
                timeline: timeline
            )
        }
        return ProjectComposition(
            asset: composition, screenOnly: screenOnly, videoComposition: videoComposition, audioMix: nil, outputSize: output,
            fullOutputSize: fullSize, pixelsPerPoint: pointScale, timeline: timeline,
            renderer: renderer,
            losslessHeadroom: min(Double(source.width) / Double(fullSize.width), Double(source.height) / Double(fullSize.height))
        )
    }

    private static func addTrack(_ type: AVMediaType, to composition: AVMutableComposition) throws -> AVMutableCompositionTrack {
        guard let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RenderError.readerFailed("AVFoundation couldn't add a \(type.rawValue) track to the composition")
        }
        return track
    }

    private static func events(_ file: String, in folder: URL) throws -> CaptureEventLog {
        let url = folder.appending(path: file)
        guard FileManager.default.fileExists(atPath: url.path) else { throw RenderError.missingMedia(file: file) }
        do {
            return CaptureEventLog.read(jsonLines: try Data(contentsOf: url))
        } catch {
            throw RenderError.readerFailed("\(file): \(error.localizedDescription)")
        }
    }
}

private struct Media {
    let asset: AVURLAsset
    let video: AVAssetTrack
    let videoRange: CMTimeRange
    let size: CGSize
    let timeScale: CMTimeScale
    let audio: [(track: AVAssetTrack, range: CMTimeRange)]

    var pixelSize: PixelSize { PixelSize(width: Int(size.width), height: Int(size.height)) }

    static func load(_ file: String, in folder: URL) async throws -> Media {
        let url = folder.appending(path: file)
        guard FileManager.default.fileExists(atPath: url.path) else { throw RenderError.missingMedia(file: file) }
        let asset = AVURLAsset(url: url)
        do {
            guard let video = try await asset.loadTracks(withMediaType: .video).first else {
                throw RenderError.readerFailed("\(file) has no video track")
            }
            let (videoRange, size, timeScale) = try await video.load(.timeRange, .naturalSize, .naturalTimeScale)
            var audio: [(track: AVAssetTrack, range: CMTimeRange)] = []
            for track in try await asset.loadTracks(withMediaType: .audio) {
                audio.append((track, try await track.load(.timeRange)))
            }
            return Media(asset: asset, video: video, videoRange: videoRange, size: size, timeScale: timeScale, audio: audio)
        } catch let error as RenderError {
            throw error
        } catch {
            throw RenderError.readerFailed("\(file): \(error.localizedDescription)")
        }
    }

    /// An AVAssetTrack holds its asset weakly, and inserting a track whose asset is gone fails. Inserting through the
    /// Media that owns the asset keeps it alive until the composition has what it needs.
    func insert(_ range: CMTimeRange, of track: AVAssetTrack, into composition: AVMutableCompositionTrack, at time: CMTime) throws {
        try withExtendedLifetime(asset) {
            try composition.insertTimeRange(range, of: track, at: time)
        }
    }
}
