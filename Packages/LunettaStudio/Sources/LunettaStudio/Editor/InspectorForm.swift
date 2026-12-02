import AppKit
import LunettaUI

@MainActor
enum InspectorForm {
    private static let padding: CGFloat = 12
    private static let cornerRadius: CGFloat = 16
    private static let rowSpacing: CGFloat = 10
    private static let nameWidth: CGFloat = 70

    static func toggle(_ accessibilityLabel: String) -> NSSwitch {
        let toggle = NSSwitch()
        toggle.controlSize = .small
        toggle.setAccessibilityLabel(accessibilityLabel)
        return toggle
    }

    static func header(_ title: String, trailing: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return NSStackView(views: [label, trailing])
    }

    static func row(_ name: String, _ control: NSView) -> NSStackView {
        let label = nameLabel(name)
        label.widthAnchor.constraint(equalToConstant: nameWidth).isActive = true
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return NSStackView(views: [label, control])
    }

    static func toggleRow(_ name: String, _ toggle: NSSwitch) -> NSStackView {
        let label = nameLabel(name)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return NSStackView(views: [label, toggle])
    }

    static func trailing(_ view: NSView) -> NSStackView {
        let row = NSStackView()
        row.addView(view, in: .trailing)
        return row
    }

    static func install(_ rows: [NSView], in panel: NSView, width: CGFloat) {
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = rowSpacing
        stack.edgeInsets = NSEdgeInsets(top: padding, left: padding, bottom: padding, right: padding)
        for row in rows {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * padding).isActive = true
        }
        let surface = Glass.surface(holding: stack, cornerRadius: cornerRadius, blending: .withinWindow)
        surface.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            surface.topAnchor.constraint(equalTo: panel.topAnchor),
            surface.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            panel.widthAnchor.constraint(equalToConstant: width),
        ])
    }

    private static func nameLabel(_ name: String) -> NSTextField {
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return label
    }
}
