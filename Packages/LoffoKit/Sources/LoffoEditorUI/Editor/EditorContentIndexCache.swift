import Foundation
import LoffoDomain
import LoffoProcessing

private enum EditorContentIndexKey: Hashable, Sendable {
    case reading(content: UUID, highlights: UUID)
    case presentation(UUID, CodeDiffSide?)

    init(_ presentation: CodePresentation, side: CodeDiffSide?) {
        if side == nil, let content = presentation.readingContentID,
            let highlights = presentation.readingHighlightsID
        {
            self = .reading(content: content, highlights: highlights)
        } else {
            self = .presentation(presentation.id, side)
        }
    }
}

struct EditorContentIndex: Sendable {
    let lineStarts: [Int]
    let syntax: SyntaxSpanIndex
    let estimatedBytes: Int
}

/// Shares immutable per-content indexing across visible windows while keeping window layout state local.
public actor EditorContentIndexCache {
    private let cache: SharedProjectionCache<EditorContentIndexKey, EditorContentIndex>

    public init(
        admission: WorkAdmission, maximumBytes: Int = 32 * 1_024 * 1_024, maximumEntries: Int = 32
    ) {
        cache = SharedProjectionCache(
            admission: admission, maximumEntries: maximumEntries, maximumBytes: maximumBytes,
            byteCost: { $0.estimatedBytes })
    }

    nonisolated func index(
        for presentation: CodePresentation, side: CodeDiffSide? = nil, estimatedBytes: Int,
        currentReadingLineStarts: [Int]? = nil
    ) async throws -> EditorContentIndex {
        let knownStarts =
            presentation.readingLineStarts ?? currentReadingLineStarts ?? presentation.diffLineStarts
        if let knownStarts, presentation.syntax.isEmpty {
            try Task.checkCancellation()
            return EditorContentIndex(lineStarts: knownStarts, syntax: SyntaxSpanIndex([]), estimatedBytes: 0)
        }
        let key = EditorContentIndexKey(presentation, side: side)
        return try await cache.value(
            for: key, memory: .bytes(max(64 * 1_024, estimatedBytes)), urgency: .interactive
        ) {
            let starts: [Int]
            if let knownStarts {
                starts = knownStarts
            } else if let rows = presentation.rows {
                starts = try UnifiedProjection.rowOffsets(rows) { try Task.checkCancellation() }
            } else {
                starts = try Self.lineStarts(in: presentation.text)
            }
            let syntax = try SyntaxSpanIndex.cancellable(presentation.syntax)
            let indexBytes =
                starts.count * MemoryLayout<Int>.stride
                + presentation.syntax.count * 48
            return EditorContentIndex(
                lineStarts: starts, syntax: syntax, estimatedBytes: indexBytes)
        }
    }

    private static func lineStarts(in text: String) throws -> [Int] {
        var starts = [0]
        var offset = 0
        var inspected = 0
        for character in text {
            if inspected.isMultiple(of: 4_096) { try Task.checkCancellation() }
            offset += character.utf16.count
            if character.isNewline { starts.append(offset) }
            inspected += 1
        }
        return starts
    }

    public nonisolated func discardAll() async { await cache.discardAll() }
    public var cachedEstimatedBytes: Int { get async { await cache.cachedBytes } }
    public var cachedEntryCount: Int { get async { await cache.entryCount } }
    public var activeBuildCount: Int { get async { await cache.activeBuildCount } }
    var diagnosticBuildCount: Int { get async { await cache.buildCount } }
    var diagnosticSubscriberCount: Int { get async { await cache.subscriberCount } }
}
