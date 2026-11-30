import AppKit
import LunettaCore
import LunettaStudio

@MainActor
final class RecordingEditing {
    private let store: ProjectStore
    private let queue: RenderQueue
    private let thumbnail: ThumbnailPresenter
    private let history: UploadHistory
    private let settings: LunettaSettings
    private let onProblem: @MainActor (String) -> Void
    private var editors: [UUID: RecordingEditor] = [:]
    private var opening: Set<UUID> = []
    private var openingFiles: Set<URL> = []

    init(
        store: ProjectStore,
        queue: RenderQueue,
        thumbnail: ThumbnailPresenter,
        history: UploadHistory,
        settings: LunettaSettings,
        onProblem: @escaping @MainActor (String) -> Void
    ) {
        self.store = store
        self.queue = queue
        self.thumbnail = thumbnail
        self.history = history
        self.settings = settings
        self.onProblem = onProblem
    }

    /// An unlinked file is copied into its new project before the editor opens, so a second open of it while that copy
    /// runs would import it again.
    func edit(file: URL, on screen: NSScreen) {
        let key = file.standardizedFileURL
        guard openingFiles.insert(key).inserted else { return }
        Task {
            defer { openingFiles.remove(key) }
            do {
                let project = try await EditorOpening.project(for: file, store: store, settings: settings, now: Date())
                edit(project: project, on: screen)
            } catch let error as EditorOpeningError {
                onProblem(error.localizedDescription)
            } catch {
                onProblem("Lunetta couldn't open \(file.lastPathComponent) in the editor: \(error.localizedDescription)")
            }
        }
    }

    func canEdit(_ upload: UploadRecord) -> Bool {
        upload.projectID.map(store.hasProject) ?? false
    }

    func edit(_ upload: UploadRecord, on screen: NSScreen) {
        guard let id = upload.projectID else { return }
        edit(linkedProject: id, describedAs: upload.link.absoluteString, on: screen)
    }

    /// A card without a project shows a file Lunetta didn't record, which opens like one from Finder.
    func edit(card file: URL, project id: UUID?, on screen: NSScreen) {
        guard let id else {
            guard FileManager.default.fileExists(atPath: file.path) else {
                return onProblem(EditorOpeningError.moved(file: file.lastPathComponent).localizedDescription)
            }
            return edit(file: file, on: screen)
        }
        edit(linkedProject: id, describedAs: file.lastPathComponent, on: screen)
    }

    /// Only Finder's Open With knows where a moved file went, so the card and History refuse instead of guessing.
    private func edit(linkedProject id: UUID, describedAs name: String, on screen: NSScreen) {
        let project: RecordingProject
        do {
            project = try store.load(id)
        } catch {
            return onProblem("Lunetta couldn't open \(name) in the editor: \(error.localizedDescription)")
        }
        let file = project.output.file
        let link = ProjectLink.read(file)
        if link == id { return edit(project: project, on: screen) }
        let name = file.lastPathComponent
        // Publishing a render replaces the file, which drops its link until the render queue writes it again.
        let problem: EditorOpeningError = if link != nil || !FileManager.default.fileExists(atPath: file.path) {
            .moved(file: name)
        } else if queue.hasUnfinishedRender(of: id) {
            .stillRendering(file: name)
        } else {
            .unlinked(file: name)
        }
        onProblem(problem.localizedDescription)
    }

    func edit(project: RecordingProject, on screen: NSScreen) {
        if let open = editors[project.id] { return open.show(on: screen) }
        guard opening.insert(project.id).inserted else { return }
        Task {
            defer { opening.remove(project.id) }
            do {
                let editor = try await RecordingEditor.open(
                    project: project,
                    folder: store.folder(for: project.id),
                    on: screen,
                    onSave: { [weak self] in self?.save($0) != nil },
                    onClose: { [weak self] in self?.closed(project.id) }
                )
                editors[project.id] = editor
                editor.show(on: screen)
            } catch {
                onProblem("Lunetta couldn't open \(project.output.file.lastPathComponent) in the editor: \(error.localizedDescription)")
            }
        }
    }

    @discardableResult
    func save(_ edited: RecordingProject) -> RenderJob? {
        var project = edited
        project.editedAt = Date()
        project.renderedAt = nil
        project.renderFailedAt = nil
        do {
            try store.save(project)
        } catch {
            onProblem("Lunetta couldn't save the edits to \(project.output.file.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
        let job = queue.enqueue(project)
        thumbnail.rerender(project.output.file, job: job, sharedAs: history.record(forProject: project.id))
        editors[project.id]?.close()
        return job
    }

    /// An edit of a shared recording that quit mid-render goes up again behind its link (decision 12), so it resumes on a
    /// card like any save. The renders with no card, behind no link or with no screen to show one, come back for the
    /// caller to announce.
    func resumePendingRenders() -> [RenderJob] {
        var withoutACard: [RenderJob] = []
        for job in queue.resumePending() {
            if let record = history.record(forProject: job.project.id),
               thumbnail.rerender(job.project.output.file, job: job, sharedAs: record) { continue }
            withoutACard.append(job)
        }
        return withoutACard
    }

    var openEditors: [RecordingEditor] { Array(editors.values) }

    /// `onClose` runs inside the editor's own window close; free it on the next turn.
    private func closed(_ id: UUID) {
        guard let editor = editors.removeValue(forKey: id) else { return }
        DispatchQueue.main.async { withExtendedLifetime(editor) {} }
    }
}
