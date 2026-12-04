import Foundation

public struct PresentedLine: Sendable, Equatable {
    public let line: DiffLine?
    public let heading: String?
    public let isPlaceholder: Bool
    public var text: String {
        guard let line else { return "\n" }
        return DiffDisplayLine(line.text).text
    }
    public init(line: DiffLine?, heading: String? = nil, isPlaceholder: Bool = false) {
        self.line = line
        self.heading = heading
        self.isPlaceholder = isPlaceholder
    }
}

/// A layout projection, independent of the complete comparison and its statistics.
public struct UnifiedProjection: Sendable {
    public let rows: [PresentedLine]
    public let text: String
    public let syntax: [SyntaxSpan]
    public let hunkStarts: [Int]
    package let lineStarts: [Int]
    /// Estimated immutable cache cost, calculated while the projection already visits its rows.
    public let estimatedCacheBytes: Int

    public init(result: DiffResult, syntax: [SyntaxSpan] = [], context: Int = 3, expanded: Bool = false) {
        self.init(result: result, syntax: syntax, context: context, expanded: expanded, check: {})
    }

    public static func cancellable(
        result: DiffResult, syntax: [SyntaxSpan] = [], context: Int = 3, expanded: Bool = false
    ) throws -> Self {
        try Self(result: result, syntax: syntax, context: context, expanded: expanded) {
            try Task.checkCancellation()
        }
    }

    private init<E: Error>(
        result: DiffResult, syntax: [SyntaxSpan], context: Int, expanded: Bool,
        check: () throws(E) -> Void
    ) throws(E) {
        try check()
        let lines = result.lines
        let context = min(max(context, 0), lines.count)
        var hunks: [Range<Int>] = []
        var diffLineBytes = 0
        for index in lines.indices {
            if index.isMultiple(of: 1_024) { try check() }
            diffLineBytes += lines[index].text.utf8.count * 4 + 96
            guard lines[index].kind != .context else { continue }
            let lower = max(0, index - context)
            let upper = index + min(context, lines.count - 1 - index) + 1
            if let last = hunks.last, lower <= last.upperBound {
                hunks[hunks.count - 1] = last.lowerBound..<upper
            } else {
                hunks.append(lower..<upper)
            }
        }
        var rows: [PresentedLine] = []
        var spans: [SyntaxSpan] = []
        var rawOffset = 0
        var displayOffset = 0
        var lineStarts = [0]
        var hunkIndex = 0
        var hunkStarts: [Int] = []
        let ordered = syntax.sorted { $0.range.location < $1.range.location }
        try check()
        var cursor = 0
        var text = ""
        var textBytes = 0
        var oldEnd = 0
        var newEnd = 0
        var hunkOrigin = (old: 0, new: 0)
        for index in lines.indices {
            if index.isMultiple(of: 1_024) { try check() }
            let line = lines[index]
            let display = DiffDisplayLine(line.text)
            let length = display.displayLength
            defer { rawOffset += length }
            if hunkIndex < hunks.count, index == hunks[hunkIndex].upperBound { hunkIndex += 1 }
            let hunk = hunkIndex < hunks.count ? hunks[hunkIndex] : nil
            let before = (old: oldEnd, new: newEnd)
            if line.kind != .added { oldEnd += 1 }
            if line.kind != .removed { newEnd += 1 }
            guard expanded || hunks.isEmpty || hunk?.contains(index) == true else { continue }
            if index == hunk?.lowerBound {
                hunkStarts.append(rows.count)
                if !expanded {
                    hunkOrigin = before
                    rows.append(PresentedLine(line: nil))
                    text += "\n"
                    textBytes += 1
                    displayOffset += 1
                    lineStarts.append(displayOffset)
                }
            }
            if !expanded, index + 1 == hunk?.upperBound, let headingRow = hunkStarts.last {
                let old = Self.rangeLabel(after: hunkOrigin.old, through: oldEnd)
                let new = Self.rangeLabel(after: hunkOrigin.new, through: newEnd)
                rows[headingRow] = PresentedLine(line: nil, heading: "@@ −\(old) +\(new) @@")
            }
            rows.append(PresentedLine(line: line))
            text += display.text
            textBytes += display.byteCount
            while cursor < ordered.count && NSMaxRange(ordered[cursor].range) <= rawOffset {
                if cursor.isMultiple(of: 1_024) { try check() }
                cursor += 1
            }
            var spanIndex = cursor
            while spanIndex < ordered.count && ordered[spanIndex].range.location < rawOffset + length {
                if spanIndex.isMultiple(of: 1_024) { try check() }
                let range = NSIntersectionRange(
                    ordered[spanIndex].range, NSRange(location: rawOffset, length: length))
                if range.length > 0 {
                    spans.append(
                        SyntaxSpan(
                            range: NSRange(
                                location: displayOffset + range.location - rawOffset,
                                length: range.length), kind: ordered[spanIndex].kind))
                }
                spanIndex += 1
            }
            displayOffset += length
            lineStarts.append(displayOffset)
        }
        self.rows = rows
        self.text = text
        self.syntax = spans
        self.hunkStarts = hunkStarts
        self.lineStarts = lineStarts
        estimatedCacheBytes =
            diffLineBytes + textBytes * 4 + rows.count * 128 + spans.count * 48
            + lineStarts.count * MemoryLayout<Int>.stride
    }

    /// A zero-length side starts at the preceding line; nonempty ranges start one line later.
    private static func rangeLabel(after previous: Int, through last: Int) -> String {
        let count = last - previous
        if count == 0 { return "\(previous),0" }
        if count == 1 { return "\(last)" }
        return "\(previous + 1),\(count)"
    }

    public static func copy(range: NSRange, rows: [PresentedLine]) -> String {
        copy(range: range, rows: rows, lineStarts: rowOffsets(rows, check: {}))
    }

    package static func rowOffsets<E: Error>(_ rows: [PresentedLine], check: () throws(E) -> Void) throws(E)
        -> [Int]
    {
        var starts = [0]
        starts.reserveCapacity(rows.count + 1)
        var offset = 0
        for (index, row) in rows.enumerated() {
            if index.isMultiple(of: 1_024) { try check() }
            offset += row.line.map { DiffDisplayLine($0.text).displayLength } ?? 1
            starts.append(offset)
        }
        return starts
    }

    package static func copy(range: NSRange, rows: [PresentedLine], lineStarts: [Int]) -> String {
        guard lineStarts.count == rows.count + 1, let last = lineStarts.last,
            range.location >= 0, range.location < last, range.length > 0
        else { return "" }
        let end = range.location + min(range.length, last - range.location)
        var first = 0
        var limit = rows.count
        while first < limit {
            let middle = first + (limit - first) / 2
            if lineStarts[middle + 1] <= range.location { first = middle + 1 } else { limit = middle }
        }
        var output = ""
        for index in first..<rows.count {
            let start = lineStarts[index]
            if start >= end { break }
            guard let line = rows[index].line else { continue }
            let lower = max(range.location, start)
            let upper = min(end, lineStarts[index + 1])
            output += DiffDisplayLine(line.text).copyDisplayRange(
                NSRange(location: lower - start, length: upper - lower))
        }
        return output
    }
}
