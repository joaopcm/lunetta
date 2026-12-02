import AVFoundation
import LunettaCapture
import LunettaCore
import KeyboardShortcuts
import SwiftUI

@main
struct LunettaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Lunetta", image: "MenuBarIcon") {
            MenuContent(state: delegate.state)
            Button("Quit Lunetta") { NSApplication.shared.terminate(nil) }
        }
        Settings {
            LazySettingsView(state: delegate.state)
        }
    }
}

/// Finder's Open With can launch Lunetta and hand it a file before any scene exists, so the delegate owns the app state.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()

    func application(_ application: NSApplication, open urls: [URL]) {
        state.open(urls)
    }
}

private struct LazySettingsView: View {
    let state: AppState

    var body: some View {
        SettingsView(
            settings: state.settings,
            bucket: state.bucket,
            history: state.history,
            canEditUpload: { state.editing.canEdit($0) },
            editUpload: { state.edit($0) }
        )
    }
}

@MainActor
final class AppState {
    let settings = LunettaSettings(
        store: UserDefaultsStore(),
        defaultSaveFolder: FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    )
    lazy var bucket = BucketAccess(
        settings: settings,
        credentialStore: Self.bucketCredentialStore(),
        transport: URLSessionS3Transport()
    )
    lazy var history = UploadHistory(file: Self.uploadHistoryFile())
    private lazy var toast = ToastPresenter()
    private var coordinator: CaptureCoordinator!
    private var textCapture: TextCapture!
    private var thumbnail: ThumbnailPresenter!
    private var clipboardCompressor: ClipboardCompressor!
    private lazy var recordingHUD = RecordingHUD(settings: settings)
    private let microphone = SystemMicrophoneAccess()
    private let keystrokes = KeystrokeOverlay()
    private let clickRings = ClickRingOverlay()
    private lazy var camera = CameraBubble(settings: settings)
    private lazy var recordingStage = RecordingStage(
        model: RecordingStageModel(
            settings: settings,
            problems: { [unowned self] in coordinator.recordingProblems() },
            inputs: { [microphone] in microphone.inputs },
            cameras: { [camera] in camera.cameras },
            fix: { [unowned self] fix in await coordinator.fix(fix) }
        )
    )
    private let shutterSound = ShutterSound()
    private let projects = ProjectStore(root: AppState.projectsFolder())
    private lazy var renders = RenderQueue(store: projects, settings: settings)
    lazy var editing = RecordingEditing(
        store: projects,
        queue: renders,
        thumbnail: thumbnail,
        history: history,
        settings: settings,
        onProblem: { [unowned self] in toast.show($0) }
    )
    private lazy var uploads = UploadAnnouncer(
        history: history,
        copyLink: { try NSPasteboard.general.copyText($0) },
        toast: { [unowned self] in toast.show($0) }
    )

    init() {
        #if DEBUG
        startRecordingChoicesOverForUITests()
        #endif
        thumbnail = ThumbnailPresenter(
            settings: settings,
            upload: { [weak self] url, earlier in
                guard let self else { throw UploadError.notConfigured }
                return try await self.bucket.upload(url, replacing: earlier)
            },
            onUploaded: { [weak self] uploaded, replacedLink, projectID, resumedEdit in
                self?.uploads.announce(uploaded, replacingLink: replacedLink, projectID: projectID, resumedEdit: resumedEdit)
            },
            edit: { [weak self] url, projectID, screen in self?.editing.edit(card: url, project: projectID, on: screen) }
        )
        clipboardCompressor = ClipboardCompressor(
            settings: settings,
            show: { [weak self] url, compression in
                self?.thumbnail.show(url, precomputedThumbnail: nil, compression: compression, isCapture: false)
            },
            onProblem: { [weak self] message in self?.toast.show(message) }
        )
        let capturer = ScreenCapturer(chromeWindowIDs: { await CaptureChrome.windowIDs() })
        let coordinator = CaptureCoordinator(
            capturer: capturer,
            recorder: capturer,
            microphone: microphone,
            keystrokes: keystrokes,
            clickRings: clickRings,
            camera: camera,
            stager: recordingStage,
            scrollStager: ScrollingStage(),
            selector: SelectionOverlayController(
                showsMagnifier: { [settings] in settings.showMagnifierWhileSelecting },
                snapshot: { try await capturer.captureDisplay($0) }
            ),
            alerts: NSAlertPresenter(),
            settings: settings,
            projects: projects,
            playShutterSound: { [shutterSound] in shutterSound.play() },
            onSaved: { [weak self] url, precomputedThumbnail, compression in
                self?.thumbnail.show(url, precomputedThumbnail: precomputedThumbnail, compression: compression)
            },
            onRecorded: { [weak self] project, firstFrame in
                guard let self else { return }
                self.thumbnail.show(project.output.file, precomputedThumbnail: firstFrame, render: self.renders.enqueue(project))
            },
            onRecordingEvent: { [weak self] event in self?.recordingHUD.handle(event) },
            countDown: { [weak self] status in await self?.recordingHUD.countDown(status) ?? true }
        )
        self.coordinator = coordinator
        recordingHUD.onStop = { Task { await coordinator.stopRecording() } }
        recordingHUD.onTogglePause = { Task { await coordinator.togglePause() } }
        recordingHUD.onDiscard = { Task { await coordinator.discardRecording() } }
        recordingHUD.onStartOver = { Task { await coordinator.startOverRecording() } }
        textCapture = TextCapture(
            captureImage: { await coordinator.captureImage(.area) },
            alerts: NSAlertPresenter(),
            onOutcome: { [weak self] outcome in self?.toast.show(outcome.message) }
        )
        let shortcuts: [(KeyboardShortcuts.Name, CaptureMode)] = [
            (.captureArea, .area),
            (.captureScrolling, .scrolling),
            (.captureWindow, .window),
            (.captureFullScreen, .fullScreen),
            (.captureSmartSnap, .smartSnap),
        ]
        for (name, mode) in shortcuts {
            KeyboardShortcuts.onKeyDown(for: name) { [weak self] in self?.capture(mode) }
        }
        KeyboardShortcuts.onKeyDown(for: .captureText) { [weak self] in self?.captureText() }
        KeyboardShortcuts.onKeyDown(for: .recordArea) { [weak self] in self?.record(.area) }
        KeyboardShortcuts.onKeyDown(for: .recordWindow) { [weak self] in self?.record(.window) }
        watchInputs()
        resumeRenders()
    }

    /// A recording's input going away ends it, and the stage's input and camera menus follow what's plugged in.
    private func watchInputs() {
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let disconnectedID = name == AVCaptureDevice.wasDisconnectedNotification ? (notification.object as? AVCaptureDevice)?.uniqueID : nil
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.recordingStage.refresh()
                    if let disconnectedID { Task { await self.coordinator.inputDisconnected(id: disconnectedID) } }
                }
            }
        }
    }

    /// Long enough to fix a recording shared last week, which is why raw media is kept at all.
    private static let renderedProjectsKeptFor: TimeInterval = 30 * 24 * 60 * 60

    private func resumeRenders() {
        _ = projects.sweep(olderThan: Date.now.addingTimeInterval(-Self.renderedProjectsKeptFor))
        for job in editing.resumePendingRenders() {
            Task { [weak self] in
                await job.finished()
                guard !job.isRepeatFailure else { return }
                self?.toast.show(job.outcomeMessage)
            }
        }
    }

    #if DEBUG
    /// The stage's UI tests start from its first-run choices. They can't clear Lunetta's defaults themselves: the runner
    /// never saw what Lunetta saved there, through CFPreferences or `defaults` (runs 45816994479, 45822621052).
    private func startRecordingChoicesOverForUITests() {
        guard ProcessInfo.processInfo.environment["LUNETTA_UI_TEST_FRESH_RECORDING_CHOICES"] != nil else { return }
        settings.recordSystemAudio = false
        settings.recordMicrophone = false
        settings.recordingInput = nil
        settings.recordCamera = false
        settings.recordingCamera = nil
        settings.showPressedKeys = false
        settings.showMouseClicks = false
    }
    #endif

    private static func bucketCredentialStore() -> any CredentialStore {
        #if DEBUG
        if let uiTestKeys = EnvironmentCredentialStore(environment: ProcessInfo.processInfo.environment) {
            return uiTestKeys
        }
        #endif
        return KeychainCredentialStore(service: KeychainCredentialStore.bucketService)
    }

    private static func uploadHistoryFile() -> URL {
        #if DEBUG
        if let uiTestFile = ProcessInfo.processInfo.environment["LUNETTA_UI_TEST_UPLOAD_HISTORY"] {
            return URL(filePath: uiTestFile)
        }
        #endif
        return URL.applicationSupportDirectory.appending(path: "Lunetta/upload-history.json")
    }

    private static func projectsFolder() -> URL {
        #if DEBUG
        if let uiTestFolder = ProcessInfo.processInfo.environment["LUNETTA_UI_TEST_PROJECTS"] {
            return URL(filePath: uiTestFolder)
        }
        #endif
        return URL.applicationSupportDirectory.appending(path: "Lunetta/Projects")
    }

    func edit(_ upload: UploadRecord) {
        guard let screen = screenUnderPointer else { return toast.show(Self.noScreenForTheEditor) }
        editing.edit(upload, on: screen)
    }

    /// Lunetta has no Dock icon, so it isn't active when Finder hands it a file; activating now, while Finder's open
    /// still lends it focus, keeps the editor from opening behind Finder.
    func open(_ files: [URL]) {
        let videos = files.filter(EditorOpening.opens)
        let rejected = files.filter { !EditorOpening.opens($0) }.map(\.lastPathComponent)
        if !videos.isEmpty {
            if let screen = screenUnderPointer {
                NSApplication.shared.activate()
                for video in videos { editing.edit(file: video, on: screen) }
            } else {
                toast.show(Self.noScreenForTheEditor)
            }
        }
        if !rejected.isEmpty {
            toast.show("Lunetta opens MP4 recordings only, so it didn't open \(rejected.formatted(.list(type: .and))).")
        }
    }

    private static let noScreenForTheEditor = "Lunetta found no screen to open the editor on."

    private var screenUnderPointer: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    func capture(_ mode: CaptureMode) {
        explainingPickerPromptOnFirstUse { await self.coordinator.run(mode) }
    }

    func captureText() {
        explainingPickerPromptOnFirstUse { await self.textCapture.run() }
    }

    func record(_ mode: RecordingMode) {
        explainingPickerPromptOnFirstUse { await self.coordinator.toggleRecording(mode) }
    }

    /// The toast stays until `work` returns: macOS holds the first ScreenCaptureKit call until the prompt is answered.
    private func explainingPickerPromptOnFirstUse(_ work: @escaping @MainActor () async -> Void) {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let explains = PickerPromptNotice.shouldExplain(macOSMajor: major, alreadyExplained: settings.pickerPromptExplained)
        if explains {
            settings.pickerPromptExplained = true
            toast.showUntilHidden(PickerPromptNotice.message)
        }
        Task {
            await work()
            if explains { toast.hide(PickerPromptNotice.message) }
        }
    }
}

private struct MenuContent: View {
    let state: AppState
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Capture Area") { state.capture(.area) }
            .globalKeyboardShortcut(.captureArea)
        Button("Capture Scrolling") { state.capture(.scrolling) }
            .globalKeyboardShortcut(.captureScrolling)
        Button("Capture Window") { state.capture(.window) }
            .globalKeyboardShortcut(.captureWindow)
        Button("Capture Full Screen") { state.capture(.fullScreen) }
            .globalKeyboardShortcut(.captureFullScreen)
        Button("Capture Text") { state.captureText() }
            .globalKeyboardShortcut(.captureText)
        Button("Smart Snap") { state.capture(.smartSnap) }
            .globalKeyboardShortcut(.captureSmartSnap)
        Divider()
        Button("Record Area") { state.record(.area) }
            .globalKeyboardShortcut(.recordArea)
        Button("Record Window") { state.record(.window) }
            .globalKeyboardShortcut(.recordWindow)
        Divider()
        Button("Settings…") {
            NSApplication.shared.activate()
            openSettings()
        }
        .keyboardShortcut(",")
        Divider()
        Text(BuildInfo.label(from: Bundle.main.infoDictionary))
    }
}
