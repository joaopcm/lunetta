import AppKit
import LunettaUI

final class TransportBar: NSView {
    private static let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)

    var onPlayPause: () -> Void = {}
    var onSave: () -> Void = {}

    let playButton = GlassButton()
    let saveButton = GlassButton()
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
        update(isPlaying: false, elapsed: 0, total: 0)

        let dock = NSStackView(views: [
            Glass.toolbar([playButton, timeLabel], blending: .withinWindow),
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

    private static func minutesAndSeconds(_ seconds: Double) -> String {
        let whole = Int(max(seconds, 0))
        return String(format: "%02d:%02d", whole / 60, whole % 60)
    }

    @objc private func playPause() { onPlayPause() }
    @objc private func save() { onSave() }
}
