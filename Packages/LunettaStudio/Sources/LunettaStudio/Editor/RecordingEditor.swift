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
    // Measured on macOS 27: dock 197 pt + 2×16 margins fits 480 wide; 320 tall leaves the preview 108 pt under a 32 pt titlebar and 180 pt of chrome.
    static let minimumContentSize = CGSize(width: 480, height: 320)

    public var selection: TrimSelection { document.state.selection }
    public var isDirty: Bool { document.isDirty }
    var zooms: [ZoomSegment] { document.state.zooms }

    let window: EditorWindow
    let transport = TransportBar()
    let timeline = TimelineView()
    let zoomLane = ZoomLaneView()
    let timelinePanel: TimelinePanel
    let filmstrip: Filmstrip
    let document: EditorDocument
    var confirmDiscard: @MainActor () -> DiscardChoice = RecordingEditor.askToDiscard

    private var project: RecordingProject
    private(set) var selectedZooms: Set<UUID> = []
    private let player: AVPlayer
    private let outputAspect: CGFloat
    private let playerView = AVPlayerView()
    private var previewTrailing: NSLayoutConstraint!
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
        let composition = try await ProjectComposition.makeUntrimmed(project: project, folder: folder, previewSize: previewSize)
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
        document = EditorDocument(EditorState(
            selection: TrimSelection(duration: composition.timeline.untrimmedDuration, frameRate: project.output.frameRate, trim: project.trim),
            zooms: project.zooms
        ))
        playhead = document.state.selection.range.lowerBound

        let item = AVPlayerItem(asset: composition.asset)
        item.videoComposition = composition.videoComposition
        item.audioMix = composition.audioMix
        player = AVPlayer(playerItem: item)
        playerView.player = player
        playerView.controlsStyle = .none

        timelinePanel = TimelinePanel(lanes: [timeline, zoomLane])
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
        for view in [playerView, timelinePanel, transport] as [NSView] {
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
        previewTrailing = content.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor)
        NSLayoutConstraint.activate([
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

    private func select(_ ids: Set<UUID>) {
        selectedZooms = ids
        zoomLane.selection = ids
    }

    private func documentChanged() {
        let ids = Set(zooms.map(\.id))
        if !selectedZooms.isSubset(of: ids) { select(selectedZooms.intersection(ids)) }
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
