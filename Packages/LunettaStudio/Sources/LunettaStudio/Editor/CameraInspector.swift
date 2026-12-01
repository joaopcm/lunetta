import AppKit
import LunettaCore
import LunettaUI

final class CameraInspector: NSView {
    private static let padding: CGFloat = 12
    private static let cornerRadius: CGFloat = 16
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

    let showCheckbox = NSButton(checkboxWithTitle: "Show", target: nil, action: nil)
    let shapeControl = NSSegmentedControl()
    let sizeSlider = TrackingSlider()
    let borderCheckbox = NSButton(checkboxWithTitle: "Border", target: nil, action: nil)
    let mirrorCheckbox = NSButton(checkboxWithTitle: "Mirror", target: nil, action: nil)
    let useRecordedButton = NSButton(title: "Use Recorded Position", target: nil, action: nil)

    init() {
        super.init(frame: .zero)
        shapeControl.segmentCount = Self.shapes.count
        shapeControl.trackingMode = .selectOne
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
        useRecordedButton.controlSize = .small
        for control in [showCheckbox, borderCheckbox, mirrorCheckbox] {
            control.controlSize = .small
        }
        for (control, action) in [
            (showCheckbox, #selector(showChanged)), (shapeControl, #selector(shapeChanged)), (sizeSlider, #selector(sizeChanged)),
            (borderCheckbox, #selector(borderChanged)), (mirrorCheckbox, #selector(mirrorChanged)), (useRecordedButton, #selector(useRecorded)),
        ] as [(NSControl, Selector)] {
            control.target = self
            control.action = action
        }

        let title = NSTextField(labelWithString: "Camera")
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let titleRow = NSStackView(views: [title, NSView(), showCheckbox])
        let toggles = NSStackView(views: [borderCheckbox, mirrorCheckbox])
        toggles.spacing = 16
        let stack = NSStackView(views: [titleRow, shapeControl, sizeSlider, toggles, useRecordedButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: Self.padding, left: Self.padding, bottom: Self.padding, right: Self.padding)
        for row in [titleRow, shapeControl, sizeSlider] as [NSView] {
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
        fatalError("CameraInspector is built in code")
    }

    func show(layout: CameraLayout, show: Bool, mirrored: Bool, height: Double, range: ClosedRange<Double>) {
        showCheckbox.state = show ? .on : .off
        shapeControl.selectedSegment = Self.shapes.firstIndex { $0.shape == layout.shape } ?? 0
        sizeSlider.minValue = range.lowerBound
        sizeSlider.maxValue = range.upperBound
        sizeSlider.isEnabled = range.lowerBound < range.upperBound
        if !sizeSlider.isTracking { sizeSlider.doubleValue = height }
        borderCheckbox.state = layout.border ? .on : .off
        mirrorCheckbox.state = mirrored ? .on : .off
        useRecordedButton.isEnabled = layout.placement != nil
    }

    @objc private func showChanged() {
        onShow(showCheckbox.state == .on)
    }

    @objc private func shapeChanged() {
        onShape(Self.shapes[max(shapeControl.selectedSegment, 0)].shape)
    }

    @objc private func sizeChanged() {
        onSize(sizeSlider.doubleValue)
    }

    @objc private func borderChanged() {
        onBorder(borderCheckbox.state == .on)
    }

    @objc private func mirrorChanged() {
        onMirror(mirrorCheckbox.state == .on)
    }

    @objc private func useRecorded() {
        onUseRecordedPosition()
    }
}
