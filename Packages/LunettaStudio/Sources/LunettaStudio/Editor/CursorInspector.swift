import AppKit
import LunettaCore
import LunettaUI

final class CursorInspector: NSView {
    private static let effects: [(label: String, effect: CursorClickEffect)] = [("None", .none), ("Pulse", .pulse), ("Shrink", .shrink)]

    var onShow: (Bool) -> Void = { _ in }
    var onSize: (Double) -> Void = { _ in }
    var onSmoothing: (Double) -> Void = { _ in }
    var onHidesWhenIdle: (Bool) -> Void = { _ in }
    var onClickEffect: (CursorClickEffect) -> Void = { _ in }
    var onGestureBegan: () -> Void = {}
    var onGestureEnded: () -> Void = {}

    let showSwitch = InspectorForm.toggle("Show cursor")
    let sizeSlider = TrackingSlider()
    let smoothnessSlider = TrackingSlider()
    let effectPopUp = NSPopUpButton()
    let idleSwitch = InspectorForm.toggle("Hide when still")

    init() {
        super.init(frame: .zero)
        effectPopUp.addItems(withTitles: Self.effects.map(\.label))
        effectPopUp.controlSize = .small
        effectPopUp.setAccessibilityLabel("Click effect")
        sizeSlider.minValue = 1
        sizeSlider.maxValue = CursorStyle.sizeLimit
        smoothnessSlider.minValue = 0
        smoothnessSlider.maxValue = 1
        for (slider, label) in [(sizeSlider, "Cursor size"), (smoothnessSlider, "Cursor smoothness")] {
            slider.isContinuous = true
            slider.controlSize = .small
            slider.setAccessibilityLabel(label)
            slider.onTrackingBegan = { [weak self] in self?.onGestureBegan() }
            slider.onTrackingEnded = { [weak self] in self?.onGestureEnded() }
        }
        for (control, action) in [
            (showSwitch, #selector(showChanged)), (sizeSlider, #selector(sizeChanged)), (smoothnessSlider, #selector(smoothingChanged)),
            (effectPopUp, #selector(effectChanged)), (idleSwitch, #selector(idleChanged)),
        ] as [(NSControl, Selector)] {
            control.target = self
            control.action = action
        }

        InspectorForm.install([
            InspectorForm.header("Cursor", trailing: showSwitch),
            InspectorForm.row("Size", sizeSlider),
            InspectorForm.row("Smoothness", smoothnessSlider),
            InspectorForm.row("Click effect", effectPopUp),
            InspectorForm.toggleRow("Hide when still", idleSwitch),
        ], in: self, width: ZoomInspector.width)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CursorInspector is built in code")
    }

    func show(_ style: CursorStyle) {
        showSwitch.state = style.visible ? .on : .off
        if !sizeSlider.isTracking { sizeSlider.doubleValue = style.size }
        if !smoothnessSlider.isTracking { smoothnessSlider.doubleValue = style.smoothing }
        effectPopUp.selectItem(at: Self.effects.firstIndex { $0.effect == style.clickEffect } ?? 0)
        idleSwitch.state = style.hidesWhenIdle ? .on : .off
    }

    @objc private func showChanged() {
        onShow(showSwitch.state == .on)
    }

    @objc private func sizeChanged() {
        onSize(sizeSlider.doubleValue)
    }

    @objc private func smoothingChanged() {
        onSmoothing(smoothnessSlider.doubleValue)
    }

    @objc private func effectChanged() {
        onClickEffect(Self.effects[max(effectPopUp.indexOfSelectedItem, 0)].effect)
    }

    @objc private func idleChanged() {
        onHidesWhenIdle(idleSwitch.state == .on)
    }
}
