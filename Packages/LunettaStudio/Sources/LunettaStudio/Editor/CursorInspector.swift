import AppKit
import LunettaCore
import LunettaUI

final class CursorInspector: NSView {
    private static let padding: CGFloat = 12
    private static let cornerRadius: CGFloat = 16
    private static let labelWidth: CGFloat = 76
    private static let effects: [(label: String, effect: CursorClickEffect)] = [("None", .none), ("Pulse", .pulse), ("Shrink", .shrink)]
    static let cantGrowToolTip = "This recording's cursor can't get bigger without blurring"

    var onShow: (Bool) -> Void = { _ in }
    var onSize: (Double) -> Void = { _ in }
    var onSmoothing: (Double) -> Void = { _ in }
    var onHidesWhenIdle: (Bool) -> Void = { _ in }
    var onClickEffect: (CursorClickEffect) -> Void = { _ in }
    var onGestureBegan: () -> Void = {}
    var onGestureEnded: () -> Void = {}

    let showCheckbox = NSButton(checkboxWithTitle: "Show", target: nil, action: nil)
    let sizeSlider = TrackingSlider()
    let smoothnessSlider = TrackingSlider()
    let idleCheckbox = NSButton(checkboxWithTitle: "Hide when still", target: nil, action: nil)
    let effectControl = NSSegmentedControl()

    init() {
        super.init(frame: .zero)
        effectControl.segmentCount = Self.effects.count
        effectControl.trackingMode = .selectOne
        effectControl.controlSize = .small
        for (index, effect) in Self.effects.enumerated() {
            effectControl.setLabel(effect.label, forSegment: index)
        }
        effectControl.setAccessibilityLabel("Click effect")
        smoothnessSlider.minValue = 0
        smoothnessSlider.maxValue = 1
        for (slider, label) in [(sizeSlider, "Cursor size"), (smoothnessSlider, "Cursor smoothness")] {
            slider.isContinuous = true
            slider.controlSize = .small
            slider.setAccessibilityLabel(label)
            slider.onTrackingBegan = { [weak self] in self?.onGestureBegan() }
            slider.onTrackingEnded = { [weak self] in self?.onGestureEnded() }
        }
        for control in [showCheckbox, idleCheckbox] {
            control.controlSize = .small
        }
        for (control, action) in [
            (showCheckbox, #selector(showChanged)), (sizeSlider, #selector(sizeChanged)), (smoothnessSlider, #selector(smoothingChanged)),
            (idleCheckbox, #selector(idleChanged)), (effectControl, #selector(effectChanged)),
        ] as [(NSControl, Selector)] {
            control.target = self
            control.action = action
        }

        let title = NSTextField(labelWithString: "Cursor")
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let titleRow = NSStackView(views: [title, NSView(), showCheckbox])
        let sizeRow = Self.row("Size", sizeSlider)
        let smoothnessRow = Self.row("Smoothness", smoothnessSlider)
        let stack = NSStackView(views: [titleRow, sizeRow, smoothnessRow, idleCheckbox, effectControl])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: Self.padding, left: Self.padding, bottom: Self.padding, right: Self.padding)
        for row in [titleRow, sizeRow, smoothnessRow, effectControl] as [NSView] {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Self.padding).isActive = true
        }
        let surface = Glass.surface(holding: stack, cornerRadius: Self.cornerRadius, blending: .withinWindow)
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: ZoomInspector.width),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CursorInspector is built in code")
    }

    func show(_ style: CursorStyle, sizeRange: ClosedRange<Double>) {
        showCheckbox.state = style.visible ? .on : .off
        sizeSlider.minValue = sizeRange.lowerBound
        sizeSlider.maxValue = sizeRange.upperBound
        let canGrow = sizeRange.lowerBound < sizeRange.upperBound
        sizeSlider.isEnabled = canGrow
        sizeSlider.toolTip = canGrow ? nil : Self.cantGrowToolTip
        if !sizeSlider.isTracking { sizeSlider.doubleValue = style.size }
        if !smoothnessSlider.isTracking { smoothnessSlider.doubleValue = style.smoothing }
        idleCheckbox.state = style.hidesWhenIdle ? .on : .off
        effectControl.selectedSegment = Self.effects.firstIndex { $0.effect == style.clickEffect } ?? 0
    }

    private static func row(_ name: String, _ slider: NSSlider) -> NSStackView {
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
        return NSStackView(views: [label, slider])
    }

    @objc private func showChanged() {
        onShow(showCheckbox.state == .on)
    }

    @objc private func sizeChanged() {
        onSize(sizeSlider.doubleValue)
    }

    @objc private func smoothingChanged() {
        onSmoothing(smoothnessSlider.doubleValue)
    }

    @objc private func idleChanged() {
        onHidesWhenIdle(idleCheckbox.state == .on)
    }

    @objc private func effectChanged() {
        onClickEffect(Self.effects[max(effectControl.selectedSegment, 0)].effect)
    }
}
