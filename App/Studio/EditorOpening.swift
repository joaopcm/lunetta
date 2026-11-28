import AVFoundation
import Foundation
import LunettaCore

enum EditorOpeningError: LocalizedError, Equatable {
    case noVideo(file: String)

    var errorDescription: String? {
        switch self {
        case let .noVideo(file): "\(file) has no video track, so Lunetta can't open it in the editor."
        }
    }
}

@MainActor
enum EditorOpening {
    static func project(for file: URL, store: ProjectStore, settings: LunettaSettings, now: Date) async throws -> RecordingProject {
        if let id = ProjectLink.read(file), var project = try? store.load(id) {
            if project.output.file.standardizedFileURL != file.standardizedFileURL {
                project.output.file = file
                try store.save(project)
            }
            return project
        }
        return try await importing(file, into: store, settings: settings, now: now)
    }

    private static func importing(_ file: URL, into store: ProjectStore, settings: LunettaSettings, now: Date) async throws -> RecordingProject {
        let part = ProjectPart(screen: "screen-0.mp4", camera: nil, events: "events-0.jsonl", screenStartHostTime: 0, cameraStartHostTime: nil)
        let project = RecordingProject(
            id: UUID(),
            createdAt: now,
            mode: .area,
            region: try await pixelBounds(of: file),
            windowID: nil,
            parts: [part],
            overlays: ProjectOverlays(clicks: false, keys: false, camera: false, clickColorHex: RawCapture.accentColorHex(), cameraMirrored: false),
            output: ProjectOutput(file: file, codec: settings.recordingCodec, frameRate: settings.recordingFrameRate, capsToUHD: settings.capsRenderToUHD),
            renderedAt: now,
            origin: .imported
        )
        let folder = try store.create(project)
        do {
            try FileManager.default.copyItem(at: file, to: folder.appending(path: part.screen))
            try Data().write(to: folder.appending(path: part.events))
            try ProjectLink.write(project.id, to: file)
        } catch {
            try? store.delete(project.id)
            throw error
        }
        return project
    }

    private static func pixelBounds(of file: URL) async throws -> CGRect {
        guard let track = try await AVURLAsset(url: file).loadTracks(withMediaType: .video).first else {
            throw EditorOpeningError.noVideo(file: file.lastPathComponent)
        }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        return CGRect(origin: .zero, size: CGRect(origin: .zero, size: size).applying(transform).size)
    }
}
