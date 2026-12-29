import Foundation

/// Window intent and shared document progress are deliberately separate.
public struct PresentationStamp: Sendable, Equatable {
    public let intent: UUID
    public let contentVersion: UInt64
    public let refinement: UInt64
    public init(intent: UUID, contentVersion: UInt64, refinement: UInt64 = 0) {
        self.intent = intent
        self.contentVersion = contentVersion
        self.refinement = refinement
    }
}

public struct PublicationGate: Sendable {
    public private(set) var intent = UUID()
    public private(set) var accepted: PresentationStamp?
    public init() {}
    @discardableResult public mutating func reset() -> UUID {
        intent = UUID()
        accepted = nil
        return intent
    }
    public mutating func accept(_ stamp: PresentationStamp) -> Bool {
        guard stamp.intent == intent else { return false }
        if let accepted {
            guard
                stamp.contentVersion > accepted.contentVersion
                    || (stamp.contentVersion == accepted.contentVersion
                        && stamp.refinement > accepted.refinement)
            else { return false }
        }
        accepted = stamp
        return true
    }
}

public struct DiffOptions: Sendable, Hashable {
    public var ignoreWhitespace: Bool
    public init(ignoreWhitespace: Bool = false) {
        self.ignoreWhitespace = ignoreWhitespace
    }
}

public enum DiffKind: Sendable, Equatable { case context, added, removed }
public struct DiffLine: Sendable, Equatable {
    public let text: String
    /// Preserves the exact baseline spelling for context rows matched under `ignoreWhitespace`.
    package let beforeText: String?
    public let kind: DiffKind
    public let oldNumber: Int?
    public let newNumber: Int?
    /// UTF-16 ranges inside this row's display body (`0..<bodyLength`) highlighting word-level edits.
    public let inlineChanges: [NSRange]
    public init(
        text: String, kind: DiffKind, oldNumber: Int?, newNumber: Int?,
        inlineChanges: [NSRange] = [], beforeText: String? = nil
    ) {
        self.text = text
        self.beforeText = beforeText
        self.kind = kind
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.inlineChanges = inlineChanges
    }
}

public struct DiffResult: Sendable {
    public let lines: [DiffLine]
    public let isCoarse: Bool
    public let options: DiffOptions
    public var added: Int { lines.reduce(0) { $0 + ($1.kind == .added ? 1 : 0) } }
    public var removed: Int { lines.reduce(0) { $0 + ($1.kind == .removed ? 1 : 0) } }
    public var text: String { lines.map(\.text).joined() }
    public init(lines: [DiffLine], isCoarse: Bool, options: DiffOptions = DiffOptions()) {
        self.lines = lines
        self.isCoarse = isCoarse
        self.options = options
    }
}

public protocol DiffComputing: Sendable {
    func compare(before: String, after: String, options: DiffOptions) async throws -> DiffResult
}

extension DiffComputing {
    public func compare(before: String, after: String) async throws -> DiffResult {
        try await compare(before: before, after: after, options: DiffOptions())
    }
}

/// The two arrays use their original input's UTF-16 coordinates in every display layout.
package struct ComparisonSyntax: Sendable {
    package let before: SyntaxHighlights
    package let after: SyntaxHighlights
    package let inputBytes: Int

    package init(before: SyntaxHighlights, after: SyntaxHighlights, inputBytes: Int) {
        self.before = before
        self.after = after
        self.inputBytes = inputBytes
    }

    package var estimatedSpanBytes: Int { (before.spans.count + after.spans.count) * 48 }
}

public struct CodePresentation: Sendable {
    public let id: UUID
    public let text: String
    package private(set) var readingContentID: UUID?
    package private(set) var readingHighlightsID: UUID?
    package private(set) var readingLineStarts: [Int]?
    package private(set) var readingUTF16Length: Int?
    package private(set) var readingSnapshot: SnapshotText?
    package private(set) var diffLineStarts: [Int]?
    public let syntax: [SyntaxSpan]
    public let syntaxLimited: Bool
    public let diff: DiffResult?
    public let rows: [PresentedLine]?
    public let hunkStarts: [Int]
    public private(set) var sideBySide: SideBySideProjection?
    package private(set) var comparisonSyntax: ComparisonSyntax?
    /// Build-time estimate for the immutable data held by the preview cache.
    public private(set) var estimatedCacheBytes: Int
    public init(
        text: String, syntax: [SyntaxSpan] = [], diff: DiffResult? = nil, rows: [PresentedLine]? = nil,
        hunkStarts: [Int] = [], sideBySide: SideBySideProjection? = nil, syntaxLimited: Bool = false,
        estimatedCacheBytes: Int = 0, id: UUID = UUID()
    ) {
        self.id = id
        self.text = text
        self.syntax = syntax
        self.syntaxLimited = syntaxLimited
        self.diff = diff
        self.rows = rows
        self.hunkStarts = hunkStarts
        self.sideBySide = sideBySide
        self.estimatedCacheBytes = max(0, estimatedCacheBytes)
    }

    package init(
        result: DiffResult, unified: UnifiedProjection, comparisonSyntax: ComparisonSyntax? = nil,
        projectionLimited: Bool = false
    ) {
        self.init(
            text: unified.text, syntax: unified.syntax, diff: result, rows: unified.rows,
            hunkStarts: unified.hunkStarts,
            syntaxLimited: projectionLimited || comparisonSyntax?.before.isLimited == true
                || comparisonSyntax?.after.isLimited == true,
            estimatedCacheBytes: unified.estimatedCacheBytes + (comparisonSyntax?.estimatedSpanBytes ?? 0))
        diffLineStarts = unified.lineStarts
        self.comparisonSyntax = comparisonSyntax
    }

    package init(
        column: SideBySideColumn, diff: DiffResult?, hunkStarts: [Int], estimatedCacheBytes: Int, id: UUID
    ) {
        self.init(
            text: column.text, syntax: column.syntax, diff: diff, rows: column.rows,
            hunkStarts: hunkStarts, estimatedCacheBytes: estimatedCacheBytes, id: id)
        diffLineStarts = column.lineStarts
    }

    package func withSideBySide(_ projection: SideBySideProjection?) -> Self {
        var copy = self
        copy.estimatedCacheBytes -= sideBySide?.estimatedAdditionalCacheBytes ?? 0
        copy.sideBySide = projection
        copy.estimatedCacheBytes += projection?.estimatedAdditionalCacheBytes ?? 0
        return copy
    }

    /// Resolves the diff line belonging to a displayed row without ever falling back from
    /// a projected placeholder or hunk-heading row to `diff.lines[rowIndex]`.
    package func diffLine(atRow rowIndex: Int) -> DiffLine? {
        if let rows {
            return rows.indices.contains(rowIndex) ? rows[rowIndex].line : nil
        }
        if let diff {
            return diff.lines.indices.contains(rowIndex) ? diff.lines[rowIndex] : nil
        }
        return nil
    }

    /// O(1) displayed line count used for soft-wrap threshold checks without scanning text on the main actor.
    public var estimatedLineCount: Int {
        if let rows { return rows.count }
        if let starts = readingLineStarts { return starts.count }
        if let starts = diffLineStarts { return starts.count }
        return 0
    }

    /// Maximum 1-based logical source line number represented by this presentation.
    public var maximumSourceLine: Int {
        if let lines = diff?.lines, !lines.isEmpty {
            var high = 1
            for item in lines.reversed() {
                if let n = item.newNumber { high = max(high, n) }
                if let o = item.oldNumber { high = max(high, o) }
                if high > 1 { break }
            }
            for item in lines {
                if let n = item.newNumber, n > high { high = n }
                if let o = item.oldNumber, o > high { high = o }
            }
            return high
        }
        if let starts = readingLineStarts { return max(1, starts.count) }
        if let starts = diffLineStarts { return max(1, starts.count - 1) }
        return max(1, text.reduce(1) { $0 + ($1 == "\n" ? 1 : 0) })
    }

    package init(reading snapshot: TextSnapshot, highlights: SyntaxHighlights? = nil) {
        let syntax = highlights?.spans ?? []
        self.init(
            text: snapshot.text, syntax: syntax, syntaxLimited: highlights?.isLimited ?? false,
            estimatedCacheBytes: snapshot.byteCount * 4 + syntax.count * 48
                + (snapshot.content.lineStarts?.count ?? 0) * MemoryLayout<Int>.stride)
        readingContentID = snapshot.content.id
        readingHighlightsID = highlights?.id
        readingSnapshot = snapshot.content
        readingLineStarts = snapshot.content.lineStarts
        readingUTF16Length = snapshot.content.validatedUTF16Length
    }
}
