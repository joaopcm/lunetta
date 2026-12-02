import AppKit
import LunettaCore
import LunettaUI

final class CameraInspector: NSView {
    private static let shapes: [(symbol: String, label: String, shape: CameraShape)] = [
        ("circle", "Circle", .circle),
        ("square", "Rounded Square", .roundedSquare),
        ("rectangle", "Rounded Rectangle", .roundedRectangle),
    ]

    var onShow: (Bool) -> Void = { _ in }
    var onShape: (CameraShape) -> Void = { _ in }
    var onSize: (Double) -> Void = { _ in }
    var onBorder: (Bool) -> Void = { _ in }
    var onMirror: (Bool) -> Void = { _ in }
    var onUseRecordedPosition: () -> Void = {}
    var onGestureBegan: () -> Void = {}
    var onGestureEnded: () -> Void = {}

    let showSwitch = InspectorForm.toggle("Show camera")
    let shapeControl = NSSegmentedControl()
    let sizeSlider = TrackingSlider()
    let useRecordedButton = NSButton()
    let borderSwitch = InspectorForm.toggle("Border")
    let mirrorSwitch = InspectorForm.toggle("Mirror")

    init() {
        super.init(frame: .zero)
        shapeControl.segmentCount = Self.shapes.count
        shapeControl.trackingMode = .selectOne
        shapeControl.segmentDistribution = .fillEqually
        shapeControl.controlSize = .small
        for (index, shape) in Self.shapes.enumerated() {
            shapeControl.setImage(NSImage(systemSymbolName: shape.symbol, accessibilityDescription: shape.label), forSegment: index)
            shapeControl.setToolTip(shape.label, forSegment: index)
        }
        sizeSlider.isContinuous = true
        sizeSlider.controlSize = .small
        sizeSlider.setAccessibilityLabel("Camera size")
        sizeSlider.onTrackingBegan = { [weak self] in self?.onGestureBegan() }
        sizeSlider.onTrackingEnded = { [weak self] in self?.onGestureEnded() }
        useRecordedButton.isBordered = false
        useRecordedButton.imagePosition = .imageOnly
        useRecordedButton.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "Use Recorded Position")?
            .withSymbolConfiguration(.init(pointSize: NSFont.smallSystemFontSize, weight: .medium))
        useRecordedButton.contentTintColor = .secondaryLabelColor
        useRecordedButton.toolTip = "Use Recorded Position"
        useRecordedButton.setAccessibilityLabel("Use Recorded Position")
        useRecordedButton.setContentHuggingPriority(.required, for: .horizontal)
        for (control, action) in [
            (showSwitch, #selector(showChanged)), (shapeControl, #selector(shapeChanged)), (sizeSlider, #selector(sizeChanged)),
            (useRecordedButton, #selector(useRecorded)), (borderSwitch, #selector(borderChanged)), (mirrorSwitch, #selector(mirrorChanged)),
        ] as [(NSControl, Selector)] {
            control.target = self
            control.action = action
        }

        let sizeControls = NSStackView(views: [sizeSlider, useRecordedButton])
        sizeControls.spacing = 4
        sizeControls.setHuggingPriority(.defaultLow, for: .horizontal)
        InspectorForm.install([
            InspectorForm.header("Camera", trailing: showSwitch),
            InspectorForm.row("Shape", shapeControl),
            InspectorForm.row("Size", sizeControls),
            InspectorForm.toggleRow("Border", borderSwitch),
            InspectorForm.toggleRow("Mirror", mirrorSwitch),
        ], in: self, width: ZoomInspector.width)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CameraInspector is built in code")
    }

    func show(layout: CameraLayout, show: Bool, mirrored: Bool, height: Double, range: ClosedRange<Double>) {
        showSwitch.state = show ? .on : .off
        shapeControl.selectedSegment = Self.shapes.firstIndex { $0.shape == layout.shape } ?? 0
        sizeSlider.minValue = range.lowerBound
        sizeSlider.maxValue = range.upperBound
        sizeSlider.isEnabled = range.lowerBound < range.upperBound
        if !sizeSlider.isTracking { sizeSlider.doubleValue = height }
        useRecordedButton.isEnabled = layout.placement != nil
        borderSwitch.state = layout.border ? .on : .off
        mirrorSwitch.state = mirrored ? .on : .off
    }

    @objc private func showChanged() {
        onShow(showSwitch.state == .on)
    }

    @objc private func shapeChanged() {
        onShape(Self.shapes[max(shapeControl.selectedSegment, 0)].shape)
    }

    @objc private func sizeChanged() {
        onSize(sizeSlider.doubleValue)
    }

    @objc private func useRecorded() {
        onUseRecordedPosition()
    }

    @objc private func borderChanged() {
        onBorder(borderSwitch.state == .on)
    }

    @objc private func mirrorChanged() {
        onMirror(mirrorSwitch.state == .on)
    }
}
