import Foundation
import LoffoDiff
import LoffoDomain
import Testing

@Test func wordLevelInlineDiffPinpointsChangedIdentifiersAndEmojiWithoutConfetti() async throws {
    let diff = LineDiff()
    let before = """
        let timeout = 150
        let greeting = "Hello 👩🏽‍💻 world"
        completelyOldUnrelatedExpression(alpha, beta)
        """
    let after = """
        let timeout = 300
        let greeting = "Hello 🚀 world"
        struct BrandNewReplacementType {}
        """
    let result = try await diff.compare(before: before, after: after)
    let removed = result.lines.filter { $0.kind == .removed }
    let added = result.lines.filter { $0.kind == .added }
    #expect(removed.count == 3)
    #expect(added.count == 3)

    // Line 1: only "150" -> "300" should be highlighted.
    #expect(removed[0].inlineChanges.count == 1)
    #expect((removed[0].text as NSString).substring(with: removed[0].inlineChanges[0]) == "150")
    #expect(added[0].inlineChanges.count == 1)
    #expect((added[0].text as NSString).substring(with: added[0].inlineChanges[0]) == "300")

    // Line 2: surrogate-pair emoji sequence UTF-16 coordinates must be exact.
    #expect(removed[1].inlineChanges.count == 1)
    #expect((removed[1].text as NSString).substring(with: removed[1].inlineChanges[0]) == "👩🏽‍💻")
    #expect(added[1].inlineChanges.count == 1)
    #expect((added[1].text as NSString).substring(with: added[1].inlineChanges[0]) == "🚀")

    // Line 3: completely unrelated lines share zero code tokens, avoiding noisy confetti.
    #expect(removed[2].inlineChanges.isEmpty)
    #expect(added[2].inlineChanges.isEmpty)
}

@Test func ignoreWhitespaceCollapsesIndentationNoiseWhilePreservingSideBySideExactText() async throws {
    let diff = LineDiff()
    let before = "func run() {\n    let count = 1\n    return count\n}\n"
    let after = "func run() {\n        let   count = 1\n        return count + 1\n}\n"

    let strict = try await diff.compare(before: before, after: after)
    #expect(strict.removed == 2)
    #expect(strict.added == 2)

    let relaxed = try await diff.compare(
        before: before, after: after, options: DiffOptions(ignoreWhitespace: true))
    #expect(relaxed.removed == 1)
    #expect(relaxed.added == 1)
    let addedLine = try #require(relaxed.lines.first { $0.kind == .added })
    #expect(addedLine.inlineChanges.count == 1)
    #expect((addedLine.text as NSString).substring(with: addedLine.inlineChanges[0]) == "+ 1")

    // Side-by-side columns preserve each side's real indentation byte-for-byte.
    let split = SideBySideProjection(result: relaxed)
    #expect(split.before.text.contains("    let count = 1\n"))
    #expect(split.after.text.contains("        let   count = 1\n"))
}

@Test func sideBySidePlaceholderRowsNeverFallBackToDiffLinesForInlineHighlights() async throws {
    let diff = LineDiff()
    let before = """
        import Foundation

        public struct CodeNavigation: Sendable {
            public let id: UUID
            public let line: Int
        }
        """
    let after = """
        import Foundation

        public struct CodeNavigation: Sendable, Equatable {
            public enum Target: Sendable, Equatable {
                case displayRow(Int)
            }
            public let id: UUID
            public let line: Int
        }
        """
    let result = try await diff.compare(before: before, after: after)
    let split = SideBySideProjection(result: result)
    let beforePresentation = CodePresentation(
        column: split.before, diff: result, hunkStarts: split.hunkStarts,
        estimatedCacheBytes: 0, id: UUID())

    // Row 3 in `before` is a virtual placeholder aligned with added lines on the right,
    // while `result.lines[3]` is the added `Equatable` line carrying inlineChanges.
    #expect(split.before.rows[3].isPlaceholder)
    #expect(split.before.rows[3].line == nil)
    #expect(result.lines[3].kind == .added)
    #expect(!result.lines[3].inlineChanges.isEmpty)

    // `diffLine(atRow:)` must strictly return nil for placeholder rows rather than leaking `result.lines[3]`.
    #expect(beforePresentation.diffLine(atRow: 3) == nil)
    for (rowIndex, row) in split.before.rows.enumerated() where row.isPlaceholder {
        #expect(beforePresentation.diffLine(atRow: rowIndex) == nil)
    }

    // Unified hunk headings (line == nil, heading != nil) must also never fall back to `result.lines[rowIndex]`.
    let unified = UnifiedProjection(result: result, expanded: false)
    let unifiedPresentation = CodePresentation(result: result, unified: unified)
    for (rowIndex, row) in unified.rows.enumerated() where row.heading != nil {
        #expect(unifiedPresentation.diffLine(atRow: rowIndex) == nil)
    }
}
