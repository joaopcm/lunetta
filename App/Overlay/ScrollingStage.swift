import AppKit
import KeyboardShortcuts
import LunettaCapture
import LunettaCore
import LunettaUI

/// An outline the pointer goes through, so the page under the area keeps scrolling; a live thumbnail of the capture
/// outside the area's bottom-right corner; and Done and Cancel under the area. None of them takes the keyboard from
/// that page.
@MainActor
final class ScrollingStage: ScrollStaging {
    /// The quick-access thumbnail's narrowest width (`LunettaSettings.thumbnailWidthRange`): the card that follows the
    /// capture is never smaller than this one.
    static let thumbnailWidth = CGFloat(LunettaSettings.thumbnailWidthRange.lowerBound)

    private(set) var windows: [NSWindow] = []
    private(set) var heightText = ""
    private(set) var isLostOverlap = false
    private var controls: ScrollingControlsView?
    private var controlsPanel: NSWindow?
    private var thumbnail: ScrollingThumbnailView?
    private var thumbnailPanel: NSWindow?
    private var area: CGRect = .zero
    private var visibleFrame: CGRect = .zero
    private var scale: CGFloat = 1
    private var side = ScrollingThumbnailGeometry.Side.right
    private var maxThumbnailHeight: CGFloat = 0
    private var outcome: ScrollStageDecision? = .cancelled
    private var waiting: CheckedContinuation<ScrollStageDecision, Never>?

    var thumbnailPixelSize: (width: Int, maxHeight: Int) {
        let inset = 2 * ScrollingThumbnailView.inset
        return (Int(((Self.thumbnailWidth - inset) * scale).rounded()), Int(((maxThumbnailHeight - inset) * scale).rounded()))
    }

    static func heightLabel(pixels: Int, scale: CGFloat) -> String {
        "\(Int((CGFloat(pixels) / scale).rounded())) pt"
    }

    func prepare(_ area: CGRect, on display: DisplayInfo) {
        if outcome == nil { decide(.cancelled) }
        outcome = nil
        self.area = area
        scale = display.scale
        visibleFrame = NSScreen.screens.first { $0.frame == display.frame }?.visibleFrame ?? display.frame
        heightText = Self.heightLabel(pixels: Int((area.height * scale).rounded()), scale: scale)
        isLostOverlap = false
        let gap = ScrollingControlsView.gap
        side = ScrollingThumbnailGeometry.side(width: Self.thumbnailWidth, area: area, visible: visibleFrame, gap: gap)
        maxThumbnailHeight = ScrollingThumbnailGeometry.maxHeight(side: side, area: area, visible: visibleFrame, gap: gap)

        let controls = ScrollingControlsView(
            onFinish: { [weak self] in self?.finish() },
            onCancel: { [weak self] in self?.cancel() }
        )
        controls.render(height: heightText)
        let thumbnail = ScrollingThumbnailView()
        let outline = StageOutlineWindow(frame: display.frame, area: area, scale: display.scale)
        // On screen from the start, but clear: the stream leaves out only the chrome windows that are up when it starts.
        let thumbnailPanel = ScrollingStagePanel(content: thumbnail)
        thumbnailPanel.ignoresMouseEvents = true
        thumbnailPanel.hasShadow = true
        thumbnailPanel.alphaValue = 0
        let controlsPanel = ScrollingStagePanel(content: controls)
        self.controls = controls
        self.controlsPanel = controlsPanel
        self.thumbnail = thumbnail
        self.thumbnailPanel = thumbnailPanel
        windows = [outline, thumbnailPanel, controlsPanel]
        placeControls()
        place(thumbnailPanel, size: ScrollingThumbnailView.cardSize(image: .zero))
        outline.orderFrontRegardless()
        thumbnailPanel.orderFrontRegardless()
        controlsPanel.orderFrontRegardless()
        KeyboardShortcuts.onKeyDown(for: .finishScrollingCapture) { [weak self] in self?.finish() }
        KeyboardShortcuts.onKeyDown(for: .cancelScrollingCapture) { [weak self] in self?.cancel() }
    }

    func decision() async -> ScrollStageDecision {
        if let outcome { return outcome }
        return await withCheckedContinuation { waiting = $0 }
    }

    func show(_ update: StitchUpdate, thumbnail image: CGImage?) {
        guard outcome == nil, let controls, let thumbnail, let thumbnailPanel else { return }
        let height = Self.heightLabel(pixels: update.height, scale: scale)
        let labelResized = height.count != heightText.count
        heightText = height
        controls.render(height: height)
        if labelResized { placeControls() }

        isLostOverlap = update.state == .lostOverlap
        thumbnail.dim(isLostOverlap)
        guard let image else { return }
        let isFirst = !thumbnail.hasImage
        let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        thumbnail.show(image, size: size, scale: scale, cropped: image.height >= thumbnailPixelSize.maxHeight)
        place(thumbnailPanel, size: ScrollingThumbnailView.cardSize(image: size))
        if isFirst { thumbnail.appear(in: thumbnailPanel, growingFrom: side == .right ? .minXEdge : .maxXEdge) }
    }

    func dismiss() {
        decide(.cancelled)
    }

    func finish() {
        decide(.done)
    }

    func cancel() {
        decide(.cancelled)
    }

    private func placeControls() {
        guard let controls, let controlsPanel else { return }
        let size = Glass.fittingSize(of: controls.surface)
        let frame = RecordingGeometry.controlBarFrame(size: size, region: area, visible: visibleFrame, gap: ScrollingControlsView.gap)
        controlsPanel.setFrame(frame, display: true)
    }

    private func place(_ panel: NSWindow, size: CGSize) {
        let frame = ScrollingThumbnailGeometry.frame(size: size, side: side, area: area, visible: visibleFrame, gap: ScrollingControlsView.gap)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    /// Windows go out here, before `decision()` returns: Done before the first frame takes an area capture right
    /// away, and `CaptureChrome` only hides windows that still exist.
    private func decide(_ decision: ScrollStageDecision) {
        guard outcome == nil else { return }
        outcome = decision
        KeyboardShortcuts.removeHandler(for: .finishScrollingCapture)
        KeyboardShortcuts.removeHandler(for: .cancelScrollingCapture)
        for window in windows { window.orderOut(nil) }
        windows = []
        controls = nil
        controlsPanel = nil
        thumbnail = nil
        thumbnailPanel = nil
        let waiting = waiting
        self.waiting = nil
        waiting?.resume(returning: decision)
    }
}

private final class StageOutlineWindow: NSWindow {
    convenience init(frame: CGRect, area: CGRect, scale: CGFloat) {
        self.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        CaptureChrome.mark(self)
        level = ScrollingStagePanel.stageLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        animationBehavior = .none
        isReleasedWhenClosed = false
        contentView = StageOutlineView(size: frame.size, hole: area.offsetBy(dx: -frame.minX, dy: -frame.minY), scale: scale)
        setFrame(frame, display: false)
    }
}

/// The recording stage's dim and edge (`RecordingStageView`), without its grips: a scrolling area can't change.
private final class StageOutlineView: NSView {
    init(size: CGSize, hole: CGRect, scale: CGFloat) {
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        let dim = CAShapeLayer()
        let shade = CGMutablePath()
        shade.addRect(bounds)
        shade.addRect(hole)
        dim.path = shade
        dim.fillRule = .evenOdd
        dim.fillColor = NSColor.black.withAlphaComponent(0.45).cgColor
        let edge = CAShapeLayer()
        edge.path = CGPath(rect: hole.insetBy(dx: -0.5, dy: -0.5), transform: nil)
        edge.fillColor = nil
        edge.strokeColor = NSColor.white.withAlphaComponent(0.6).cgColor
        edge.lineWidth = 1
        for layer in [dim, edge] {
            layer.frame = bounds
            layer.contentsScale = scale
            self.layer?.addSublayer(layer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

private final class ScrollingStagePanel: NSPanel {
    /// The recording stage's level (`StagePanel`).
    static let stageLevel = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)

    convenience init(content: NSView) {
        self.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        CaptureChrome.mark(self)
        level = Self.stageLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isReleasedWhenClosed = false
        contentView = content
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The capture so far, newest rows at the bottom, in the quick-access card's frame (`ThumbnailView`): glass with the
/// image inset in it. When the capture outgrows the card, the oldest rows fade out at its top.
private final class ScrollingThumbnailView: NSView {
    /// The quick-access card's rim (`ThumbnailView.inset`).
    static let inset: CGFloat = 5
    /// Smaller than the quick-access card's 18 pt, for a card about half its size.
    private static let cornerRadius: CGFloat = 14
    /// About two lines of 13 pt text: enough to read as "more above", not enough to hide the newest rows.
    private static let fade: CGFloat = 32
    private static let lostOverlapAlpha: CGFloat = 0.45

    static func cardSize(image: CGSize) -> CGSize {
        CGSize(width: image.width + 2 * inset, height: image.height + 2 * inset)
    }

    private let background: NSView
    private let well = NSView()
    private let imageLayer = CALayer()
    private let fadeMask = CAGradientLayer()
    private(set) var hasImage = false

    init() {
        background = Glass.background(cornerRadius: Self.cornerRadius)
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Scrolling capture so far")
        setAccessibilityIdentifier(AccessibilityID.scrollingStageThumbnail)

        background.autoresizingMask = [.width, .height]
        addSubview(background)
        well.wantsLayer = true
        well.layer?.cornerRadius = Self.cornerRadius - Self.inset
        well.layer?.cornerCurve = .continuous
        well.layer?.masksToBounds = true
        well.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
        addSubview(well)
        imageLayer.contentsGravity = .resize
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        well.layer?.addSublayer(imageLayer)
        // Layer coordinates run up from the bottom: clear at the top edge, opaque a fade's height below it.
        fadeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
        fadeMask.startPoint = CGPoint(x: 0.5, y: 1)
        fadeMask.actions = ["bounds": NSNull(), "position": NSNull(), "endPoint": NSNull()]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        background.frame = bounds
        well.frame = bounds.insetBy(dx: Self.inset, dy: Self.inset)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = well.bounds
        fadeMask.frame = imageLayer.bounds
        fadeMask.endPoint = CGPoint(x: 0.5, y: 1 - min(1, Self.fade / max(well.bounds.height, 1)))
        CATransaction.commit()
    }

    func show(_ image: CGImage, size: CGSize, scale: CGFloat, cropped: Bool) {
        hasImage = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contentsScale = scale
        imageLayer.contents = image
        imageLayer.mask = cropped ? fadeMask : nil
        CATransaction.commit()
        setAccessibilityValue("\(Int(size.width)) by \(Int(size.height)) points shown")
        needsLayout = true
    }

    /// Lost overlap greys the card out until the page scrolls back to where it matched: the card stops growing either
    /// way, and this says why without a message to read.
    func dim(_ dimmed: Bool) {
        let alpha = dimmed ? Self.lostOverlapAlpha : 1
        guard well.alphaValue != alpha else { return }
        setAccessibilityHelp(dimmed ? "Lost the overlap. Scroll back to where the capture left off." : nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = OverlayStyle.exitDuration
            context.timingFunction = ThumbnailPresenter.easeOut
            well.animator().alphaValue = alpha
        }
    }

    /// Fades in and grows out of the corner nearest the area, the way the quick-access card comes in: a material
    /// arriving, not a box popping up. Reduce Motion keeps only the fade.
    func appear(in panel: NSWindow, growingFrom edge: NSRectEdge) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = OverlayStyle.enterDuration
            context.timingFunction = ThumbnailPresenter.easeOut
            panel.animator().alphaValue = 1
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer else { return }
        let start: CGFloat = 0.94
        let anchor = CGPoint(x: layer.anchorPoint.x * layer.bounds.width, y: layer.anchorPoint.y * layer.bounds.height)
        let corner = CGPoint(x: edge == .minXEdge ? 0 : layer.bounds.width, y: 0)
        let grow = CABasicAnimation(keyPath: "transform")
        grow.fromValue = CATransform3DConcat(
            CATransform3DMakeScale(start, start, 1),
            CATransform3DMakeTranslation((corner.x - anchor.x) * (1 - start), (corner.y - anchor.y) * (1 - start), 0)
        )
        grow.toValue = CATransform3DIdentity
        grow.duration = OverlayStyle.enterDuration
        grow.timingFunction = ThumbnailPresenter.easeOut
        layer.add(grow, forKey: "appear")
    }
}

private final class ScrollingControlsView: NSView {
    /// The recording stage's gap between the area and its toolbar (`RecordingStageView.gap`).
    static let gap: CGFloat = 12
    private static let inset: CGFloat = 6
    /// Room for the height before the capsule's curve starts.
    private static let labelInset: CGFloat = 14

    let surface: NSView
    private let heightLabel = NSTextField(labelWithString: "")
    private let onFinish: () -> Void
    private let onCancel: () -> Void

    init(onFinish: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onFinish = onFinish
        self.onCancel = onCancel
        let content = NSStackView()
        surface = Glass.surface(holding: content, cornerRadius: (Glass.buttonSide + 2 * Self.inset) / 2)
        super.init(frame: .zero)

        heightLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        heightLabel.textColor = .secondaryLabelColor
        heightLabel.setAccessibilityIdentifier(AccessibilityID.scrollingStageHeight)

        let done = button("Done", symbol: "checkmark", label: "Done (Return)", id: AccessibilityID.scrollingStageDone, action: #selector(finish))
        done.tint = .controlAccentColor
        let cancel = button("Cancel", symbol: nil, label: "Cancel (Esc)", id: AccessibilityID.scrollingStageCancel, action: #selector(cancelCapture))

        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = Self.inset
        content.edgeInsets = NSEdgeInsets(top: Self.inset, left: Self.labelInset, bottom: Self.inset, right: Self.inset)
        content.addArrangedSubview(heightLabel)
        content.setCustomSpacing(Self.labelInset - Self.inset, after: heightLabel)
        content.addArrangedSubview(done)
        content.addArrangedSubview(cancel)

        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func render(height: String) {
        heightLabel.stringValue = height
    }

    @objc private func finish() { onFinish() }

    @objc private func cancelCapture() { onCancel() }

    private func button(_ title: String, symbol: String?, label: String, id: String, action: Selector) -> GlassButton {
        let image = symbol.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        }
        let button = image.map { GlassButton(title: title, image: $0, target: self, action: action) }
            ?? GlassButton(title: title, target: self, action: action)
        button.imagePosition = image == nil ? .noImage : .imageLeading
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(id)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: ceil(button.intrinsicContentSize.width) + 2 * Glass.titlePadding),
            button.heightAnchor.constraint(equalToConstant: Glass.buttonSide),
        ])
        return button
    }
}
