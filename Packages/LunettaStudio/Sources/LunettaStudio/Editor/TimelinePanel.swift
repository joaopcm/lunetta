import AppKit
import LunettaUI

final class TimelinePanel: NSView {
    static let laneHeight: CGFloat = 44
    static let padding: CGFloat = 8
    static let cornerRadius: CGFloat = 16
    private static let laneSpacing: CGFloat = 4

    init(lanes: [NSView]) {
        super.init(frame: .zero)
        let stack = NSStackView(views: lanes)
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = Self.laneSpacing
        stack.edgeInsets = NSEdgeInsets(top: Self.padding, left: Self.padding, bottom: Self.padding, right: Self.padding)
        for lane in lanes {
            lane.heightAnchor.constraint(equalToConstant: Self.laneHeight).isActive = true
        }
        let surface = Glass.surface(holding: stack, cornerRadius: Self.cornerRadius, blending: .withinWindow)
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: Self.height(laneCount: lanes.count)),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TimelinePanel is built in code")
    }

    static func height(laneCount: Int) -> CGFloat {
        CGFloat(laneCount) * laneHeight + CGFloat(max(laneCount - 1, 0)) * laneSpacing + 2 * padding
    }
}
