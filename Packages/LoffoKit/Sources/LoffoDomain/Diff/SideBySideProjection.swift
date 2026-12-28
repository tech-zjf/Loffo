import Foundation

/// One aligned row in a side-by-side diff. A missing side is a deliberate virtual blank row.
public struct AlignedDiffRow: Sendable, Equatable {
    public let before: DiffLine?
    public let after: DiffLine?

    public init(before: DiffLine?, after: DiffLine?) {
        self.before = before
        self.after = after
    }
}

public struct SideBySideColumn: Sendable {
    public let rows: [PresentedLine]
    public let text: String
    public let syntax: [SyntaxSpan]
    package let lineStarts: [Int]

    fileprivate init<E: Error>(rows: [PresentedLine], source: [SyntaxSpan], check: () throws(E) -> Void)
        throws(E)
    {
        var text = ""
        var starts = [0]
        starts.reserveCapacity(rows.count + 1)
        var offset = 0
        for (index, row) in rows.enumerated() {
            if index.isMultiple(of: 1_024) { try check() }
            if let line = row.line {
                let display = DiffDisplayLine(line.text)
                text += display.text
                offset += display.displayLength
            } else {
                text += "\n"
                offset += 1
            }
            starts.append(offset)
        }
        self.rows = rows
        self.text = text
        lineStarts = starts
        syntax = try SideBySideProjection.project(source, through: rows, starts: starts, check: check)
    }
}

/// Aligns immutable comparison rows without parsing rendered unified text.
public struct SideBySideProjection: Sendable {
    public let rows: [AlignedDiffRow]
    public let before: SideBySideColumn
    public let after: SideBySideColumn
    public let hunkStarts: [Int]
    /// Cost attributable to the aligned rows, two column strings, and projected syntax.
    /// DiffLine text is shared with DiffResult and counted by UnifiedProjection.
    public let estimatedAdditionalCacheBytes: Int

    public init(result: DiffResult) {
        self.init(result: result, beforeSyntax: [], afterSyntax: [], check: {})
    }

    public init(result: DiffResult, beforeSyntax: [SyntaxSpan], afterSyntax: [SyntaxSpan]) {
        self.init(result: result, beforeSyntax: beforeSyntax, afterSyntax: afterSyntax, check: {})
    }

    public static func cancellable(result: DiffResult) throws -> Self {
        try Self(result: result, beforeSyntax: [], afterSyntax: []) { try Task.checkCancellation() }
    }

    public static func cancellable(
        result: DiffResult, beforeSyntax: [SyntaxSpan], afterSyntax: [SyntaxSpan]
    ) throws -> Self {
        try Self(result: result, beforeSyntax: beforeSyntax, afterSyntax: afterSyntax) {
            try Task.checkCancellation()
        }
    }

    private init<E: Error>(
        result: DiffResult, beforeSyntax: [SyntaxSpan], afterSyntax: [SyntaxSpan],
        check: () throws(E) -> Void
    ) throws(E) {
        let lines = result.lines
        var rows: [AlignedDiffRow] = []
        var beforeRows: [PresentedLine] = []
        var afterRows: [PresentedLine] = []
        var hunkStarts: [Int] = []
        var lastHunkEnd = -1
        var index = 0
        while index < lines.count {
            if index.isMultiple(of: 1_024) { try check() }
            let line = lines[index]
            guard line.kind != .context else {
                let beforeLine =
                    line.beforeText.map {
                        DiffLine(
                            text: $0, kind: .context, oldNumber: line.oldNumber,
                            newNumber: line.newNumber)
                    } ?? line
                rows.append(AlignedDiffRow(before: beforeLine, after: line))
                beforeRows.append(PresentedLine(line: beforeLine))
                afterRows.append(PresentedLine(line: line))
                index += 1
                continue
            }

            var removed: [DiffLine] = []
            var added: [DiffLine] = []
            let lower = max(0, index - 3)
            if hunkStarts.isEmpty || lower > lastHunkEnd + 1 { hunkStarts.append(rows.count) }
            while index < lines.count, lines[index].kind != .context {
                if index.isMultiple(of: 1_024) { try check() }
                let changed = lines[index]
                switch changed.kind {
                case .removed: removed.append(changed)
                case .added: added.append(changed)
                case .context: break
                }
                index += 1
            }
            lastHunkEnd = max(lastHunkEnd, index - 1 + 3)
            for offset in 0..<max(removed.count, added.count) {
                if offset.isMultiple(of: 1_024) { try check() }
                rows.append(
                    AlignedDiffRow(
                        before: removed.indices.contains(offset) ? removed[offset] : nil,
                        after: added.indices.contains(offset) ? added[offset] : nil))
                beforeRows.append(
                    removed.indices.contains(offset)
                        ? PresentedLine(line: removed[offset])
                        : PresentedLine(line: nil, isPlaceholder: true))
                afterRows.append(
                    added.indices.contains(offset)
                        ? PresentedLine(line: added[offset])
                        : PresentedLine(line: nil, isPlaceholder: true))
            }
        }
        try check()
        let beforeColumn = try SideBySideColumn(rows: beforeRows, source: beforeSyntax, check: check)
        let afterColumn = try SideBySideColumn(rows: afterRows, source: afterSyntax, check: check)
        self.rows = rows
        self.before = beforeColumn
        self.after = afterColumn
        self.hunkStarts = hunkStarts
        estimatedAdditionalCacheBytes =
            rows.count * 96 + (beforeRows.count + afterRows.count) * 48
            + (beforeColumn.text.utf8.count + afterColumn.text.utf8.count) * 4
            + (beforeColumn.lineStarts.count + afterColumn.lineStarts.count) * MemoryLayout<Int>.stride
            + (beforeColumn.syntax.count + afterColumn.syntax.count) * 48 + hunkStarts.count * 8
    }

    fileprivate static func project<E: Error>(
        _ source: [SyntaxSpan], through rows: [PresentedLine], starts: [Int], check: () throws(E) -> Void
    ) throws(E) -> [SyntaxSpan] {
        let spans = source.sorted { $0.range.location < $1.range.location }
        var cursor = 0
        var continuing = [SyntaxSpan]()
        var sourceOffset = 0
        var output: [SyntaxSpan] = []
        for (rowIndex, row) in rows.enumerated() {
            if rowIndex.isMultiple(of: 1_024) { try check() }
            guard let line = row.line else { continue }
            let display = DiffDisplayLine(line.text)
            let length = display.sourceLength
            let sourceRange = NSRange(location: sourceOffset, length: length)
            let end = NSMaxRange(sourceRange)
            func appendIntersection(_ span: SyntaxSpan) {
                let range = NSIntersectionRange(span.range, sourceRange)
                guard range.length > 0 else { return }
                let local = display.projectSourceRange(
                    NSRange(location: range.location - sourceOffset, length: range.length))
                output.append(
                    SyntaxSpan(
                        range: NSRange(location: starts[rowIndex] + local.location, length: local.length),
                        kind: span.kind))
            }
            // Carry only spans that cross a real source line. A placeholder never consumes source.
            for (index, span) in continuing.enumerated() {
                if index.isMultiple(of: 1_024) { try check() }
                appendIntersection(span)
            }
            continuing.removeAll { NSMaxRange($0.range) <= end }
            while cursor < spans.count && spans[cursor].range.location < end {
                if cursor.isMultiple(of: 1_024) { try check() }
                let span = spans[cursor]
                appendIntersection(span)
                if NSMaxRange(span.range) > end { continuing.append(span) }
                cursor += 1
            }
            sourceOffset += length
        }
        return output
    }
}
