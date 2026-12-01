import AppKit

/// Calls `step` once per refresh of the display `view` is on, with the seconds until that frame shows, until `step`
/// returns false or `stop()` is called.
@MainActor
public final class FrameTicker {
    private var link: CADisplayLink?
    private var shownAt: CFTimeInterval?
    private let step: (Double) -> Bool

    public init(on view: NSView, step: @escaping (Double) -> Bool) {
        self.step = step
        let link = view.displayLink(target: TickTarget(ticker: self), selector: #selector(TickTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    public func stop() {
        link?.invalidate()
        link = nil
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let seconds = link.targetTimestamp - (shownAt ?? link.timestamp)
        shownAt = link.targetTimestamp
        if !step(seconds) { stop() }
    }
}

/// The display link holds on to its target, so the target holds the ticker weakly and lets go of a ticker no one keeps.
@MainActor
private final class TickTarget: NSObject {
    private weak var ticker: FrameTicker?

    init(ticker: FrameTicker) {
        self.ticker = ticker
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let ticker else { return link.invalidate() }
        ticker.tick(link)
    }
}
