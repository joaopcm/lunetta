import Foundation
import LunettaCore
import Testing
@testable import Lunetta

@MainActor private struct Library {
    let root = FileManager.default.temporaryDirectory.appending(path: "LunettaEditorOpening-\(UUID().uuidString)")
    var store: ProjectStore { ProjectStore(root: root.appending(path: "Projects")) }
    let settings = LunettaSettings(store: Defaults(), defaultSaveFolder: FileManager.default.temporaryDirectory)
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    init() throws {
        try FileManager.default.createDirectory(at: root.appending(path: "saved"), withIntermediateDirectories: true)
    }

    func file(_ name: String) -> URL {
        root.appending(path: "saved/\(name)")
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor @Test func aMovedFileUpdatesItsProjectsOutput() async throws {
    let library = try Library()
    defer { library.remove() }
    let original = library.file("Recording.mp4")
    let project = RecordingProject(
        id: UUID(),
        createdAt: library.now,
        mode: .area,
        region: CGRect(x: 0, y: 0, width: 64, height: 48),
        windowID: nil,
        parts: [ProjectPart(screen: "part-1.screen.mp4", camera: nil, events: "part-1.events.jsonl", screenStartHostTime: 1000, cameraStartHostTime: nil)],
        overlays: ProjectOverlays(clicks: true, keys: false, camera: false, clickColorHex: "#FF0000", cameraMirrored: false),
        output: ProjectOutput(file: original, codec: .h264, frameRate: .thirty, capsToUHD: true),
        renderedAt: library.now
    )
    try library.store.create(project)
    try Data("video".utf8).write(to: original)
    try ProjectLink.write(project.id, to: original)
    let moved = library.file("Moved.mp4")
    try FileManager.default.moveItem(at: original, to: moved)

    let opened = try await EditorOpening.project(for: moved, store: library.store, settings: library.settings, now: library.now)

    #expect(opened.id == project.id)
    #expect(opened.output.file == moved)
    #expect(try library.store.load(project.id).output.file == moved)
}

@MainActor @Test func anMP4WithoutAProjectIsImportedNotEditedInPlace() async throws {
    let library = try Library()
    defer { library.remove() }
    library.settings.recordingCodec = .hevc
    library.settings.recordingFrameRate = .thirty
    library.settings.capsRenderToUHD.toggle()
    let original = library.file("Downloaded.mp4")
    try await writeScreen(to: original, seconds: 1)
    let bytes = try Data(contentsOf: original)

    let project = try await EditorOpening.project(for: original, store: library.store, settings: library.settings, now: library.now)

    let folder = library.store.folder(for: project.id)
    #expect(project.origin == .imported)
    #expect(project.mode == .area)
    #expect(project.region == CGRect(x: 0, y: 0, width: 64, height: 48))
    #expect(project.parts == [ProjectPart(screen: "screen-0.mp4", camera: nil, events: "events-0.jsonl", screenStartHostTime: 0, cameraStartHostTime: nil)])
    #expect(!project.overlays.clicks && !project.overlays.keys && !project.overlays.camera)
    #expect(project.output == ProjectOutput(file: original, codec: .hevc, frameRate: .thirty, capsToUHD: library.settings.capsRenderToUHD))
    #expect(project.renderedAt == library.now)
    #expect(try library.store.load(project.id) == project)
    #expect(try Data(contentsOf: folder.appending(path: "screen-0.mp4")) == bytes)
    #expect(try Data(contentsOf: folder.appending(path: "events-0.jsonl")).isEmpty)
    #expect(try Data(contentsOf: original) == bytes)
    #expect(ProjectLink.read(original) == project.id)
    #expect(library.store.pendingRenders().isEmpty)
}

@MainActor @Test func aLinkToAnExpiredProjectImportsAgainUnderItsIDSoItsUploadStillFollows() async throws {
    let library = try Library()
    defer { library.remove() }
    let file = library.file("Old.mp4")
    try await writeScreen(to: file, seconds: 1)
    let expired = UUID()
    try ProjectLink.write(expired, to: file)
    let history = UploadHistory(file: library.root.appending(path: "upload-history.json"))
    let bucket = BucketIdentity(endpoint: URL(string: "http://localhost:9000")!, bucket: "shots")
    history.add(UploadedCapture(key: "shots/Old.mp4", link: URL(string: "https://shots.example.com/shots/Old.mp4")!, bucket: bucket), projectID: expired)

    let project = try await EditorOpening.project(for: file, store: library.store, settings: library.settings, now: library.now)

    #expect(project.id == expired)
    #expect(project.origin == .imported)
    #expect(try library.store.load(expired) == project)
    #expect(ProjectLink.read(file) == expired)
    #expect(history.record(forProject: project.id)?.key == "shots/Old.mp4")
}

@MainActor @Test func anImportKeepsItsVideosFrameRate() async throws {
    let library = try Library()
    defer { library.remove() }
    library.settings.recordingFrameRate = .thirty
    let file = library.file("Smooth.mp4")
    try await writeScreen(to: file, seconds: 1, fps: 60)

    let project = try await EditorOpening.project(for: file, store: library.store, settings: library.settings, now: library.now)

    #expect(project.output.frameRate == .sixty)
}

@MainActor @Test func aFileWithoutVideoIsNotImported() async throws {
    let library = try Library()
    defer { library.remove() }
    let file = library.file("Notes.mp4")
    try Data("not a video".utf8).write(to: file)

    await #expect(throws: (any Error).self) {
        try await EditorOpening.project(for: file, store: library.store, settings: library.settings, now: library.now)
    }

    let projects = (try? FileManager.default.contentsOfDirectory(atPath: library.root.appending(path: "Projects").path)) ?? []
    #expect(projects.isEmpty)
    #expect(ProjectLink.read(file) == nil)
}

@MainActor @Test func aDuplicatedFileIsImportedNotStolen() async throws {
    let library = try Library()
    defer { library.remove() }
    let original = library.file("Recording.mp4")
    try await writeScreen(to: original, seconds: 1)
    let project = try await EditorOpening.project(for: original, store: library.store, settings: library.settings, now: library.now)
    let duplicate = library.file("Recording copy.mp4")
    try FileManager.default.copyItem(at: original, to: duplicate)
    #expect(ProjectLink.read(duplicate) == project.id)

    let copied = try await EditorOpening.project(for: duplicate, store: library.store, settings: library.settings, now: library.now)
    let reopened = try await EditorOpening.project(for: original, store: library.store, settings: library.settings, now: library.now)

    #expect(copied.id != project.id)
    #expect(copied.origin == .imported)
    #expect(copied.output.file == duplicate)
    #expect(ProjectLink.read(duplicate) == copied.id)
    #expect(reopened == project)
    #expect(try library.store.load(project.id).output.file == original)
    #expect(ProjectLink.read(original) == project.id)
}

@MainActor @Test func aLinkToANewerProjectSaysUpdateLunetta() async throws {
    let library = try Library()
    defer { library.remove() }
    let file = library.file("Newer.mp4")
    try await writeScreen(to: file, seconds: 1)
    let id = UUID()
    let folder = library.store.folder(for: id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let projectFile = folder.appending(path: "project.json")
    try Data(#"{"schemaVersion": 3}"#.utf8).write(to: projectFile)
    try ProjectLink.write(id, to: file)

    await #expect(throws: ProjectError.unsupportedVersion(found: 3, supported: RecordingProject.currentSchemaVersion, file: projectFile.path)) {
        try await EditorOpening.project(for: file, store: library.store, settings: library.settings, now: library.now)
    }

    let projects = try FileManager.default.contentsOfDirectory(atPath: library.root.appending(path: "Projects").path)
    #expect(projects == [id.uuidString])
    #expect(ProjectLink.read(file) == id)
}

@MainActor @Test func anImportThatCantLinkSaysWhichFileAndWhy() async throws {
    let library = try Library()
    defer { library.remove() }
    let file = library.file("ReadOnly.mp4")
    try await writeScreen(to: file, seconds: 1)
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)

    let error = await #expect(throws: EditorOpeningError.unlinkable(file: "ReadOnly.mp4", reason: "Permission denied")) {
        try await EditorOpening.project(for: file, store: library.store, settings: library.settings, now: library.now)
    }

    #expect(error?.localizedDescription == "Lunetta couldn't link ReadOnly.mp4 to a project, so it can't open it in the editor: Permission denied. Check that you can write to the file.")
    let projects = (try? FileManager.default.contentsOfDirectory(atPath: library.root.appending(path: "Projects").path)) ?? []
    #expect(projects.isEmpty)
}
