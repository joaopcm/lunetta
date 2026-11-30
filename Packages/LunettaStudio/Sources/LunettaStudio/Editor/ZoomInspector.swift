import AppKit
import LunettaCore
import LunettaUI

final class ZoomInspector: NSView {
    static let width: CGFloat = 220
    private static let padding: CGFloat = 12
    private static let cornerRadius: CGFloat = 16
    private static let follows: [(title: String, follow: ZoomFollow)] = [("Locked, then pans", .lockedThenPans), ("Locked", .locked)]

    var onLevel: (Double) -> Void = { _ in }
    var onFollow: (ZoomFollow) -> Void = { _ in }
    var onApplyToAll: () -> Void = {}
    var onGestureBegan: () -> Void = {}
    var onGestureEnded: () -> Void = {}

    let levelSlider = TrackingSlider()
    let levelLabel = NSTextField(labelWithString: "")
    let followPopUp = NSPopUpButton()
    let applyToAllButton = NSButton(title: "Apply to All", target: nil, action: nil)
    let losslessTick = NSView()
    private let headroom: Double

    init(headroom: Double) {
        self.headroom = headroom
        super.init(frame: .zero)
        levelSlider.minValue = ZoomLevels.range.lowerBound
        levelSlider.maxValue = ZoomLevels.range.upperBound
        levelSlider.isContinuous = true
        levelSlider.controlSize = .small
        levelSlider.target = self
        levelSlider.action = #selector(levelChanged)
        levelSlider.setAccessibilityLabel("Zoom level")
        levelSlider.onTrackingBegan = { [weak self] in self?.onGestureBegan() }
        levelSlider.onTrackingEnded = { [weak self] in self?.onGestureEnded() }
        levelLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        levelLabel.alignment = .right
        followPopUp.addItems(withTitles: Self.follows.map(\.title))
        followPopUp.controlSize = .small
        followPopUp.target = self
        followPopUp.action = #selector(followChanged)
        applyToAllButton.controlSize = .small
        applyToAllButton.target = self
        applyToAllButton.action = #selector(applyToAll)

        losslessTick.wantsLayer = true
        losslessTick.layer?.backgroundColor = NSColor.secondaryLabelColor.cgColor
        losslessTick.isHidden = !ZoomLevels.range.contains(headroom)
        losslessTick.toolTip = "Up to \(ZoomLaneView.label(for: (headroom * 100).rounded(.down) / 100)) stays sharp"
        levelSlider.addSubview(losslessTick)

        let title = NSTextField(labelWithString: "Zoom")
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let levelRow = NSStackView(views: [levelSlider, levelLabel])
        levelLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let stack = NSStackView(views: [title, levelRow, followPopUp, applyToAllButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: Self.padding, left: Self.padding, bottom: Self.padding, right: Self.padding)
        levelRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Self.padding).isActive = true
        followPopUp.widthAnchor.constraint(equalTo: levelRow.widthAnchor).isActive = true
        let surface = Glass.surface(holding: stack, cornerRadius: Self.cornerRadius, blending: .withinWindow)
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: Self.width),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ZoomInspector is built in code")
    }

    func show(_ zooms: [ZoomSegment]) {
        guard let first = zooms.first else { return }
        if !levelSlider.isTracking { levelSlider.doubleValue = first.level }
        levelLabel.stringValue = ZoomLaneView.label(for: first.level)
        followPopUp.selectItem(at: Self.follows.firstIndex { $0.follow == first.follow } ?? 0)
    }

    override func layout() {
        super.layout()
        let knob = (levelSlider.cell as? NSSliderCell)?.knobThickness ?? 0
        let fraction = (headroom - levelSlider.minValue) / (levelSlider.maxValue - levelSlider.minValue)
        let x = knob / 2 + CGFloat(fraction) * (levelSlider.bounds.width - knob)
        losslessTick.frame = CGRect(x: x.rounded() - 0.5, y: 0, width: 1, height: 4)
    }

    @objc private func levelChanged() {
        let level = (levelSlider.doubleValue * 20).rounded() / 20
        levelLabel.stringValue = ZoomLaneView.label(for: level)
        onLevel(level)
    }

    @objc private func followChanged() {
        onFollow(Self.follows[max(followPopUp.indexOfSelectedItem, 0)].follow)
    }

    @objc private func applyToAll() {
        onApplyToAll()
    }
}

final class TrackingSlider: NSSlider {
    var onTrackingBegan: () -> Void = {}
    var onTrackingEnded: () -> Void = {}
    private(set) var isTracking = false

    override func mouseDown(with event: NSEvent) {
        isTracking = true
        onTrackingBegan()
        super.mouseDown(with: event)
        isTracking = false
        onTrackingEnded()
    }
}
