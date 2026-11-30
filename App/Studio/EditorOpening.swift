import AVFoundation
import Foundation
import LunettaCore
import UniformTypeIdentifiers

enum EditorOpeningError: LocalizedError, Equatable {
    case noVideo(file: String)
    case unlinkable(file: String, reason: String)
    case moved(file: String)
    case stillRendering(file: String)
    case unlinked(file: String)

    var errorDescription: String? {
        switch self {
        case let .noVideo(file):
            "\(file) has no video track, so Lunetta can't open it in the editor."
        case let .unlinkable(file, reason):
            "Lunetta couldn't link \(file) to a project, so it can't open it in the editor: \(reason). Check that you can write to the file."
        case let .moved(file):
            "\(file) has moved or changed since Lunetta saved it, so Lunetta can't open it in the editor. In Finder, open the moved file with Open With > Lunetta to relink it."
        case let .stillRendering(file):
            "\(file) is still rendering, so Lunetta can't open it in the editor yet. Try again once it's done."
        case let .unlinked(file):
            "\(file) lost the link to its Lunetta project (the \(ProjectLink.attribute) extended attribute), so Lunetta can't open it in the editor. Something removed that attribute from the file, or Lunetta couldn't write it there."
        }
    }
}

@MainActor
enum EditorOpening {
    nonisolated static func opens(_ file: URL) -> Bool {
        UTType(filenameExtension: file.pathExtension)?.conforms(to: .mpeg4Movie) == true
    }

    static func project(for file: URL, store: ProjectStore, settings: LunettaSettings, now: Date) async throws -> RecordingProject {
        guard let id = ProjectLink.read(file) else {
            return try await importing(file, as: UUID(), into: store, settings: settings, now: now)
        }
        guard var project = try linkedProject(id, in: store) else {
            return try await importing(file, as: id, into: store, settings: settings, now: now)
        }
        if isSameFile(project.output.file, file) { return project }
        if ProjectLink.read(project.output.file) == id {
            return try await importing(file, as: UUID(), into: store, settings: settings, now: now)
        }
        project.output.file = file
        try store.save(project)
        return project
    }

    private static func linkedProject(_ id: UUID, in store: ProjectStore) throws -> RecordingProject? {
        guard FileManager.default.fileExists(atPath: store.folder(for: id).path) else { return nil }
        return try store.load(id)
    }

    private static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        if first.standardizedFileURL == second.standardizedFileURL { return true }
        guard let firstID = try? first.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
              let secondID = try? second.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        else { return false }
        return firstID.isEqual(secondID)
    }

    /// An expired project comes back under its own id, so the upload History keeps for it is still found and goes up again on save.
    private static func importing(
        _ file: URL, as id: UUID, into store: ProjectStore, settings: LunettaSettings, now: Date
    ) async throws -> RecordingProject {
        let part = ProjectPart(screen: "screen-0.mp4", camera: nil, events: "events-0.jsonl", screenStartHostTime: 0, cameraStartHostTime: nil)
        let video = try await videoFormat(of: file)
        let project = RecordingProject(
            id: id,
            createdAt: now,
            mode: .area,
            region: video.pixelBounds,
            windowID: nil,
            parts: [part],
            overlays: ProjectOverlays(clicks: false, keys: false, camera: false, clickColorHex: RawCapture.accentColorHex(), cameraMirrored: false),
            output: ProjectOutput(
                file: file,
                codec: settings.recordingCodec,
                frameRate: RecordingFrameRate.nearest(to: Double(video.frameRate)) ?? settings.recordingFrameRate,
                capsToUHD: settings.capsRenderToUHD
            ),
            renderedAt: now,
            origin: .imported
        )
        let folder = try store.create(project)
        do {
            let screen = folder.appending(path: part.screen)
            try await Task.detached { try FileManager.default.copyItem(at: file, to: screen) }.value
            try Data().write(to: folder.appending(path: part.events))
            do {
                try ProjectLink.write(project.id, to: file)
            } catch {
                throw EditorOpeningError.unlinkable(file: file.lastPathComponent, reason: String(cString: strerror(error.code.rawValue)))
            }
        } catch {
            try? store.delete(project.id)
            throw error
        }
        return project
    }

    private static func videoFormat(of file: URL) async throws -> (pixelBounds: CGRect, frameRate: Float) {
        guard let track = try await AVURLAsset(url: file).loadTracks(withMediaType: .video).first else {
            throw EditorOpeningError.noVideo(file: file.lastPathComponent)
        }
        let (size, transform, frameRate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        return (CGRect(origin: .zero, size: CGRect(origin: .zero, size: size).applying(transform).size), frameRate)
    }
}
