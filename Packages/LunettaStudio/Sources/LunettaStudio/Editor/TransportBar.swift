import AppKit
import LunettaUI

final class TransportBar: NSView {
    private static let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)

    var onPlayPause: () -> Void = {}
    var onSave: () -> Void = {}
    var onUndo: () -> Void = {}
    var onRedo: () -> Void = {}
    var onAutoZoom: () -> Void = {}
    var onAddZoom: () -> Void = {}
    var onCamera: () -> Void = {}
    var onCursor: () -> Void = {}

    let playButton = GlassButton()
    let saveButton = GlassButton()
    let undoButton = TransportBar.iconButton("arrow.uturn.backward", "Undo")
    let redoButton = TransportBar.iconButton("arrow.uturn.forward", "Redo")
    let autoZoomButton = TransportBar.iconButton("wand.and.stars", "Auto Zoom")
    let addZoomButton = TransportBar.iconButton("plus.magnifyingglass", "Add Zoom")
    let cameraButton = TransportBar.iconButton("person.crop.circle", "Camera")
    let cursorButton = TransportBar.iconButton("cursorarrow", "Cursor")
    private let timeLabel = NSTextField(labelWithString: "")

    var timeText: String { timeLabel.stringValue }

    override init(frame: NSRect) {
        super.init(frame: frame)
        playButton.title = ""
        playButton.isBordered = false
        playButton.imagePosition = .imageOnly
        playButton.target = self
        playButton.action = #selector(playPause)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        timeLabel.textColor = .secondaryLabelColor

        saveButton.isBordered = false
        saveButton.tint = .white
        saveButton.attributedTitle = NSAttributedString(string: "Save", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold),
            .foregroundColor: NSColor.white,
        ])
        saveButton.setAccessibilityLabel("Save")
        saveButton.target = self
        saveButton.action = #selector(save)
        for (button, action) in [(undoButton, #selector(undo)), (redoButton, #selector(redo)), (autoZoomButton, #selector(autoZoom)), (addZoomButton, #selector(addZoom)), (cameraButton, #selector(camera)), (cursorButton, #selector(cursor))] {
            button.target = self
            button.action = action
        }
        for button in [cameraButton, cursorButton] {
            button.setButtonType(.pushOnPushOff)
        }
        update(isPlaying: false, elapsed: 0, total: 0)
        update(canUndo: false, canRedo: false)

        let dock = NSStackView(views: [
            Glass.toolbar([undoButton, redoButton], blending: .withinWindow),
            Glass.toolbar([playButton, timeLabel], blending: .withinWindow),
            Glass.toolbar([autoZoomButton, addZoomButton], blending: .withinWindow),
            Glass.toolbar([cameraButton, cursorButton], blending: .withinWindow),
            Glass.toolbar([saveButton], tint: .controlAccentColor, blending: .withinWindow),
        ])
        dock.spacing = Glass.dockSpacing
        dock.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dock)
        NSLayoutConstraint.activate([
            dock.leadingAnchor.constraint(equalTo: leadingAnchor),
            dock.trailingAnchor.constraint(equalTo: trailingAnchor),
            dock.topAnchor.constraint(equalTo: topAnchor),
            dock.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TransportBar is built in code")
    }

    func update(isPlaying: Bool, elapsed: Double, total: Double) {
        let label = isPlaying ? "Pause" : "Play"
        playButton.image = NSImage(systemSymbolName: isPlaying ? "pause.fill" : "play.fill", accessibilityDescription: label)?
            .withSymbolConfiguration(Self.symbolConfiguration)
        playButton.setAccessibilityLabel(label)
        timeLabel.stringValue = "\(Self.minutesAndSeconds(elapsed)) / \(Self.minutesAndSeconds(total))"
    }

    func update(canUndo: Bool, canRedo: Bool) {
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
    }

    func update(hasCamera: Bool) {
        cameraButton.isEnabled = hasCamera
        cameraButton.toolTip = hasCamera ? "Camera" : "This recording has no camera"
    }

    func update(showingCamera: Bool, showingCursor: Bool) {
        cameraButton.state = showingCamera ? .on : .off
        cursorButton.state = showingCursor ? .on : .off
    }

    func update(hasCursor: Bool) {
        cursorButton.isEnabled = hasCursor
        cursorButton.toolTip = hasCursor ? "Cursor" : "This recording has no cursor"
    }

    private static func iconButton(_ symbol: String, _ label: String) -> GlassButton {
        let button = GlassButton()
        button.title = ""
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(symbolConfiguration)
        button.setAccessibilityLabel(label)
        button.toolTip = label
        return button
    }

    private static func minutesAndSeconds(_ seconds: Double) -> String {
        let whole = Int(max(seconds, 0))
        return String(format: "%02d:%02d", whole / 60, whole % 60)
    }

    @objc private func playPause() { onPlayPause() }
    @objc private func save() { onSave() }
    @objc private func undo() { onUndo() }
    @objc private func redo() { onRedo() }
    @objc private func autoZoom() { onAutoZoom() }
    @objc private func addZoom() { onAddZoom() }
    @objc private func camera() { onCamera() }
    @objc private func cursor() { onCursor() }
}
