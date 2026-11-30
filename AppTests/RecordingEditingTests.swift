import AppKit
import LunettaCore
import Testing
@testable import Lunetta

private let shotsBucket = BucketIdentity(endpoint: URL(string: "http://localhost:9000")!, bucket: "shots")
private let archiveBucket = BucketIdentity(endpoint: URL(string: "https://s3.us-west-2.amazonaws.com")!, bucket: "archive")

/// A render queue whose renders read the saved project, as the render service does, and publish a real video to its output.
@MainActor private final class Studio {
    let root = FileManager.default.temporaryDirectory.appending(path: "LunettaRecordingEditing-\(UUID().uuidString)")
    let settings = LunettaSettings(store: Defaults(), defaultSaveFolder: FileManager.default.temporaryDirectory)
    let store: ProjectStore
    let history: UploadHistory
    private let sample: URL
    var renderedTrims: [ClosedRange<Double>?] = []
    var publishedRenders = 0
    var publishedRendersAtEachUpload: [Int] = []
    var replacing: [UploadedCapture?] = []
    var toasts: [String] = []
    var copiedLinks: [String] = []
    var problems: [String] = []
    var holdsRenders = false
    var failure: (any Error)?
    private var heldRenders: [CheckedContinuation<Void, Never>] = []
    private var releasedRenders = 0
    private(set) var queue: RenderQueue!
    private(set) var thumbnail: ThumbnailPresenter!

    init(history records: [UploadRecord] = []) async throws {
        store = ProjectStore(root: root.appending(path: "Projects"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let historyFile = root.appending(path: "upload-history.json")
        if !records.isEmpty { try JSONEncoder().encode(records).write(to: historyFile) }
        history = UploadHistory(file: historyFile)
        sample = root.appending(path: "sample.mp4")
        try await writeScreen(to: sample, seconds: 1)
        let store = store
        queue = RenderQueue(store: store, settings: settings, render: { [weak self] folder, _ in
            let project = try store.load(try #require(UUID(uuidString: folder.lastPathComponent)))
            try await self?.render(project)
        })
    }

    private func render(_ project: RecordingProject) async throws {
        renderedTrims.append(project.trim)
        if holdsRenders {
            if releasedRenders > 0 {
                releasedRenders -= 1
            } else {
                await withCheckedContinuation { heldRenders.append($0) }
            }
        }
        if let failure { throw failure }
        try publish(to: project.output.file)
        publishedRenders += 1
    }

    func releaseRender() {
        if heldRenders.isEmpty {
            releasedRenders += 1
        } else {
            heldRenders.removeFirst().resume()
        }
    }

    private func publish(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: sample).write(to: file, options: .atomic)
    }

    func recording(id: UUID = UUID()) throws -> RecordingProject {
        let project = RecordingProject(
            id: id,
            createdAt: Date(),
            mode: .area,
            region: CGRect(x: 0, y: 0, width: 64, height: 48),
            windowID: nil,
            parts: [ProjectPart(screen: "part-1.screen.mp4", camera: nil, events: "part-1.events.jsonl", screenStartHostTime: 1000, cameraStartHostTime: nil)],
            overlays: ProjectOverlays(clicks: false, keys: false, camera: false, clickColorHex: "#FF0000", cameraMirrored: false),
            output: ProjectOutput(file: root.appending(path: "saved/Recording.mp4"), codec: .h264, frameRate: .thirty, capsToUHD: true),
            renderedAt: Date(timeIntervalSinceReferenceDate: 800_000_000)
        )
        let folder = try store.create(project)
        try FileManager.default.copyItem(at: sample, to: folder.appending(path: project.parts[0].screen))
        try Data().write(to: folder.appending(path: project.parts[0].events))
        try publish(to: project.output.file)
        try ProjectLink.write(project.id, to: project.output.file)
        return project
    }

    func sharing(_ project: RecordingProject) -> UploadRecord {
        UploadRecord(key: "a", link: URL(string: "https://shots.example.com/shots/Rec.mp4")!, date: Date(), bucket: shotsBucket, projectID: project.id)
    }

    func editing(
        upload: @escaping @MainActor (URL, UploadedCapture?) async throws -> UploadedCapture,
        onProblem: @escaping @MainActor (String) -> Void = { Issue.record("unexpected problem: \($0)") }
    ) -> RecordingEditing {
        let announcer = UploadAnnouncer(
            history: history,
            copyLink: { [weak self] in self?.copiedLinks.append($0) },
            toast: { [weak self] in self?.toasts.append($0) }
        )
        thumbnail = ThumbnailPresenter(
            settings: settings,
            upload: upload,
            onUploaded: { announcer.announce($0, replacingLink: $1, projectID: $2, resumedEdit: $3) },
            pointerLocation: { offScreen },
            reportProblem: { [weak self] in self?.problems.append("\($0): \($1)") }
        )
        return RecordingEditing(store: store, queue: queue, thumbnail: thumbnail, history: history, settings: settings, onProblem: onProblem)
    }

    func uploadingTo(_ bucket: BucketIdentity, key: String) -> @MainActor (URL, UploadedCapture?) async throws -> UploadedCapture {
        { [weak self] _, earlier in
            self?.replacing.append(earlier)
            self?.publishedRendersAtEachUpload.append(self?.publishedRenders ?? 0)
            return UploadedCapture(key: key, link: URL(string: "https://\(bucket.bucket).example.com/\(key)")!, bucket: bucket)
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private struct RenderCrashed: LocalizedError {
    var errorDescription: String? { "The render service crashed." }
}

/// The card, its render and its upload each finish in their own tasks; give them turns until `condition` holds.
@MainActor private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<200 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@MainActor @Suite struct RecordingEditingTests {
    @Test func savingRendersIntoTheSameFile() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        var project = try studio.recording()
        let editing = studio.editing(upload: noUpload)

        project.trim = 0.2...0.8
        let beforeSaving = Date()
        let job = try #require(editing.save(project))

        let stored = try studio.store.load(project.id)
        #expect(stored.trim == 0.2...0.8)
        #expect(stored.renderedAt == nil)
        #expect(try #require(stored.editedAt) >= beforeSaving)
        #expect(job.project.output.file == project.output.file)
        await job.finished()
        #expect(job.phase == .done(nil))
        #expect(studio.renderedTrims == [0.2...0.8])
        #expect(try studio.store.load(project.id).renderedAt != nil)
    }

    @Test func savingAnUploadedRecordingUploadsAgainBehindTheSameKey() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        var project = try studio.recording()
        let earlier = UploadedCapture(key: "shots/Rec.mp4", link: URL(string: "https://shots.example.com/shots/Rec.mp4")!, bucket: shotsBucket)
        studio.history.add(earlier, projectID: project.id)
        let editing = studio.editing(upload: studio.uploadingTo(shotsBucket, key: "shots/Rec.mp4"))

        project.trim = 0.2...0.8
        let job = try #require(editing.save(project))
        await job.finished()

        #expect(await eventually { studio.toasts.count == 1 })
        #expect(studio.replacing == [earlier])
        #expect(studio.toasts == ["Link copied"])
        #expect(studio.copiedLinks == ["https://shots.example.com/shots/Rec.mp4"])
        #expect(studio.history.records.map(\.key) == ["shots/Rec.mp4"])
    }

    @Test func savingANeverUploadedRecordingDoesntUpload() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.settings.uploadAfterCapture = true
        var project = try studio.recording()
        let editing = studio.editing(upload: noUpload)

        project.trim = 0.2...0.8
        let job = try #require(editing.save(project))
        await job.finished()

        #expect(await eventually { studio.thumbnail.count == 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(studio.toasts.isEmpty)
    }

    @Test func aSecondSaveRendersAfterTheFirstAndWins() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.holdsRenders = true
        var project = try studio.recording()
        let earlier = UploadedCapture(key: "shots/Rec.mp4", link: URL(string: "https://shots.example.com/shots/Rec.mp4")!, bucket: shotsBucket)
        studio.history.add(earlier, projectID: project.id)
        let editing = studio.editing(upload: studio.uploadingTo(shotsBucket, key: "shots/Rec.mp4"))

        project.trim = 0.1...0.9
        let first = try #require(editing.save(project))
        project.trim = 0.3...0.6
        let second = try #require(editing.save(project))
        studio.releaseRender()
        await first.finished()
        studio.releaseRender()
        await second.finished()

        #expect(await eventually { studio.toasts.count == 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(first.phase == .done(nil))
        #expect(second.phase == .done(nil))
        #expect(studio.renderedTrims.count == 2)
        #expect(studio.renderedTrims.last == 0.3...0.6)
        #expect(studio.thumbnail.urls == [project.output.file])
        #expect(studio.publishedRendersAtEachUpload == [2])
        #expect(studio.replacing == [earlier])
        let stored = try studio.store.load(project.id)
        #expect(stored.trim == 0.3...0.6)
        #expect(stored.renderedAt != nil)
    }

    @Test func aClosedCardsSupersededRenderNeverUploads() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.holdsRenders = true
        var project = try studio.recording()
        let earlier = UploadedCapture(key: "shots/Rec.mp4", link: URL(string: "https://shots.example.com/shots/Rec.mp4")!, bucket: shotsBucket)
        studio.history.add(earlier, projectID: project.id)
        let editing = studio.editing(upload: studio.uploadingTo(shotsBucket, key: "shots/Rec.mp4"))

        project.trim = 0.1...0.9
        let first = try #require(editing.save(project))
        try #require(await eventually { studio.thumbnail.count == 1 })
        studio.thumbnail.perform(.close, onCardAt: 0)
        project.trim = 0.3...0.6
        let second = try #require(editing.save(project))
        try #require(await eventually { studio.thumbnail.count == 1 })
        studio.releaseRender()
        await first.finished()
        studio.releaseRender()
        await second.finished()

        #expect(await eventually { studio.toasts.count == 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(studio.publishedRendersAtEachUpload == [2])
        #expect(studio.toasts == ["Link copied"])
    }

    @Test func anEditOfAnUnreadableFileStillShowsItsCardWhileItRenders() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.holdsRenders = true
        var project = try studio.recording()
        try Data("not a video".utf8).write(to: project.output.file)
        let editing = studio.editing(upload: noUpload)

        project.trim = 0.2...0.8
        let job = try #require(editing.save(project))

        #expect(await eventually { studio.thumbnail.statusTexts == ["Rendering 0%"] })
        studio.releaseRender()
        await job.finished()
        #expect(await eventually { studio.thumbnail.statusTexts == [nil] })
        #expect(studio.thumbnail.count == 1)
    }

    @Test func anEditWithNoCardOpenShowsItsCardWhileItRenders() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.holdsRenders = true
        var project = try studio.recording()
        let editing = studio.editing(upload: noUpload)

        project.trim = 0.2...0.8
        let job = try #require(editing.save(project))

        #expect(await eventually { studio.thumbnail.statusTexts == ["Rendering 0%"] })
        #expect(studio.thumbnail.urls == [project.output.file])
        #expect(!job.phase.isFinished)
        studio.releaseRender()
        await job.finished()
        #expect(await eventually { studio.thumbnail.statusTexts == [nil] })
        #expect(studio.thumbnail.count == 1)
    }

    @Test func aFailedEditWithNoCardOpenNamesWhyAndOffersTryAgain() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.failure = RenderCrashed()
        var project = try studio.recording()
        let editing = studio.editing(upload: noUpload)

        project.trim = 0.2...0.8
        let job = try #require(editing.save(project))
        await job.finished()

        try #require(await eventually { studio.thumbnail.statusTexts == ["Couldn't render"] })
        #expect(studio.problems == ["Lunetta couldn't render the recording: The render service crashed."])
        studio.failure = nil
        studio.thumbnail.perform(.retryRender, onCardAt: 0)
        await job.finished()
        #expect(job.phase == .done(nil))
        #expect(await eventually { studio.thumbnail.statusTexts == [nil] })
        #expect(studio.thumbnail.count == 1)
    }

    @Test func aRecordWithoutABucketGoesUpAgainAsANewObject() async throws {
        let id = UUID()
        let oldLink = URL(string: "https://old.example.com/Rec.mp4")!
        let studio = try await Studio(history: [
            UploadRecord(key: "Rec.mp4", link: oldLink, date: Date(timeIntervalSince1970: 100), bucket: nil, projectID: id),
        ])
        defer { studio.remove() }
        var project = try studio.recording(id: id)
        let editing = studio.editing(upload: studio.uploadingTo(shotsBucket, key: "shots/New.mp4"))

        project.trim = 0.2...0.8
        let job = try #require(editing.save(project))
        await job.finished()

        #expect(await eventually { studio.toasts.count == 1 })
        #expect(studio.replacing == [nil])
        #expect(studio.toasts == ["Link changed: https://shots.example.com/shots/New.mp4 copied"])
        #expect(studio.history.record(forProject: id)?.key == "shots/New.mp4")
    }

    @Test func editingWhileTheCaptureStillRendersKeepsUploadAfterCapture() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.holdsRenders = true
        studio.settings.uploadAfterCapture = true
        var project = try studio.recording()
        let editing = studio.editing(upload: studio.uploadingTo(shotsBucket, key: "shots/Rec.mp4"))
        let capture = studio.queue.enqueue(project)
        let firstFrame = try image(width: 48, height: 32, opaque: CGRect(x: 0, y: 0, width: 48, height: 32))
        studio.thumbnail.show(project.output.file, precomputedThumbnail: firstFrame, render: capture)

        project.trim = 0.2...0.8
        let edit = try #require(editing.save(project))
        studio.releaseRender()
        await capture.finished()
        studio.releaseRender()
        await edit.finished()

        #expect(await eventually { studio.toasts.count == 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(studio.replacing == [nil])
        #expect(studio.publishedRendersAtEachUpload == [2])
        #expect(studio.thumbnail.count == 1)
    }

    @Test func savingWithTheCardStillOpenFollowsTheRenderOnThatCardAndReplacesItsUpload() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.settings.uploadAfterCapture = true
        var project = try studio.recording()
        let editing = studio.editing(upload: studio.uploadingTo(shotsBucket, key: "shots/Rec.mp4"))
        let capture = studio.queue.enqueue(project)
        let firstFrame = try image(width: 48, height: 32, opaque: CGRect(x: 0, y: 0, width: 48, height: 32))
        studio.thumbnail.show(project.output.file, precomputedThumbnail: firstFrame, render: capture)
        await capture.finished()
        #expect(await eventually { studio.toasts.count == 1 })

        project.trim = 0.2...0.8
        let job = try #require(editing.save(project))
        #expect(studio.thumbnail.count == 1)
        await job.finished()

        #expect(await eventually { studio.toasts.count == 2 })
        #expect(studio.thumbnail.count == 1)
        #expect(studio.replacing.map { $0?.key } == [nil, "shots/Rec.mp4"])
        #expect(studio.toasts == ["Link copied", "Link copied"])
    }

    @Test func reuploadingToAnotherBucketReportsTheNewLink() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        var project = try studio.recording()
        let earlier = UploadedCapture(key: "shots/Rec.mp4", link: URL(string: "https://shots.example.com/shots/Rec.mp4")!, bucket: shotsBucket)
        studio.history.add(earlier, projectID: project.id, at: Date(timeIntervalSince1970: 100))
        let editing = studio.editing(upload: studio.uploadingTo(archiveBucket, key: "archive/New.mp4"))

        project.trim = 0.2...0.8
        let job = try #require(editing.save(project))
        await job.finished()

        #expect(await eventually { studio.toasts.count == 1 })
        #expect(studio.replacing == [earlier])
        #expect(studio.toasts == ["Link changed: https://archive.example.com/archive/New.mp4 copied"])
        #expect(studio.copiedLinks == ["https://archive.example.com/archive/New.mp4"])
        #expect(studio.history.records.map(\.key) == ["archive/New.mp4", "shots/Rec.mp4"])
        #expect(studio.history.record(forProject: project.id)?.bucket == archiveBucket)
    }

    @Test func anEditThatQuitMidRenderGoesUpAgainBehindItsLinkAtLaunch() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        var shared = try studio.recording()
        shared.trim = 0.2...0.8
        shared.renderedAt = nil
        try studio.store.save(shared)
        var unshared = try studio.recording()
        unshared.renderedAt = nil
        try studio.store.save(unshared)
        let earlier = UploadedCapture(key: "shots/Rec.mp4", link: URL(string: "https://shots.example.com/shots/Rec.mp4")!, bucket: shotsBucket)
        studio.history.add(earlier, projectID: shared.id)
        let editing = studio.editing(upload: studio.uploadingTo(shotsBucket, key: "shots/Rec.mp4"))

        let announced = editing.resumePendingRenders()

        #expect(announced.map(\.project.id) == [unshared.id])
        #expect(await eventually { studio.toasts.count == 1 })
        #expect(studio.replacing == [earlier])
        #expect(studio.toasts == ["Uploaded the edit of Recording.mp4"])
        #expect(studio.copiedLinks.isEmpty, "a launch hours after the save must not replace what's on the clipboard")
        #expect(studio.history.record(forProject: shared.id)?.key == "shots/Rec.mp4")
        #expect(studio.thumbnail.urls == [shared.output.file])
    }

    @Test func editingFromHistoryOrTheCardRefusesAMovedFileAndSaysHowToRelinkIt() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        let project = try studio.recording()
        let editing = studio.editing(upload: noUpload, onProblem: { [studio] in studio.problems.append($0) })
        let screen = try #require(NSScreen.screens.first)
        try FileManager.default.moveItem(at: project.output.file, to: studio.root.appending(path: "saved/Moved.mp4"))

        editing.edit(studio.sharing(project), on: screen)
        editing.edit(card: project.output.file, project: project.id, on: screen)
        editing.edit(card: project.output.file, project: nil, on: screen)

        let moved = "Recording.mp4 has moved or changed since Lunetta saved it, so Lunetta can't open it in the editor. In Finder, open the moved file with Open With > Lunetta to relink it."
        #expect(await eventually { studio.problems.count == 3 })
        #expect(studio.problems == [moved, moved, moved])
        #expect(editing.openEditors.isEmpty)
    }

    @Test func editingFromHistoryRefusesAFileThatNoLongerLinksToItsProject() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        let project = try studio.recording()
        try ProjectLink.write(UUID(), to: project.output.file)
        let editing = studio.editing(upload: noUpload, onProblem: { [studio] in studio.problems.append($0) })

        editing.edit(studio.sharing(project), on: try #require(NSScreen.screens.first))

        #expect(studio.problems.count == 1)
        #expect(studio.problems.first?.hasPrefix("Recording.mp4 has moved or changed since Lunetta saved it") == true)
    }

    @Test func editingAFileThatLostItsLinkWhileItRendersSaysItsStillRendering() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.holdsRenders = true
        var project = try studio.recording()
        let editing = studio.editing(upload: noUpload, onProblem: { [studio] in studio.problems.append($0) })
        project.trim = 0.2...0.8
        let job = try #require(editing.save(project))
        try #require(await eventually { studio.renderedTrims.count == 1 })
        removexattr(project.output.file.path, ProjectLink.attribute, 0)

        editing.edit(studio.sharing(project), on: try #require(NSScreen.screens.first))

        #expect(studio.problems == [
            "Recording.mp4 is still rendering, so Lunetta can't open it in the editor yet. Try again once it's done.",
        ])
        studio.releaseRender()
        await job.finished()
    }

    @Test func editingAFileThatLostItsLinkNamesTheMissingLink() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        let project = try studio.recording()
        removexattr(project.output.file.path, ProjectLink.attribute, 0)
        let editing = studio.editing(upload: noUpload, onProblem: { [studio] in studio.problems.append($0) })

        editing.edit(studio.sharing(project), on: try #require(NSScreen.screens.first))

        #expect(studio.problems == [
            "Recording.mp4 lost the link to its Lunetta project (the com.joaopcm.lunetta.project extended attribute), so Lunetta can't open it in the editor. Something removed that attribute from the file, or Lunetta couldn't write it there.",
        ])
        #expect(editing.openEditors.isEmpty)
    }

    @Test func editingALinkedRecordingFromHistoryOpensItsEditor() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        let project = try studio.recording()
        let editing = studio.editing(upload: noUpload)

        editing.edit(studio.sharing(project), on: try #require(NSScreen.screens.first))

        #expect(await eventually { editing.openEditors.count == 1 })
        editing.openEditors.forEach { $0.close() }
    }

    @Test func openingTheSameUnlinkedFileTwiceImportsItOnce() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        let file = studio.root.appending(path: "Downloaded.mp4")
        try await writeScreen(to: file, seconds: 1)
        let editing = studio.editing(upload: noUpload)
        let screen = try #require(NSScreen.screens.first)

        editing.edit(file: file, on: screen)
        editing.edit(file: URL(filePath: studio.root.path + "/./Downloaded.mp4"), on: screen)

        #expect(await eventually { editing.openEditors.count == 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(editing.openEditors.count == 1)
        let projects = try FileManager.default.contentsOfDirectory(atPath: studio.store.folder(for: UUID()).deletingLastPathComponent().path)
        #expect(projects.count == 1)
        editing.openEditors.forEach { $0.close() }
    }

    @Test func anEditsCardShowsTheRenderedFrameOnceItsDone() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.holdsRenders = true
        var project = try studio.recording()
        try Data("not a video".utf8).write(to: project.output.file)
        let editing = studio.editing(upload: noUpload)

        project.trim = 0.2...0.8
        let job = try #require(editing.save(project))
        try #require(await eventually { studio.thumbnail.thumbnailSizes == [CGSize(width: 3, height: 2)] })
        studio.releaseRender()
        await job.finished()

        #expect(await eventually { studio.thumbnail.thumbnailSizes == [CGSize(width: 64, height: 48)] })
    }

    @Test func aSecondSavesUploadWaitsForAClosedCardsUploadToTheSameLink() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        var project = try studio.recording()
        let earlier = UploadedCapture(key: "shots/Rec.mp4", link: URL(string: "https://shots.example.com/shots/Rec.mp4")!, bucket: shotsBucket)
        studio.history.add(earlier, projectID: project.id)
        var started = 0
        var finished = 0
        var heldUploads: [CheckedContinuation<Void, Never>] = []
        let editing = studio.editing(upload: { _, _ in
            started += 1
            await withCheckedContinuation { heldUploads.append($0) }
            finished += 1
            return earlier
        })

        project.trim = 0.1...0.9
        let first = try #require(editing.save(project))
        await first.finished()
        try #require(await eventually { started == 1 })
        studio.thumbnail.perform(.close, onCardAt: 0)
        project.trim = 0.3...0.6
        let second = try #require(editing.save(project))
        await second.finished()
        try #require(await eventually { studio.thumbnail.count == 1 && studio.thumbnail.statusTexts == [nil] })
        try await Task.sleep(for: .milliseconds(200))
        #expect(started == 1)

        heldUploads.removeFirst().resume()
        #expect(await eventually { started == 2 })
        #expect(finished == 1)
        heldUploads.removeFirst().resume()
        #expect(await eventually { studio.toasts.count == 2 })
    }

    @Test func aCaptureClosedMidRenderThenEditedDoesntUploadAfterCapture() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.holdsRenders = true
        studio.settings.uploadAfterCapture = true
        var project = try studio.recording()
        let editing = studio.editing(upload: studio.uploadingTo(shotsBucket, key: "shots/Rec.mp4"))
        let capture = studio.queue.enqueue(project)
        let firstFrame = try image(width: 48, height: 32, opaque: CGRect(x: 0, y: 0, width: 48, height: 32))
        studio.thumbnail.show(project.output.file, precomputedThumbnail: firstFrame, render: capture)
        studio.thumbnail.perform(.close, onCardAt: 0)

        project.trim = 0.2...0.8
        let edit = try #require(editing.save(project))
        studio.releaseRender()
        await capture.finished()
        studio.releaseRender()
        await edit.finished()

        #expect(capture.wasSuperseded)
        try await Task.sleep(for: .milliseconds(300))
        #expect(studio.replacing.isEmpty)
        #expect(studio.toasts.isEmpty)
    }

    @Test func aSharedEditThatFailsAgainAtLaunchShowsItsCardWithoutAnAlert() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        studio.failure = RenderCrashed()
        var project = try studio.recording()
        project.trim = 0.2...0.8
        project.renderedAt = nil
        project.renderFailedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
        try studio.store.save(project)
        let earlier = UploadedCapture(key: "shots/Rec.mp4", link: URL(string: "https://shots.example.com/shots/Rec.mp4")!, bucket: shotsBucket)
        studio.history.add(earlier, projectID: project.id)
        let editing = studio.editing(upload: noUpload)

        #expect(editing.resumePendingRenders().isEmpty)

        #expect(await eventually { studio.thumbnail.statusTexts == ["Couldn't render"] })
        try await Task.sleep(for: .milliseconds(200))
        #expect(studio.problems.isEmpty)
    }

    @Test func aFileThatFailedToOpenCanBeOpenedAgain() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        let file = studio.root.appending(path: "Notes.mp4")
        try Data("not a video".utf8).write(to: file)
        let editing = studio.editing(upload: noUpload, onProblem: { [studio] in studio.problems.append($0) })
        let screen = try #require(NSScreen.screens.first)
        let cantOpen = "Lunetta couldn't open Notes.mp4 in the editor: Cannot Open"

        editing.edit(file: file, on: screen)
        try #require(await eventually { studio.problems.count == 1 })
        editing.edit(file: file, on: screen)

        #expect(await eventually { studio.problems.count == 2 })
        #expect(studio.problems == [cantOpen, cantOpen])
    }

    @Test func anUploadWithASavedProjectCanBeEdited() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        let project = try studio.recording()
        let editing = studio.editing(upload: studio.uploadingTo(shotsBucket, key: "shots/Rec.mp4"))
        let link = URL(string: "https://shots.example.com/shots/Rec.mp4")!

        #expect(editing.canEdit(UploadRecord(key: "a", link: link, date: Date(), bucket: shotsBucket, projectID: project.id)))
        #expect(!editing.canEdit(UploadRecord(key: "b", link: link, date: Date(), bucket: shotsBucket, projectID: nil)))
        #expect(!editing.canEdit(UploadRecord(key: "c", link: link, date: Date(), bucket: shotsBucket, projectID: UUID())))
    }

    @Test func editingAnUploadWhoseProjectIsCorruptSaysWhy() async throws {
        let studio = try await Studio()
        defer { studio.remove() }
        let project = try studio.recording()
        let projectFile = studio.store.folder(for: project.id).appending(path: "project.json")
        try Data("not json".utf8).write(to: projectFile)
        let editing = studio.editing(upload: studio.uploadingTo(shotsBucket, key: "shots/Rec.mp4"), onProblem: { [studio] in studio.problems.append($0) })
        let link = URL(string: "https://shots.example.com/shots/Rec.mp4")!
        let upload = UploadRecord(key: "a", link: link, date: Date(), bucket: shotsBucket, projectID: project.id)

        #expect(editing.canEdit(upload))
        editing.edit(upload, on: try #require(NSScreen.screens.first))

        #expect(studio.problems.count == 1)
        #expect(studio.problems.first?.hasPrefix("Lunetta couldn't open \(link.absoluteString) in the editor: Can't read \(projectFile.path): ") == true)
    }
}
