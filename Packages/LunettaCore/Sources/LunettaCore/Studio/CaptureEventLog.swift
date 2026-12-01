import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public enum CaptureEvent: Codable, Equatable, Sendable {
    case pointer(t: Double, x: Double, y: Double)
    case cursor(t: Double, image: String, hotspotX: Double, hotspotY: Double)
    case click(t: Double, x: Double, y: Double)
    case key(t: Double, label: String)
    case bubble(t: Double, frame: CGRect)
    case window(t: Double, frame: CGRect)
    case cursorVisible(t: Double, visible: Bool)
    case release(t: Double)

    var time: Double {
        switch self {
        case .pointer(let t, _, _), .cursor(let t, _, _, _), .click(let t, _, _), .key(let t, _), .bubble(let t, _), .window(let t, _), .cursorVisible(let t, _), .release(let t):
            t
        }
    }
}

public struct CursorShape: Equatable, Sendable {
    public let image: String
    public let hotspot: CGPoint

    public init(image: String, hotspot: CGPoint) {
        self.image = image
        self.hotspot = hotspot
    }
}

public struct CaptureEventLog: Equatable, Sendable {
    private struct Timed<Value: Equatable & Sendable>: Equatable, Sendable {
        let t: Double
        let value: Value
    }

    private var pointers: [Timed<CGPoint>] = []
    private var cursors: [Timed<CursorShape>] = []
    private var clickList: [Timed<CGPoint>] = []
    private var keys: [Timed<String>] = []
    private var bubbles: [Timed<CGRect>] = []
    private var windows: [Timed<CGRect>] = []
    private var visibility: [Timed<Bool>] = []
    private var releases: [Double] = []

    public init(_ events: [CaptureEvent]) {
        for event in events {
            switch event {
            case .pointer(let t, let x, let y): pointers.append(Timed(t: t, value: CGPoint(x: x, y: y)))
            case .cursor(let t, let image, let hx, let hy): cursors.append(Timed(t: t, value: CursorShape(image: image, hotspot: CGPoint(x: hx, y: hy))))
            case .click(let t, let x, let y): clickList.append(Timed(t: t, value: CGPoint(x: x, y: y)))
            case .key(let t, let label): keys.append(Timed(t: t, value: label))
            case .bubble(let t, let frame): bubbles.append(Timed(t: t, value: frame))
            case .window(let t, let frame): windows.append(Timed(t: t, value: frame))
            case .cursorVisible(let t, let visible): visibility.append(Timed(t: t, value: visible))
            case .release(let t): releases.append(t)
            }
        }
        pointers = Self.sorted(pointers)
        cursors = Self.sorted(cursors)
        clickList = Self.sorted(clickList)
        keys = Self.sorted(keys)
        bubbles = Self.sorted(bubbles)
        windows = Self.sorted(windows)
        visibility = Self.sorted(visibility)
        releases.sort()
    }

    public static func read(jsonLines: Data) -> CaptureEventLog {
        let decoder = JSONDecoder()
        let events = jsonLines
            .split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
            .compactMap { try? decoder.decode(CaptureEvent.self, from: Data($0)) }
        return CaptureEventLog(events)
    }

    public var cursorImageNames: Set<String> {
        Set(cursors.map(\.value.image))
    }

    public func pointer(at t: Double) -> CGPoint? {
        guard let index = Self.lastIndex(in: pointers, atOrBefore: t) else { return nil }
        let previous = pointers[index]
        guard index + 1 < pointers.count else { return previous.value }
        let next = pointers[index + 1]
        let span = next.t - previous.t
        guard span > 0 else { return next.value }
        let fraction = (t - previous.t) / span
        return CGPoint(
            x: previous.value.x + (next.value.x - previous.value.x) * fraction,
            y: previous.value.y + (next.value.y - previous.value.y) * fraction
        )
    }

    public func cursor(at t: Double) -> CursorShape? {
        Self.lastIndex(in: cursors, atOrBefore: t).map { cursors[$0].value }
    }

    public func cursorVisible(at t: Double) -> Bool {
        Self.lastIndex(in: visibility, atOrBefore: t).map { visibility[$0].value } ?? true
    }

    public func clicks(in range: ClosedRange<Double>) -> [(t: Double, point: CGPoint)] {
        clickList
            .filter { range.contains($0.t) }
            .map { (t: $0.t, point: $0.value) }
    }

    var activityTimes: [Double] {
        (pointers.map(\.t) + clickList.map(\.t)).sorted()
    }

    /// Pointer samples whose move from the previous one beats `speed` (pt/s), with the time between them floored at
    /// `shortestInterval` so two samples logged in the same tick don't read as infinitely fast.
    func pointerJumps(fasterThan speed: Double, shortestInterval: Double, in range: ClosedRange<Double>) -> [(t: Double, point: CGPoint)] {
        zip(pointers, pointers.dropFirst()).compactMap { previous, next in
            guard range.contains(next.t) else { return nil }
            let distance = hypot(next.value.x - previous.value.x, next.value.y - previous.value.y)
            return distance / max(next.t - previous.t, shortestInterval) > speed ? (next.t, next.value) : nil
        }
    }

    var clickTimes: [Double] {
        clickList.map(\.t)
    }

    public var hasReleases: Bool {
        !releases.isEmpty
    }

    public func releases(in range: ClosedRange<Double>) -> [Double] {
        releases.filter { range.contains($0) }
    }

    /// A press whose release never reached the log (AppKit's nested tracking loops swallow some mouse-ups) isn't held:
    /// a press is held only until the first release logged before the next press.
    public func buttonHeld(at t: Double) -> Bool {
        guard let index = Self.lastIndex(in: clickList, atOrBefore: t) else { return false }
        let press = clickList[index].t
        let nextPress = index + 1 < clickList.count ? clickList[index + 1].t : .infinity
        let first = releases.partitioningIndex { $0 >= press }
        guard first < releases.count, releases[first] <= nextPress else { return false }
        return t < releases[first]
    }

    public func keyTimes(in range: ClosedRange<Double>) -> [Double] {
        keys.map(\.t).filter { range.contains($0) }
    }

    public func cursorHides(in range: ClosedRange<Double>) -> [Double] {
        zip([true] + visibility.map(\.value), visibility)
            .filter { wasVisible, change in wasVisible && !change.value && range.contains(change.t) }
            .map(\.1.t)
    }

    public func key(at t: Double) -> (label: String, age: Double)? {
        guard let index = Self.lastIndex(in: keys, atOrBefore: t) else { return nil }
        let age = t - keys[index].t
        guard age <= OverlayStyle.keysLinger + OverlayStyle.exitDuration else { return nil }
        return (keys[index].value, age)
    }

    public var firstBubbleFrame: CGRect? {
        bubbles.first?.value
    }

    public func bubbleFrame(at t: Double) -> CGRect? {
        Self.lastIndex(in: bubbles, atOrBefore: t).map { bubbles[$0].value }
    }

    public func windowFrame(at t: Double) -> CGRect? {
        Self.lastIndex(in: windows, atOrBefore: t).map { windows[$0].value }
    }

    private static func sorted<Value>(_ list: [Timed<Value>]) -> [Timed<Value>] {
        list.enumerated()
            .sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }
            .map(\.element)
    }

    private static func lastIndex<Value>(in list: [Timed<Value>], atOrBefore t: Double) -> Int? {
        lastIndex(count: list.count, atOrBefore: t, time: { list[$0].t })
    }

    private static func lastIndex(count: Int, atOrBefore t: Double, time: (Int) -> Double) -> Int? {
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if time(mid) <= t { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }
}

public final class CaptureEventWriter {
    private let handle: FileHandle
    private let encoder = JSONEncoder()

    public init(file: URL) throws {
        if !FileManager.default.fileExists(atPath: file.path) {
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
            }
        }
        handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
    }

    public func append(_ event: CaptureEvent) throws {
        var line = try encoder.encode(event)
        line.append(UInt8(ascii: "\n"))
        try handle.write(contentsOf: line)
    }

    public func close() throws {
        try handle.close()
    }
}
