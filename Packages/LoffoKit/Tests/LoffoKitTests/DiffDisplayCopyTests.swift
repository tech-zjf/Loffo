import AppKit
import LoffoDomain
import SwiftUI
import Testing

@testable import LoffoEditorUI

@Test(arguments: ["\n", "\r\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"])
func diffDisplayRendersOneBreakAndCopiesTheOriginalTerminator(_ terminator: String) {
    let first = "开😀e\u{301}"
    let tail = "末👩‍💻"
    let result = DiffResult(
        lines: [
            DiffLine(text: first + terminator, kind: .context, oldNumber: 1, newNumber: 1),
            DiffLine(text: tail, kind: .context, oldNumber: 2, newNumber: 2),
        ], isCoarse: false)
    let unified = UnifiedProjection(result: result, expanded: true)
    #expect(unified.text.utf8.elementsEqual("\(first)\n\(tail)\n".utf8))
    #expect(unified.rows.count == 2)
    #expect(unified.rows.map(\.text).joined() == unified.text)

    let endOfFirst = NSRange(location: first.utf16.count, length: 1)
    let endOfTail = NSRange(location: unified.text.utf16.count - 1, length: 1)
    let crossLine = NSRange(location: endOfFirst.location, length: 2)
    #expect(UnifiedProjection.copy(range: endOfFirst, rows: unified.rows).utf8.elementsEqual(terminator.utf8))
    #expect(UnifiedProjection.copy(range: endOfTail, rows: unified.rows).isEmpty)
    let crossLineCopy = UnifiedProjection.copy(range: crossLine, rows: unified.rows)
    #expect(crossLineCopy.utf8.elementsEqual((terminator + "末").utf8))
    let emoji = (unified.text as NSString).range(of: "👩‍💻")
    #expect(UnifiedProjection.copy(range: emoji, rows: unified.rows) == "👩‍💻")
    let all = NSRange(location: 0, length: unified.text.utf16.count)
    #expect(UnifiedProjection.copy(range: all, rows: unified.rows).utf8.elementsEqual(result.text.utf8))
}

@Test func diffDisplayCopyExcludesFoldedHeadersAndSynthesizedLineBreaks() throws {
    let omitted = "context that should be folded\n"
    let result = DiffResult(
        lines: [
            DiffLine(text: omitted, kind: .context, oldNumber: 1, newNumber: 1),
            DiffLine(text: "old", kind: .removed, oldNumber: 2, newNumber: nil),
            DiffLine(text: "new\u{2029}", kind: .added, oldNumber: nil, newNumber: 2),
        ], isCoarse: false)
    let folded = UnifiedProjection(result: result, context: 0)
    #expect(folded.text == "\nold\nnew\n")
    #expect(folded.hunkStarts == [0])
    let header = try #require(folded.rows.first)
    #expect(header.heading != nil && header.line == nil)
    let virtual = NSRange(location: 0, length: 1)
    #expect(UnifiedProjection.copy(range: virtual, rows: folded.rows).isEmpty)
    let all = NSRange(location: 0, length: folded.text.utf16.count)
    #expect(UnifiedProjection.copy(range: all, rows: folded.rows).utf8.elementsEqual("oldnew\u{2029}".utf8))
}

@Test func splitDiffDisplayKeepsSourceOffsetsThroughPlaceholdersAndShorterBreaks() {
    let first = "共有\r\n"
    let old = "終わり"
    let added = "新\u{85}"
    let tail = "終👩‍💻e\u{301}"
    let before = first + old
    let after = first + added + tail
    let result = DiffResult(
        lines: [
            DiffLine(text: first, kind: .context, oldNumber: 1, newNumber: 1),
            DiffLine(text: old, kind: .removed, oldNumber: 2, newNumber: nil),
            DiffLine(text: added, kind: .added, oldNumber: nil, newNumber: 2),
            DiffLine(text: tail, kind: .added, oldNumber: nil, newNumber: 3),
        ], isCoarse: false)
    let beforeSpans = [SyntaxSpan(range: (before as NSString).range(of: old), kind: .property)]
    let afterSpans = [SyntaxSpan(range: (after as NSString).range(of: tail), kind: .string)]
    let split = SideBySideProjection(result: result, beforeSyntax: beforeSpans, afterSyntax: afterSpans)
    #expect(split.before.text == "共有\n\(old)\n\n")
    #expect(split.after.text == "共有\n新\n\(tail)\n")
    #expect(split.before.rows.last?.isPlaceholder == true)
    #expect(split.before.syntax.map(\.range) == [(split.before.text as NSString).range(of: old)])
    #expect(split.before.syntax.map(\.kind) == [.property])
    #expect(split.after.syntax.map(\.range) == [(split.after.text as NSString).range(of: tail)])
    #expect(split.after.syntax.map(\.kind) == [.string])

    let beforeRange = NSRange(location: 0, length: split.before.text.utf16.count)
    let afterRange = NSRange(location: 0, length: split.after.text.utf16.count)
    #expect(
        UnifiedProjection.copy(range: beforeRange, rows: split.before.rows).utf8.elementsEqual(before.utf8))
    #expect(UnifiedProjection.copy(range: afterRange, rows: split.after.rows).utf8.elementsEqual(after.utf8))
    let placeholder = NSRange(location: beforeRange.length - 1, length: 1)
    #expect(UnifiedProjection.copy(range: placeholder, rows: split.before.rows).isEmpty)

    let unified = UnifiedProjection(
        result: result,
        syntax: DiffSyntaxProjection.spans(result: result, before: beforeSpans, after: afterSpans),
        expanded: true)
    #expect(
        unified.syntax.map(\.range) == [
            (unified.text as NSString).range(of: old), (unified.text as NSString).range(of: tail),
        ])
    #expect(unified.syntax.map(\.kind) == [.property, .string])
}

@Test @MainActor func nativeDiffCopyUsesOriginalWhitespaceRatherThanNormalizedDisplayRows() async throws {
    _ = NSApplication.shared
    let original = "开始👩‍💻\u{2028}未结束e\u{301}"
    let result = DiffResult(
        lines: [
            DiffLine(text: "开始👩‍💻\u{2028}", kind: .context, oldNumber: 1, newNumber: 1),
            DiffLine(text: "未结束e\u{301}", kind: .context, oldNumber: 2, newNumber: 2),
        ], isCoarse: false)
    let projection = UnifiedProjection(result: result, expanded: true)
    let empty = SyntaxHighlights(spans: [], isLimited: false)
    let presentation = CodePresentation(
        result: result, unified: projection,
        comparisonSyntax: ComparisonSyntax(before: empty, after: empty, inputBytes: original.utf8.count * 2))
    let host = NSHostingView(rootView: CodeEditor(presentation: presentation))
    let window = NSWindow(
        contentRect: NSRect(x: 10, y: 10, width: 600, height: 260),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }

    func editor(in view: NSView) -> TrackingTextView? {
        if let text = view as? TrackingTextView { return text }
        return view.subviews.lazy.compactMap { editor(in: $0) }.first
    }
    var text: TrackingTextView?
    for _ in 0..<150 {
        host.layoutSubtreeIfNeeded()
        text = editor(in: host)
        if text?.string == presentation.text { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let field = try #require(text)
    #expect(field.textLayoutManager != nil)
    #expect(field.string.utf8.elementsEqual("开始👩‍💻\n未结束e\u{301}\n".utf8))
    let clipboard = NSPasteboard(name: NSPasteboard.Name("loffo-diff-test-\(UUID())"))
    defer { clipboard.releaseGlobally() }
    clipboard.declareTypes([.string], owner: nil)
    field.setSelectedRange(NSRange(location: 0, length: field.string.utf16.count))
    let selectionWritten = field.writeSelection(to: clipboard, type: .string)
    #expect(selectionWritten, "The selected diff should be available on the test pasteboard")
    let copiedTextMatchesOriginal =
        clipboard.string(forType: .string)?.utf8.elementsEqual(original.utf8) == true
    #expect(copiedTextMatchesOriginal, "Copy should preserve the original UTF-8 bytes")
}
