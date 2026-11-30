import AppKit

final class TransportBar: NSView {
    private static let horizontalInset: CGFloat = 12

    var onPlayPause: () -> Void = {}
    var onSave: () -> Void = {}
    var onCancel: () -> Void = {}

    private let playButton = NSButton()
    private let timeLabel = NSTextField(labelWithString: "")
    private lazy var saveButton = NSButton(title: "Save", target: self, action: #selector(save))
    private lazy var cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancel))

    var timeText: String { timeLabel.stringValue }

    override init(frame: NSRect) {
        super.init(frame: frame)
        playButton.bezelStyle = .accessoryBarAction
        playButton.isBordered = false
        playButton.target = self
        playButton.action = #selector(playPause)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        timeLabel.textColor = .secondaryLabelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [playButton, timeLabel, spacer, cancelButton, saveButton])
        row.orientation = .horizontal
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInset),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        update(isPlaying: false, elapsed: 0, total: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TransportBar is built in code")
    }

    func update(isPlaying: Bool, elapsed: Double, total: Double) {
        let symbol = isPlaying ? "pause.fill" : "play.fill"
        playButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: isPlaying ? "Pause" : "Play")
        timeLabel.stringValue = "\(Self.minutesAndSeconds(elapsed)) / \(Self.minutesAndSeconds(total))"
    }

    private static func minutesAndSeconds(_ seconds: Double) -> String {
        let whole = Int(max(seconds, 0))
        return String(format: "%02d:%02d", whole / 60, whole % 60)
    }

    @objc private func playPause() { onPlayPause() }
    @objc private func save() { onSave() }
    @objc private func cancel() { onCancel() }
}
