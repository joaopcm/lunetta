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

    func edit(file: URL, on screen: NSScreen) {
        Task {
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
        do {
            edit(project: try store.load(id), on: screen)
        } catch {
            onProblem("Lunetta couldn't open \(upload.link.absoluteString) in the editor: \(error.localizedDescription)")
        }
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
                    onSave: { [weak self] in self?.save($0) },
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
            onProblem("Lunetta couldn't save the trim of \(project.output.file.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
        let job = queue.enqueue(project)
        thumbnail.rerender(project.output.file, job: job, sharedAs: history.record(forProject: project.id))
        editors[project.id]?.close()
        return job
    }

    /// An edit of a shared recording that quit mid-render goes up again behind its link (decision 12), so it resumes on a
    /// card like any save. The renders behind no link come back for the caller to announce.
    func resumePendingRenders() -> [RenderJob] {
        var unshared: [RenderJob] = []
        for job in queue.resumePending() {
            if let record = history.record(forProject: job.project.id) {
                thumbnail.rerender(job.project.output.file, job: job, sharedAs: record)
            } else {
                unshared.append(job)
            }
        }
        return unshared
    }

    /// `onClose` runs inside the editor's own window close; free it on the next turn.
    private func closed(_ id: UUID) {
        guard let editor = editors.removeValue(forKey: id) else { return }
        DispatchQueue.main.async { withExtendedLifetime(editor) {} }
    }
}
