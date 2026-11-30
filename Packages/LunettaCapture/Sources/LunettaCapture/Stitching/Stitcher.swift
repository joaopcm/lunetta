import CoreGraphics
import Foundation

public struct StitchTuning: Sendable {
    public var sampleStride: Int
    public var minMatchFraction: Double
    public var minDistinctRows: Int
    public var maxOutputHeight: Int
    public var floatingBlockSize: Int

    public init(sampleStride: Int, minMatchFraction: Double, minDistinctRows: Int, maxOutputHeight: Int, floatingBlockSize: Int) {
        self.sampleStride = sampleStride
        self.minMatchFraction = minMatchFraction
        self.minDistinctRows = minDistinctRows
        self.maxOutputHeight = maxOutputHeight
        self.floatingBlockSize = floatingBlockSize
    }
}

extension StitchTuning {
    public static let measured = StitchTuning(
        // docs/perf/2026-11-scrolling-capture.md, Task 3 "sampleStride": 1–64 all stitch both pages; 8 is 3.3–3.6x faster than 1
        sampleStride: 8,
        // same doc, "minMatchFraction": late-painted frames need >= 0.70, the worst real pair matches 0.7711
        minMatchFraction: 0.73,
        // same doc, "minDistinctRows": wrong shifts on Notion match <= 24 rows at stride 8, real pairs >= 620
        minDistinctRows: 32,
        // same doc, "maxOutputHeight": past Slack's 25,000 px inline preview; 80,000 px peaks ~2.9 GB to stitch and save
        maxOutputHeight: 40_000,
        // same doc, "floatingBlockSize": 1 can never float; 2 sees a 2-row toast (toastOneBlockTallAppearsOnce(block: 2))
        floatingBlockSize: 2
    )
}

public struct StitchUpdate: Sendable, Equatable {
    public enum State: Sendable, Equatable { case tracking, lostOverlap, heightLimitReached(limit: Int) }
    public let state: State
    public let height: Int
    public let appendedRows: Int

    public init(state: State, height: Int, appendedRows: Int) {
        self.state = state
        self.height = height
        self.appendedRows = appendedRows
    }
}

public final class Stitcher {
    private struct Bands: Equatable {
        var columns: Range<Int>
        var headerRows: Int
    }

    private struct MovingRows {
        let signatures: [UInt64]
        let uniform: [Bool]

        init(_ frame: Frame, bands: Bands, stride: Int) {
            signatures = Array(frame.rowSignatures(columns: bands.columns, stride: stride)[bands.headerRows...])
            uniform = (bands.headerRows..<frame.height).map { frame.isUniformRow($0, columns: bands.columns) }
        }

        var count: Int { signatures.count }

        func index() -> VoteIndex {
            var rowsBySignature: [UInt64: [Int]] = [:]
            for row in 0..<count where !uniform[row] {
                rowsBySignature[signatures[row], default: []].append(row)
            }
            return VoteIndex(rowsBySignature: rowsBySignature)
        }
    }

    private struct VoteIndex {
        let rowsBySignature: [UInt64: [Int]]
        let uniqueRowsOnly: Bool
        let rowsThatNeverVote: Int

        init(rowsBySignature: [UInt64: [Int]]) {
            self.rowsBySignature = rowsBySignature
            uniqueRowsOnly = rowsBySignature.values.contains { $0.count == 1 }
            rowsThatNeverVote = uniqueRowsOnly ? rowsBySignature.values.reduce(0) { $1.count > 1 ? $0 + $1.count : $0 } : 0
        }

        func voters(for signature: UInt64) -> [Int] {
            guard let rows = rowsBySignature[signature], !uniqueRowsOnly || rows.count == 1 else { return [] }
            return rows
        }
    }

    private struct Reference {
        let frame: Frame
        let top: Int
        let rows: MovingRows
        let index: VoteIndex
    }

    private struct Placed {
        let frame: Frame
        let top: Int
    }

    private struct Match {
        let shift: Int
        let matchedRows: Int
    }

    private let tuning: StitchTuning
    private var first: Frame
    private var bands: Bands
    private var bandsLearned = false
    private var reference: Reference
    private var deepest: Placed
    private var committed: [UInt8] = []
    private var committedRows = 0
    private var lastShift = 0
    private var reachedHeightLimit = false
    private var thumbnailCache = ThumbnailCache(sampling: ThumbnailSampling(width: 0, sourceWidth: 0))
    private(set) var floatingZone = 0
    private(set) var rowComparisons = 0
    var referenceTop: Int { reference.top }
    var contentColumns: Range<Int> { bands.columns }
    var headerRows: Int { bands.headerRows }

    public init(first: Frame, tuning: StitchTuning) {
        self.tuning = tuning
        self.first = first
        bands = Bands(columns: 0..<first.width, headerRows: 0)
        let rows = MovingRows(first, bands: bands, stride: tuning.sampleStride)
        reference = Reference(frame: first, top: 0, rows: rows, index: rows.index())
        deepest = Placed(frame: first, top: 0)
    }

    private func restart(from frame: Frame, rows: MovingRows) {
        first = frame
        reference = Reference(frame: frame, top: 0, rows: rows, index: rows.index())
        deepest = Placed(frame: frame, top: 0)
    }

    public func append(_ frame: Frame) -> StitchUpdate {
        precondition(
            frame.width == first.width && frame.height == first.height,
            "Stitcher frames must all be \(first.width)x\(first.height), got \(frame.width)x\(frame.height)"
        )
        let heightBefore = height
        func update(_ state: StitchUpdate.State) -> StitchUpdate {
            StitchUpdate(state: state, height: height, appendedRows: height - heightBefore)
        }
        if reachedHeightLimit { return update(.heightLimitReached(limit: tuning.maxOutputHeight)) }

        if frame.hasSamePixels(as: reference.frame) { return update(.tracking) }

        let rows: MovingRows
        let match: Match?
        if bandsLearned {
            rows = MovingRows(frame, bands: bands, stride: tuning.sampleStride)
            match = bestShift(of: rows, against: reference.rows, index: reference.index)
        } else {
            let wholeFrameRows = MovingRows(frame, bands: bands, stride: tuning.sampleStride)
            if isSameView(wholeFrameRows) { return update(.tracking) }
            let candidate = learnBands(reference.frame, frame)
            let candidateReference: MovingRows, candidateIndex: VoteIndex
            if candidate == bands {
                (candidateReference, candidateIndex, rows) = (reference.rows, reference.index, wholeFrameRows)
            } else {
                candidateReference = MovingRows(reference.frame, bands: candidate, stride: tuning.sampleStride)
                candidateIndex = candidateReference.index()
                rows = MovingRows(frame, bands: candidate, stride: tuning.sampleStride)
            }
            match = bestShift(of: rows, against: candidateReference, index: candidateIndex)
            // Nothing is stitched yet, so the page repainted in place (it gets focus back from the selection overlay as
            // the stream starts) and this is the view to scroll from (docs/perf/2026-11-scrolling-capture.md, "Lost
            // overlap in real use").
            guard let match else {
                restart(from: frame, rows: wholeFrameRows)
                return update(.tracking)
            }
            guard match.shift != 0 else { return update(.tracking) }
            bands = candidate
            bandsLearned = true
            reference = Reference(frame: reference.frame, top: reference.top, rows: candidateReference, index: candidateIndex)
        }

        guard let match else { return update(.lostOverlap) }
        guard match.shift != 0 else { return update(.tracking) }
        accept(frame, rows: rows, shift: match.shift)
        if naturalHeight > tuning.maxOutputHeight {
            reachedHeightLimit = true
            return update(.heightLimitReached(limit: tuning.maxOutputHeight))
        }
        return update(.tracking)
    }

    public func image() -> CGImage? {
        makeImage(rows: 0..<height)
    }

    /// The image so far scaled down to `width` pixels across (never up), keeping its newest `maxHeight` rows. Each pixel
    /// averages up to 4x4 samples over the pixels it covers. Rows over committed content never change, so they are
    /// sampled once; each call samples only the rest, about a frame's height scaled down.
    public func thumbnail(width: Int, maxHeight: Int) -> CGImage? {
        let sourceHeight = height
        let width = min(width, bands.columns.count)
        guard width > 0, maxHeight > 0, sourceHeight > 0 else { return nil }
        if thumbnailCache.sampling.width != width || thumbnailCache.sampling.sourceWidth != bands.columns.count {
            thumbnailCache = ThumbnailCache(sampling: ThumbnailSampling(width: width, sourceWidth: bands.columns.count))
        }
        let sampling = thumbnailCache.sampling
        let fullHeight = max(1, Int(Double(sourceHeight) / sampling.scale))
        let fixedRows = bandsLearned ? bands.headerRows + committedRows : 0
        while thumbnailCache.rows < fullHeight, sampling.lastSourceRow(of: thumbnailCache.rows) < fixedRows {
            let row = thumbnailCache.rows
            var pixels = [UInt8](repeating: 0, count: sampling.rowBytes)
            pixels.withUnsafeMutableBufferPointer { sample(thumbnailRow: row, height: sourceHeight, with: sampling, into: $0.baseAddress!) }
            thumbnailCache.pixels.append(contentsOf: pixels)
            thumbnailCache.rows += 1
        }

        let outputHeight = min(fullHeight, maxHeight)
        let firstRow = fullHeight - outputHeight
        guard let buffer = CFDataCreateMutable(nil, sampling.rowBytes * outputHeight) else { return nil }
        CFDataSetLength(buffer, sampling.rowBytes * outputHeight)
        let bytes = CFDataGetMutableBytePtr(buffer)!
        let cached = max(0, min(thumbnailCache.rows - firstRow, outputHeight))
        if cached > 0 {
            thumbnailCache.pixels.withUnsafeBytes {
                UnsafeMutableRawPointer(bytes).copyMemory(from: $0.baseAddress! + firstRow * sampling.rowBytes, byteCount: cached * sampling.rowBytes)
            }
        }
        for index in cached..<outputHeight {
            sample(thumbnailRow: firstRow + index, height: sourceHeight, with: sampling, into: bytes + index * sampling.rowBytes)
        }
        return makeImage(buffer, width: width, height: outputHeight)
    }

    private var movingRowCount: Int { first.height - bands.headerRows }

    private var naturalHeight: Int {
        bands.headerRows + max(committedRows, deepest.top + movingRowCount)
    }

    private var height: Int { min(naturalHeight, tuning.maxOutputHeight) }

    private func isSameView(_ rows: MovingRows) -> Bool {
        let (matched, compared) = overlap(at: 0, of: rows, against: reference.rows, ignoringBottom: floatingZone)
        return qualifies(matched: matched, compared: compared)
    }

    private func learnBands(_ a: Frame, _ b: Frame) -> Bands {
        let width = a.width
        var leading = 0
        while leading < width && a.hasSameColumn(leading, as: b) { leading += 1 }
        var trailing = width
        while trailing > leading && a.hasSameColumn(trailing - 1, as: b) { trailing -= 1 }
        while leading > 0 && a.isUniformColumn(leading - 1) { leading -= 1 }
        while trailing < width && a.isUniformColumn(trailing) { trailing += 1 }
        let columns = leading < trailing ? leading..<trailing : 0..<width

        var header = 0
        while header < a.height && a.hasSameRow(header, as: header, of: b, columns: columns) { header += 1 }
        while header > 0 && a.isUniformRow(header - 1, columns: columns) { header -= 1 }
        return Bands(columns: columns, headerRows: header < a.height ? header : 0)
    }

    /// A margin textured with a period that the scroll happens to be a multiple of looks still, and that false floating
    /// zone can grow over every row; matching without it is what lets such a capture recover.
    private func bestShift(of rows: MovingRows, against old: MovingRows, index: VoteIndex) -> Match? {
        bestShift(of: rows, against: old, index: index, ignoringBottom: floatingZone)
            ?? (floatingZone > 0 ? bestShift(of: rows, against: old, index: index, ignoringBottom: 0) : nil)
    }

    private func bestShift(of rows: MovingRows, against old: MovingRows, index: VoteIndex, ignoringBottom ignored: Int) -> Match? {
        var votes: [Int: Int] = [:]
        for row in 0..<rows.count where !rows.uniform[row] {
            for oldRow in index.voters(for: rows.signatures[row]) {
                votes[oldRow - row, default: 0] += 1
                rowComparisons += 1
            }
        }
        let candidates = votes.sorted {
            $0.value != $1.value ? $0.value > $1.value : isPreferred($0.key, over: $1.key)
        }
        var best: Match?
        for (shift, voteCount) in candidates {
            if let best, voteCount + index.rowsThatNeverVote < best.matchedRows { break }
            let (matched, compared) = overlap(at: shift, of: rows, against: old, ignoringBottom: ignored)
            guard qualifies(matched: matched, compared: compared) else { continue }
            if let current = best, matched < current.matchedRows || (matched == current.matchedRows && !isPreferred(shift, over: current.shift)) {
                continue
            }
            best = Match(shift: shift, matchedRows: matched)
        }
        return best
    }

    private func isPreferred(_ shift: Int, over other: Int) -> Bool {
        (abs(shift - lastShift), abs(shift), shift) < (abs(other - lastShift), abs(other), other)
    }

    private func overlap(at shift: Int, of rows: MovingRows, against old: MovingRows, ignoringBottom ignored: Int) -> (matched: Int, compared: Int) {
        var matched = 0, compared = 0
        let rowsAboveFloatingZone = rows.count - ignored
        let firstRow = max(0, -shift), endRow = min(rowsAboveFloatingZone, rowsAboveFloatingZone - shift)
        guard firstRow < endRow else { return (0, 0) }
        for row in firstRow..<endRow {
            let oldRow = row + shift
            if rows.uniform[row] && old.uniform[oldRow] { continue }
            compared += 1
            rowComparisons += 1
            if !rows.uniform[row] && !old.uniform[oldRow] && rows.signatures[row] == old.signatures[oldRow] { matched += 1 }
        }
        return (matched, compared)
    }

    private func qualifies(matched: Int, compared: Int) -> Bool {
        matched >= tuning.minDistinctRows && Double(matched) >= tuning.minMatchFraction * Double(compared)
    }

    private func accept(_ frame: Frame, rows: MovingRows, shift: Int) {
        let top = reference.top + shift
        updateFloatingZone(old: reference.frame, new: frame)
        let old = Placed(frame: reference.frame, top: reference.top)
        // The new frame no longer shows rows above its top, so they come from the old one even under its floating
        // zone; otherwise the page would skip them.
        commit(old, through: max(confirmedEnd(of: old, by: Placed(frame: frame, top: top)), top))
        reference = Reference(frame: frame, top: top, rows: rows, index: rows.index())
        lastShift = shift
        if top >= deepest.top { deepest = Placed(frame: frame, top: top) }
    }

    /// Committing from low in the old frame keeps per-section sticky headers (GitHub's file headers) out of the image,
    /// but those rows may still be painting (Task 0: GitHub's next file, Notion blocks). So they are only committed
    /// while the new frame shows the same row. A row the new frame shows unchanged on screen is its own sticky overlay,
    /// not a disagreement.
    private func confirmedEnd(of old: Placed, by new: Placed) -> Int {
        let end = min(old.top + movingRowCount - floatingZone, new.top + movingRowCount)
        var row = max(committedRows, new.top)
        while row < end {
            let newRow = bands.headerRows + row - new.top
            if !new.frame.hasSameRow(newRow, as: bands.headerRows + row - old.top, of: old.frame, columns: bands.columns)
                && !new.frame.hasSameRow(newRow, as: newRow, of: old.frame, columns: bands.columns) {
                break
            }
            row += 1
        }
        return row
    }

    private func updateFloatingZone(old: Frame, new: Frame) {
        let block = tuning.floatingBlockSize
        let columns = bands.columns
        let blockColumns = stride(from: columns.lowerBound, to: columns.upperBound, by: block).map { $0..<min($0 + block, columns.upperBound) }
        var zoneTop = first.height
        var floatingColumns: [Range<Int>] = []
        while zoneTop - block >= bands.headerRows {
            let blockRows = (zoneTop - block)..<zoneTop
            let floating = blockColumns.filter { isFloatingBlock(old, new, rows: blockRows, columns: $0) }
            guard !floating.isEmpty else { break }
            floatingColumns = floating
            zoneTop -= block
        }
        guard !floatingColumns.isEmpty else { return }
        let partialBlockTop = max(bands.headerRows, zoneTop - block + 1)
        while zoneTop > partialBlockTop && floatingColumns.contains(where: { isFloatingRow(old, new, row: zoneTop - 1, columns: $0) }) {
            zoneTop -= 1
        }
        floatingZone = max(floatingZone, first.height - zoneTop)
    }

    private func isFloatingBlock(_ old: Frame, _ new: Frame, rows: Range<Int>, columns: Range<Int>) -> Bool {
        let firstRow = segment(old, row: rows.lowerBound, columns: columns)
        var hasDistinctRows = false
        for row in rows {
            let oldSegment = segment(old, row: row, columns: columns)
            guard oldSegment == segment(new, row: row, columns: columns) else { return false }
            if !hasDistinctRows && oldSegment != firstRow { hasDistinctRows = true }
        }
        return hasDistinctRows
    }

    private func isFloatingRow(_ old: Frame, _ new: Frame, row: Int, columns: Range<Int>) -> Bool {
        !old.isUniformRow(row, columns: columns) && segment(old, row: row, columns: columns) == segment(new, row: row, columns: columns)
    }

    private func segment(_ frame: Frame, row: Int, columns: Range<Int>) -> ArraySlice<UInt8> {
        let start = row * frame.bytesPerRow
        return frame.pixels[(start + columns.lowerBound * 4)..<(start + columns.upperBound * 4)]
    }

    private func commit(_ placed: Placed, through line: Int) {
        let end = min(line, placed.top + movingRowCount, tuning.maxOutputHeight - bands.headerRows)
        guard end > committedRows else { return }
        precondition(committedRows >= placed.top, "commit would leave a gap: committed \(committedRows) rows, frame starts at \(placed.top)")
        let needed = committed.count + (end - committedRows) * bands.columns.count * 4
        if committed.capacity < needed { committed.reserveCapacity(max(needed, committed.capacity * 2)) }
        for row in committedRows..<end {
            committed.append(contentsOf: segment(placed.frame, row: bands.headerRows + row - placed.top, columns: bands.columns))
        }
        committedRows = end
    }

    private func makeImage(rows: Range<Int>) -> CGImage? {
        let rowBytes = bands.columns.count * 4
        guard !rows.isEmpty, let buffer = CFDataCreateMutable(nil, rowBytes * rows.count) else { return nil }
        CFDataSetLength(buffer, rowBytes * rows.count)
        let bytes = CFDataGetMutableBytePtr(buffer)!
        for (index, row) in rows.enumerated() {
            pixelRow(row).withUnsafeBytes { UnsafeMutableRawPointer(bytes + index * rowBytes).copyMemory(from: $0.baseAddress!, byteCount: rowBytes) }
        }
        return makeImage(buffer, width: bands.columns.count, height: rows.count)
    }

    private func makeImage(_ buffer: CFMutableData, width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: buffer) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: first.colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    /// One row of the output image: the first frame's header, then committed rows, then the deepest frame's rest.
    private func pixelRow(_ row: Int) -> ArraySlice<UInt8> {
        let contentRow = row - bands.headerRows
        if row < bands.headerRows { return segment(first, row: row, columns: bands.columns) }
        if contentRow < committedRows {
            let rowBytes = bands.columns.count * 4
            return committed[(contentRow * rowBytes)..<((contentRow + 1) * rowBytes)]
        }
        return segment(deepest.frame, row: bands.headerRows + contentRow - deepest.top, columns: bands.columns)
    }

    private func sample(thumbnailRow row: Int, height: Int, with sampling: ThumbnailSampling, into output: UnsafeMutablePointer<UInt8>) {
        let rowBytes = sampling.rowBytes
        let taps = sampling.taps
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: rowBytes) { sums in
            sums.initialize(repeating: 0)
            sampling.columnOffsets.withUnsafeBufferPointer { columns in
                for tap in 0..<taps {
                    pixelRow(sampling.sourceRow(of: row, tap: tap, height: height)).withUnsafeBufferPointer { source in
                        var column = 0
                        for pixel in stride(from: 0, to: rowBytes, by: 4) {
                            for _ in 0..<taps {
                                let offset = columns[column]
                                column += 1
                                sums[pixel] &+= UInt32(source[offset])
                                sums[pixel + 1] &+= UInt32(source[offset + 1])
                                sums[pixel + 2] &+= UInt32(source[offset + 2])
                                sums[pixel + 3] &+= UInt32(source[offset + 3])
                            }
                        }
                    }
                }
            }
            let samples = UInt32(taps * taps)
            for index in 0..<rowBytes { output[index] = UInt8(truncatingIfNeeded: (sums[index] + samples / 2) / samples) }
        }
    }
}

/// Where a thumbnail's pixels sample the image: a fixed grid, so a row over content that no longer changes keeps its
/// pixels as the capture grows.
private struct ThumbnailSampling {
    /// 4x4 samples cost about 15 us a row against 8 us for 2x2 (docs/perf/2026-11-scrolling-capture.md, "thumbnail").
    static let maxTaps = 4

    let width: Int
    let sourceWidth: Int
    let scale: Double
    let taps: Int
    let columnOffsets: [Int]

    var rowBytes: Int { width * 4 }

    init(width: Int, sourceWidth: Int) {
        self.width = width
        self.sourceWidth = sourceWidth
        let scale = width > 0 ? Double(sourceWidth) / Double(width) : 1
        let taps = min(Self.maxTaps, max(1, Int(scale.rounded(.up))))
        self.scale = scale
        self.taps = taps
        columnOffsets = (0..<width).flatMap { x in
            (0..<taps).map { tap in min(sourceWidth - 1, Int((Double(x) + (Double(tap) + 0.5) / Double(taps)) * scale)) * 4 }
        }
    }

    func sourceRow(of row: Int, tap: Int, height: Int) -> Int {
        min(height - 1, Int((Double(row) + (Double(tap) + 0.5) / Double(taps)) * scale))
    }

    func lastSourceRow(of row: Int) -> Int {
        Int((Double(row) + (Double(taps - 1) + 0.5) / Double(taps)) * scale)
    }
}

private struct ThumbnailCache {
    var sampling: ThumbnailSampling
    var pixels: [UInt8] = []
    var rows = 0
}
