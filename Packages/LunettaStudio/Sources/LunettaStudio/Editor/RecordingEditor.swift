import AppKit
import AVFoundation
import AVKit
import LunettaCore
import LunettaUI

enum DiscardChoice {
    case discard, keepEditing
}

@MainActor
public final class RecordingEditor: NSObject, NSWindowDelegate {
    // The share of the visible screen a pinned screenshot opens at (ThumbnailPresenter.pin), so both open alike.
    private static let shareOfVisibleScreen: CGFloat = 0.6
    private static let titlebarHeight = NSWindow.frameRect(forContentRect: .zero, styleMask: [.titled]).height
    private static let chromeHeight = Glass.chromeMargin + TimelinePanel.height(laneCount: 2) + Glass.dockSpacing
        + Glass.toolbarHeight + Glass.chromeMargin
    // Dock 431 pt with the camera and cursor group (measured on macOS 27.2) plus 2×16 margins fits 480 wide; 400 tall fits the
    // 140 pt camera and 134 pt cursor inspectors (measured, checked by theMinimumWindowFitsEitherInspector and
    // theMinimumWindowFitsTheCursorInspector) above 180 pt of chrome.
    static let minimumContentSize = CGSize(width: 480, height: 400)
    private static let drawerReveal: TimeInterval = 0.2
    private static let drawerEase = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    private static let addedZoomLength = 3.0
    private static let captionDuration: Duration = .seconds(2)

    public var selection: TrimSelection { document.state.selection }
    public var isDirty: Bool { document.isDirty }
    var zooms: [ZoomSegment] { document.state.zooms }

    let window: EditorWindow
    let transport = TransportBar()
    let timeline = TimelineView()
    let zoomLane = ZoomLaneView()
    let inspector: ZoomInspector
    let cameraInspector = CameraInspector()
    let cursorInspector = CursorInspector()
    let interaction = PreviewInteractionView()
    let renderer: StudioFrameRenderer
    let timelinePanel: TimelinePanel
    let filmstrip: Filmstrip
    let document: EditorDocument
    var confirmDiscard: @MainActor () -> DiscardChoice = RecordingEditor.askToDiscard

    private var project: RecordingProject
    private(set) var selectedZooms: Set<UUID> = []
    private(set) var isCameraSelected = false
    private(set) var isCursorInspectorOpen = false
    private let cursorSizeRange: ClosedRange<Double>
    private let cameraOutput: PixelSize
    private let pixelsPerPoint: Double
    private let player: AVPlayer
    private let outputAspect: CGFloat
    private let playerView = AVPlayerView()
    private let captionLabel = NSTextField(labelWithString: "")
    private let captionHost = NSView()
    private var captionHide: Task<Void, Never>?
    private(set) var previewTrailing: NSLayoutConstraint!
    private var inspectorLeading: NSLayoutConstraint!
    private var inspectorBottom: NSLayoutConstraint!
    private var cameraInspectorBottom: NSLayoutConstraint!
    private var cursorInspectorBottom: NSLayoutConstraint!
    private let onSave: (RecordingProject) -> Bool
    private let onClose: () -> Void
    private(set) var playhead: Double
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var isClosed = false
    private var isLiveResizing = false

    var isPlaying: Bool { player.rate != 0 }
    var playerTime: Double { player.currentTime().seconds }
    var playbackEnd: Double? { player.currentItem?.forwardPlaybackEndTime.seconds }
    var previewFrame: CGRect { playerView.frame }
    var videoComposition: AVVideoComposition? { player.currentItem?.videoComposition }
    var caption: String? { captionHost.isHidden ? nil : captionLabel.stringValue }

    public static func open(
        project: RecordingProject,
        folder: URL,
        on screen: NSScreen,
        onSave: @escaping (RecordingProject) -> Bool,
        onClose: @escaping () -> Void
    ) async throws(RenderError) -> RecordingEditor {
        let output = try await ProjectComposition.outputSize(project: project, folder: folder)
        let area = previewArea(for: output, scale: screen.backingScaleFactor, visible: screen.visibleFrame)
        let previewSize = compositionSize(for: output, scale: screen.backingScaleFactor, visible: screen.visibleFrame)
        let composition = try await ProjectComposition.makeUntrimmed(
            project: project, folder: folder, previewSize: previewSize, includeCameraWhenHidden: true
        )
        return RecordingEditor(
            project: project, composition: composition, contentSize: contentSize(forPreview: area), onSave: onSave, onClose: onClose
        )
    }

    static func compositionSize(for output: PixelSize, scale: CGFloat, visible: CGRect) -> PixelSize {
        RenderSize.fitting(output, inside: PixelSize(width: Int(visible.width * scale), height: Int(visible.height * scale)))
    }

    static func contentSize(forPreview preview: CGSize) -> CGSize {
        CGSize(
            width: max(preview.width, minimumContentSize.width),
            height: max(titlebarHeight + preview.height + chromeHeight, minimumContentSize.height)
        )
    }

    static func previewArea(for output: PixelSize, scale: CGFloat, visible: CGRect) -> CGSize {
        let size = CGSize(width: CGFloat(output.width) / scale, height: CGFloat(output.height) / scale)
        let fit = min(visible.width * shareOfVisibleScreen / size.width, visible.height * shareOfVisibleScreen / size.height, 1)
        return CGSize(width: (size.width * fit).rounded(.down), height: (size.height * fit).rounded(.down))
    }

    private init(
        project: RecordingProject,
        composition: ProjectComposition,
        contentSize: CGSize,
        onSave: @escaping (RecordingProject) -> Bool,
        onClose: @escaping () -> Void
    ) {
        self.project = project
        self.onSave = onSave
        self.onClose = onClose
        cameraOutput = composition.fullOutputSize
        pixelsPerPoint = composition.pixelsPerPoint
        let sizeRange = composition.renderer.cursorSizeRange(pixelsPerPoint: composition.pixelsPerPoint)
        cursorSizeRange = sizeRange
        var cursor = project.cursor ?? .recorded(clicks: project.overlays.clicks)
        cursor.size = min(max(cursor.size, sizeRange.lowerBound), sizeRange.upperBound)
        document = EditorDocument(
            EditorState(
                selection: TrimSelection(duration: composition.timeline.untrimmedDuration, frameRate: project.output.frameRate, trim: project.trim),
                zooms: project.zooms,
                camera: project.camera,
                showCamera: project.overlays.camera,
                mirrorCamera: project.overlays.cameraMirrored,
                cursor: cursor
            ),
            cameraOutput: composition.fullOutputSize,
            pixelsPerPoint: composition.pixelsPerPoint
        )
        playhead = document.state.selection.range.lowerBound

        let item = AVPlayerItem(asset: composition.asset)
        item.videoComposition = composition.videoComposition
        item.audioMix = composition.audioMix
        player = AVPlayer(playerItem: item)
        playerView.player = player
        playerView.controlsStyle = .none

        timelinePanel = TimelinePanel(lanes: [timeline, zoomLane])
        renderer = composition.renderer
        inspector = ZoomInspector(headroom: composition.losslessHeadroom)
        filmstrip = Filmstrip(asset: composition.screenOnly)
        outputAspect = CGFloat(composition.outputSize.width) / CGFloat(composition.outputSize.height)
        timeline.thumbnailAspect = outputAspect
        window = EditorWindow(contentSize: contentSize, frameDuration: document.state.selection.minimumLength)
        window.title = project.output.file.lastPathComponent
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.tabbingMode = .disallowed
        window.backgroundColor = .underPageBackgroundColor
        window.contentMinSize = Self.minimumContentSize
        super.init()
        layOut()

        window.delegate = self
        window.onPlayPause = { [weak self] in self?.togglePlayback() }
        window.onSave = { [weak self] in self?.save() }
        window.onCancel = { [weak self] in self?.cancel() }
        window.onStep = { [weak self] in self?.step(by: $0) }
        window.onUndo = { [weak self] in self?.undo() }
        window.onRedo = { [weak self] in self?.redo() }
        window.onAddZoom = { [weak self] in self?.addZoomAtPlayhead() }
        transport.onUndo = { [weak self] in self?.undo() }
        transport.onRedo = { [weak self] in self?.redo() }
        transport.onAddZoom = { [weak self] in self?.addZoomAtPlayhead() }
        transport.onAutoZoom = { [weak self] in self?.autoZoom() }
        inspector.onLevel = { [weak self] level in self?.changeSelectedZooms { $0.level = level } }
        inspector.onFollow = { [weak self] follow in self?.changeSelectedZooms { $0.follow = follow } }
        inspector.onApplyToAll = { [weak self] in self?.applyLevelToAll() }
        inspector.onGestureBegan = { [weak self] in self?.document.beginGesture() }
        inspector.onGestureEnded = { [weak self] in self?.document.endGesture() }
        zoomLane.onAdd = { [weak self] in self?.addZoom(at: $0) }
        transport.onCamera = { [weak self] in self?.selectCamera() }
        transport.update(hasCamera: renderer.hasCamera)
        cameraInspector.isHidden = true
        cameraInspector.onShow = { [weak self] show in self?.document.apply { $0.showCamera = show } }
        cameraInspector.onShape = { [weak self] shape in self?.changeCamera { $0.shape = shape } }
        cameraInspector.onSize = { [weak self] height in self?.resizeCamera(to: height) }
        cameraInspector.onBorder = { [weak self] border in self?.changeCamera { $0.border = border } }
        cameraInspector.onMirror = { [weak self] mirror in self?.document.apply { $0.mirrorCamera = mirror } }
        cameraInspector.onUseRecordedPosition = { [weak self] in self?.changeCamera { $0.placement = nil } }
        cameraInspector.onGestureBegan = { [weak self] in self?.document.beginGesture() }
        cameraInspector.onGestureEnded = { [weak self] in self?.document.endGesture() }
        transport.onCursor = { [weak self] in self?.toggleCursorInspector() }
        transport.update(hasCursor: renderer.hasCursor)
        cursorInspector.isHidden = true
        cursorInspector.onShow = { [weak self] visible in self?.changeCursor { $0.visible = visible } }
        cursorInspector.onSize = { [weak self] size in self?.resizeCursor(to: size) }
        cursorInspector.onSmoothing = { [weak self] smoothing in self?.changeCursor { $0.smoothing = min(max(smoothing, 0), 1) } }
        cursorInspector.onHidesWhenIdle = { [weak self] hides in self?.changeCursor { $0.hidesWhenIdle = hides } }
        cursorInspector.onClickEffect = { [weak self] effect in self?.changeCursor { $0.clickEffect = effect } }
        cursorInspector.onGestureBegan = { [weak self] in self?.document.beginGesture() }
        cursorInspector.onGestureEnded = { [weak self] in self?.document.endGesture() }
        if renderer.cursor != document.state.cursor { renderer.setCursor(document.state.cursor) }
        interaction.cameraFrame = { [weak self] in self?.shownCameraFrame() }
        interaction.snapInset = { [weak self] in self?.snapInset() ?? 0 }
        interaction.onCameraPressed = { [weak self] in self?.cameraPressed() }
        interaction.onCameraReleased = { [weak self] in self?.showInspector(.camera) }
        interaction.onCameraChange = { [weak self] rect in self?.placeCamera(in: rect) }
        interaction.onGestureBegan = { [weak self] in self?.document.beginGesture() }
        interaction.onGestureEnded = { [weak self] in self?.document.endGesture() }
        interaction.onClick = { [weak self] point in self?.previewClickedOutsideTheCamera(at: point) }
        interaction.onDelete = { [weak self] in self?.hideCamera() }
        document.onChange = { [weak self] in self?.documentChanged() }
        transport.onPlayPause = { [weak self] in self?.togglePlayback() }
        transport.onSave = { [weak self] in self?.save() }
        timeline.onMoveStart = { [weak self] in self?.moveStart(to: $0) }
        timeline.onMoveEnd = { [weak self] in self?.moveEnd(to: $0) }
        timeline.onScrub = { [weak self] in self?.scrub(to: $0) }
        timeline.onGestureBegan = { [weak self] in self?.document.beginGesture() }
        timeline.onGestureEnded = { [weak self] in self?.document.endGesture() }
        zoomLane.onChange = { [weak self] zooms in self?.document.apply { $0.zooms = zooms } }
        zoomLane.onSelect = { [weak self] in self?.select($0) }
        zoomLane.onGestureBegan = { [weak self] in self?.document.beginGesture() }
        zoomLane.onGestureEnded = { [weak self] in self?.document.endGesture() }

        item.forwardPlaybackEndTime = Self.time(selection.range.upperBound)
        let frame = CMTime(value: 1, timescale: CMTimeScale(project.output.frameRate.rawValue))
        timeObserver = player.addPeriodicTimeObserver(forInterval: frame, queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.playerMoved(to: time.seconds) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.playedToTheEndHandle() }
        }
        seek(to: playhead)
        refresh()
    }

    private func layOut() {
        guard let content = window.contentView, let belowTitlebar = window.contentLayoutGuide as? NSLayoutGuide else { return }
        captionLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        let capsule = Glass.capsule(holding: captionLabel, blending: .withinWindow)
        capsule.translatesAutoresizingMaskIntoConstraints = false
        captionHost.addSubview(capsule)
        captionHost.isHidden = true
        for view in [playerView, interaction, timelinePanel, transport, inspector, cameraInspector, cursorInspector, captionHost] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let previewArea = NSLayoutGuide()
        content.addLayoutGuide(previewArea)
        let dockCenter = transport.centerXAnchor.constraint(equalTo: content.centerXAnchor)
        dockCenter.priority = .dragThatCannotResizeWindow
        let fillWidth = playerView.widthAnchor.constraint(equalTo: previewArea.widthAnchor)
        let fillHeight = playerView.heightAnchor.constraint(equalTo: previewArea.heightAnchor)
        // Above windowSizeStayPut (500) these pulled the window to the preview's size and restarted the filmstrip.
        fillWidth.priority = .defaultLow
        fillHeight.priority = .defaultLow
        previewTrailing = previewArea.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        inspectorLeading = inspector.leadingAnchor.constraint(equalTo: content.trailingAnchor, constant: Glass.chromeMargin)
        inspectorBottom = inspector.bottomAnchor.constraint(lessThanOrEqualTo: timelinePanel.topAnchor, constant: -Glass.chromeMargin)
        cameraInspectorBottom = cameraInspector.bottomAnchor.constraint(lessThanOrEqualTo: timelinePanel.topAnchor, constant: -Glass.chromeMargin)
        cursorInspectorBottom = cursorInspector.bottomAnchor.constraint(lessThanOrEqualTo: timelinePanel.topAnchor, constant: -Glass.chromeMargin)
        NSLayoutConstraint.activate([
            cameraInspector.leadingAnchor.constraint(equalTo: inspector.leadingAnchor),
            cameraInspector.topAnchor.constraint(equalTo: inspector.topAnchor),
            cursorInspector.leadingAnchor.constraint(equalTo: inspector.leadingAnchor),
            cursorInspector.topAnchor.constraint(equalTo: inspector.topAnchor),
            interaction.leadingAnchor.constraint(equalTo: playerView.leadingAnchor),
            interaction.trailingAnchor.constraint(equalTo: playerView.trailingAnchor),
            interaction.topAnchor.constraint(equalTo: playerView.topAnchor),
            interaction.bottomAnchor.constraint(equalTo: playerView.bottomAnchor),
            inspectorLeading,
            inspector.topAnchor.constraint(equalTo: belowTitlebar.topAnchor),
            capsule.leadingAnchor.constraint(equalTo: captionHost.leadingAnchor),
            capsule.trailingAnchor.constraint(equalTo: captionHost.trailingAnchor),
            capsule.topAnchor.constraint(equalTo: captionHost.topAnchor),
            capsule.bottomAnchor.constraint(equalTo: captionHost.bottomAnchor),
            captionHost.heightAnchor.constraint(equalToConstant: Glass.capsuleHeight),
            captionHost.widthAnchor.constraint(equalTo: captionLabel.widthAnchor, constant: 2 * Glass.titlePadding),
            captionHost.centerXAnchor.constraint(equalTo: timelinePanel.centerXAnchor),
            captionHost.bottomAnchor.constraint(equalTo: timelinePanel.topAnchor, constant: -Glass.dockSpacing),
            dockCenter,
            transport.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: Glass.chromeMargin),
            transport.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -Glass.chromeMargin),
            transport.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Glass.chromeMargin),
            transport.heightAnchor.constraint(equalToConstant: Glass.toolbarHeight),
            timelinePanel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Glass.chromeMargin),
            timelinePanel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Glass.chromeMargin),
            timelinePanel.bottomAnchor.constraint(equalTo: transport.topAnchor, constant: -Glass.dockSpacing),
            previewArea.topAnchor.constraint(equalTo: belowTitlebar.topAnchor),
            previewArea.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            previewTrailing,
            previewArea.bottomAnchor.constraint(equalTo: timelinePanel.topAnchor, constant: -Glass.chromeMargin),
            playerView.centerXAnchor.constraint(equalTo: previewArea.centerXAnchor),
            playerView.centerYAnchor.constraint(equalTo: previewArea.centerYAnchor),
            playerView.widthAnchor.constraint(equalTo: playerView.heightAnchor, multiplier: outputAspect),
            playerView.widthAnchor.constraint(lessThanOrEqualTo: previewArea.widthAnchor),
            playerView.heightAnchor.constraint(lessThanOrEqualTo: previewArea.heightAnchor),
            fillWidth,
            fillHeight,
        ])
        content.layoutSubtreeIfNeeded()
    }

    public func show(on screen: NSScreen) {
        let visible = screen.visibleFrame
        window.setFrameOrigin(CGPoint(x: visible.midX - window.frame.width / 2, y: visible.midY - window.frame.height / 2))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        refreshFilmstrip()
    }

    public func save() {
        guard isDirty else { return close() }
        player.pause()
        project.trim = selection.projectTrim
        project.zooms = zooms
        project.camera = document.state.camera
        project.overlays.camera = document.state.showCamera
        project.overlays.cameraMirrored = document.state.mirrorCamera
        project.cursor = document.state.cursor
        project.overlays.clicks = document.state.cursor.clickEffect == .pulse
        refresh()
        guard onSave(project) else { return }
        document.markSaved()
    }

    func undo() {
        document.undo()
    }

    func redo() {
        document.redo()
    }

    public func close() {
        window.close()
        finish()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        mayClose()
    }

    public func windowWillClose(_ notification: Notification) {
        finish()
    }

    public func windowWillStartLiveResize(_ notification: Notification) {
        isLiveResizing = true
    }

    public func windowDidResize(_ notification: Notification) {
        refreshFilmstrip(generatingMissing: !isLiveResizing)
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        isLiveResizing = false
        refreshFilmstrip()
    }

    public func windowDidChangeBackingProperties(_ notification: Notification) {
        refreshFilmstrip()
    }

    public func windowDidDeminiaturize(_ notification: Notification) {
        refreshFilmstrip()
    }

    private func refreshFilmstrip(generatingMissing: Bool = true) {
        guard !isClosed, window.isVisible else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        let thumbnail = timeline.thumbnailSize
        let scale = window.backingScaleFactor
        let slots = FilmstripLayout.slots(duration: selection.duration, trackWidth: timeline.trackSize.width, slotWidth: thumbnail.width)
        let maximumSize = CGSize(width: thumbnail.width * scale, height: thumbnail.height * scale)
        filmstrip.refresh(slots: slots, maximumSize: maximumSize, generatingMissing: generatingMissing) { [weak self] in
            self?.timeline.thumbnails = $0
        }
    }

    private static func askToDiscard() -> DiscardChoice {
        let alert = NSAlert()
        alert.messageText = "Discard your changes?"
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        alert.addButton(withTitle: "Keep Editing")
        return alert.runModal() == .alertFirstButtonReturn ? .discard : .keepEditing
    }

    private static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: ProjectComposition.nanoseconds)
    }

    private func mayClose() -> Bool {
        !isDirty || confirmDiscard() == .discard
    }

    private func cancel() {
        if mayClose() { close() }
    }

    private func finish() {
        guard !isClosed else { return }
        isClosed = true
        filmstrip.cancel()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        playerView.player = nil
        onClose()
    }

    private func togglePlayback() {
        if isPlaying {
            player.pause()
            playhead = selection.clampPlayhead(playerTime)
            // On CI runners the clock ran on for 0.15–0.37 ms after pause(), leaving the player past the playhead.
            seek(to: playhead)
        } else {
            if selection.range.upperBound - playhead < selection.minimumLength {
                playhead = selection.range.lowerBound
                seek(to: playhead)
            }
            player.play()
        }
        refresh()
    }

    private func moveStart(to time: Double) {
        document.apply { $0.selection.moveStart(to: time) }
        pauseAndSeek(to: selection.range.lowerBound)
    }

    private func moveEnd(to time: Double) {
        document.apply { $0.selection.moveEnd(to: time) }
        pauseAndSeek(to: selection.range.upperBound)
    }

    private func select(_ ids: Set<UUID>, seeking: Bool = true) {
        let changed = ids != selectedZooms
        selectedZooms = ids
        zoomLane.selection = ids
        if !ids.isEmpty {
            setCameraSelected(false)
            isCursorInspectorOpen = false
        }
        inspector.show(selectedZoomList)
        let kind: InspectorKind? = if !ids.isEmpty { .zoom } else if isCameraSelected { .camera } else if isCursorInspectorOpen { .cursor } else { nil }
        showInspector(kind)
        if !ids.isEmpty { window.makeFirstResponder(zoomLane) }
        guard seeking, changed, let first = selectedZoomList.first else { return }
        pauseAndSeek(to: selection.clampPlayhead(min(first.start + ZoomTuning.standard.transition, first.end)))
    }

    private var selectedZoomList: [ZoomSegment] {
        zooms.filter { selectedZooms.contains($0.id) }
    }

    enum InspectorKind {
        case zoom, camera, cursor
    }

    func showInspector(_ kind: InspectorKind?) {
        inspector.isHidden = kind == .camera || kind == .cursor
        cameraInspector.isHidden = kind != .camera
        cursorInspector.isHidden = kind != .cursor
        if kind == .camera { updateCameraInspector() }
        if kind == .cursor { updateCursorInspector() }
        setInspector(open: kind != nil)
    }

    private func setInspector(open: Bool) {
        let inspectorEdge: CGFloat = open ? -(ZoomInspector.width + Glass.chromeMargin) : Glass.chromeMargin
        let preview: CGFloat = open ? inspectorEdge - Glass.chromeMargin : 0
        inspectorBottom.isActive = open && !inspector.isHidden
        cameraInspectorBottom.isActive = open && !cameraInspector.isHidden
        cursorInspectorBottom.isActive = open && !cursorInspector.isHidden
        guard previewTrailing.constant != preview else { return }
        guard window.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            previewTrailing.constant = preview
            inspectorLeading.constant = inspectorEdge
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.drawerReveal
            context.timingFunction = Self.drawerEase
            previewTrailing.animator().constant = preview
            inspectorLeading.animator().constant = inspectorEdge
        }
    }

    private func addZoomAtPlayhead() {
        addZoom(at: isPlaying ? selection.clampPlayhead(playerTime) : playhead)
    }

    private func addZoom(at time: Double) {
        let next = zooms.first { $0.end > time }
        let end = min(time + Self.addedZoomLength, next?.start ?? selection.duration)
        guard end - time >= ZoomLaneView.minimumLength else { return NSSound.beep() }
        let zoom = ZoomSegment(
            id: UUID(), start: time, end: end, level: ZoomLevels.defaultLevel,
            spot: renderer.pointerSpot(at: time) ?? CGPoint(x: 0.5, y: 0.5), follow: .lockedThenPans
        )
        document.apply { $0.zooms.append(zoom) }
        select([zoom.id])
    }

    private func autoZoom() {
        let made = AutoZoom.segments(renderer.autoZoomInput(), existing: zooms)
        guard !made.isEmpty else { return showCaption("No clicks to zoom into") }
        document.apply { $0.zooms += made }
        select(Set(made.map(\.id)))
    }

    private func changeSelectedZooms(_ change: @escaping (inout ZoomSegment) -> Void) {
        let ids = selectedZooms
        document.apply { state in
            for index in state.zooms.indices where ids.contains(state.zooms[index].id) { change(&state.zooms[index]) }
        }
    }

    private func applyLevelToAll() {
        guard let level = selectedZoomList.first?.level else { return }
        document.apply { state in
            for index in state.zooms.indices { state.zooms[index].level = level }
        }
    }

    func selectCamera(openInspector: Bool = true) {
        guard renderer.hasCamera else { return }
        if !selectedZooms.isEmpty {
            selectedZooms = []
            zoomLane.selection = []
        }
        setCameraSelected(true)
        isCursorInspectorOpen = false
        if openInspector || previewTrailing.constant != 0 { showInspector(.camera) }
        window.makeFirstResponder(interaction)
    }

    private func deselectCamera() {
        guard isCameraSelected else { return }
        setCameraSelected(false)
        if selectedZooms.isEmpty { showInspector(nil) }
        if window.firstResponder === interaction { window.makeFirstResponder(zoomLane) }
    }

    private func setCameraSelected(_ selected: Bool) {
        isCameraSelected = selected
        interaction.isCameraSelected = selected
    }

    private func cameraPressed() {
        if isPlaying { pauseAndSeek(to: selection.clampPlayhead(playerTime)) }
        selectCamera(openInspector: false)
    }

    private func previewClickedOutsideTheCamera(at point: CGPoint) {
        if selectedZooms.count == 1 { return previewClicked(at: point) }
        deselectCamera()
    }

    private func shownCameraFrame() -> CGRect? {
        document.state.showCamera ? renderer.cameraFrame(at: playhead) : nil
    }

    private func snapInset() -> CGFloat {
        guard cameraOutput.width > 0 else { return 0 }
        return CameraBubbleGeometry.inset * CGFloat(pixelsPerPoint) * interaction.bounds.width / CGFloat(cameraOutput.width)
    }

    private var cameraLayout: CameraLayout {
        document.state.camera ?? .recorded
    }

    private func changeCamera(_ change: @escaping (inout CameraLayout) -> Void) {
        document.apply { state in
            var layout = state.camera ?? .recorded
            change(&layout)
            state.camera = layout
        }
    }

    private func placeCamera(in rect: CGRect) {
        changeCamera { $0.placement = CameraPlacement(center: CGPoint(x: rect.midX, y: rect.midY), height: Double(rect.height)) }
    }

    private func resizeCamera(to height: Double) {
        guard let frame = renderer.cameraFrame(at: playhead) else { return }
        let center = cameraLayout.placement?.center ?? CGPoint(x: frame.midX, y: frame.midY)
        changeCamera { $0.placement = CameraPlacement(center: center, height: height) }
    }

    private func toggleCursorInspector() {
        guard renderer.hasCursor else { return }
        guard !isCursorInspectorOpen else {
            isCursorInspectorOpen = false
            return showInspector(nil)
        }
        if !selectedZooms.isEmpty {
            selectedZooms = []
            zoomLane.selection = []
        }
        setCameraSelected(false)
        isCursorInspectorOpen = true
        showInspector(.cursor)
    }

    private func changeCursor(_ change: (inout CursorStyle) -> Void) {
        var style = document.state.cursor
        change(&style)
        document.apply { $0.cursor = style }
    }

    private func resizeCursor(to size: Double) {
        changeCursor { $0.size = min(max(size, cursorSizeRange.lowerBound), cursorSizeRange.upperBound) }
    }

    private func updateCursorInspector() {
        cursorInspector.show(document.state.cursor, sizeRange: cursorSizeRange)
    }

    private func hideCamera() {
        document.apply { $0.showCamera = false }
        showCaption("Camera hidden")
    }

    private func updateCameraInspector() {
        let layout = cameraLayout
        let range = CameraLayout.heightRange(shape: layout.shape, output: cameraOutput, pixelsPerPoint: pixelsPerPoint)
        let height = layout.placement?.height ?? renderer.cameraFrame(at: playhead).map { Double($0.height) } ?? range.lowerBound
        cameraInspector.show(layout: layout, show: document.state.showCamera, mirrored: document.state.mirrorCamera, height: height, range: range)
    }

    func previewClicked(at point: CGPoint) {
        guard selectedZooms.count == 1, let id = selectedZooms.first, playerView.bounds.width > 0, playerView.bounds.height > 0 else { return }
        let visible = renderer.visibleRect(at: playhead)
        let spot = CGPoint(
            x: min(max(visible.minX + point.x / playerView.bounds.width * visible.width, 0), 1),
            y: min(max(visible.minY + point.y / playerView.bounds.height * visible.height, 0), 1)
        )
        document.apply { state in
            guard let index = state.zooms.firstIndex(where: { $0.id == id }) else { return }
            state.zooms[index].spot = spot
        }
    }

    private func showCaption(_ text: String) {
        captionLabel.stringValue = text
        captionHost.isHidden = false
        captionHide?.cancel()
        captionHide = Task { [weak self] in
            try? await Task.sleep(for: Self.captionDuration)
            guard !Task.isCancelled else { return }
            self?.captionHost.isHidden = true
        }
    }

    private func redrawPausedFrame() {
        guard !isPlaying, let item = player.currentItem, let copy = item.videoComposition?.mutableCopy() as? AVVideoComposition else { return }
        item.videoComposition = copy
    }

    private func documentChanged() {
        if renderer.zooms != zooms {
            renderer.setZooms(zooms)
            redrawPausedFrame()
        }
        let camera = CameraState(layout: document.state.camera, show: document.state.showCamera, mirrored: document.state.mirrorCamera)
        if renderer.camera != camera {
            renderer.setCamera(camera.layout, show: camera.show, mirrored: camera.mirrored)
            redrawPausedFrame()
            window.invalidateCursorRects(for: interaction)
        }
        if renderer.cursor != document.state.cursor {
            renderer.setCursor(document.state.cursor)
            redrawPausedFrame()
        }
        if isCameraSelected { updateCameraInspector() }
        if isCursorInspectorOpen { updateCursorInspector() }
        transport.update(canUndo: document.canUndo, canRedo: document.canRedo)
        let ids = Set(zooms.map(\.id))
        if !selectedZooms.isSubset(of: ids) { select(selectedZooms.intersection(ids), seeking: false) }
        inspector.show(selectedZoomList)
        player.currentItem?.forwardPlaybackEndTime = Self.time(selection.range.upperBound)
        let clamped = selection.clampPlayhead(playhead)
        if clamped != playhead { pauseAndSeek(to: clamped) } else { refresh() }
    }

    private func scrub(to time: Double) {
        pauseAndSeek(to: selection.clampPlayhead(time))
    }

    private func step(by seconds: Double) {
        let from = isPlaying ? selection.clampPlayhead(playerTime) : playhead
        pauseAndSeek(to: selection.clampPlayhead(from + seconds))
    }

    private func pauseAndSeek(to time: Double) {
        player.pause()
        playhead = time
        seek(to: time)
        refresh()
    }

    private func seek(to time: Double) {
        player.seek(to: Self.time(time), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func playerMoved(to time: Double) {
        guard isPlaying else { return refresh() }
        playhead = selection.clampPlayhead(time)
        refresh()
    }

    private func playedToTheEndHandle() {
        playhead = selection.range.upperBound
        refresh()
    }

    private func refresh() {
        let range = selection.range
        timeline.update(duration: selection.duration, range: range, playhead: playhead)
        zoomLane.duration = selection.duration
        zoomLane.zooms = zooms
        interaction.cameraShape = cameraLayout.shape
        interaction.showsOutline = !isPlaying
        interaction.needsDisplay = true
        transport.update(isPlaying: isPlaying, elapsed: playhead - range.lowerBound, total: range.upperBound - range.lowerBound)
    }
}

final class EditorWindow: NSWindow {
    private static let space: UInt16 = 49
    private static let escape: UInt16 = 53
    private static let leftArrow: UInt16 = 123
    private static let rightArrow: UInt16 = 124
    private static let directions: [UInt16: Double] = [leftArrow: -1, rightArrow: 1]

    var onPlayPause: () -> Void = {}
    var onSave: () -> Void = {}
    var onCancel: () -> Void = {}
    var onStep: (Double) -> Void = { _ in }
    var onUndo: () -> Void = {}
    var onRedo: () -> Void = {}
    var onAddZoom: () -> Void = {}
    private let frameDuration: Double

    init(contentSize: CGSize, frameDuration: Double) {
        self.frameDuration = frameDuration
        super.init(contentRect: CGRect(origin: .zero, size: contentSize), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
    }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown else { return super.sendEvent(event) }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if let direction = Self.directions[event.keyCode], modifiers.isSubset(of: .shift) {
            return onStep(direction * (modifiers == .shift ? 1 : frameDuration))
        }
        guard modifiers.isEmpty else { return super.sendEvent(event) }
        if event.charactersIgnoringModifiers?.lowercased() == "z" {
            if !event.isARepeat { onAddZoom() }
            return
        }
        switch event.keyCode {
        case Self.space: if !event.isARepeat { onPlayPause() }
        case Self.escape: onCancel()
        default: super.sendEvent(event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (modifiers, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "s"): onSave()
        case (.command, "w"): onCancel()
        case (.command, "z"): onUndo()
        case ([.command, .shift], "z"): onRedo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
