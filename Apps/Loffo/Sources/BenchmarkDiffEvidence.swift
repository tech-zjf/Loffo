import AppKit
import CryptoKit
import LoffoDomain

/// Inspects the opt-in standard fixture before starting the idle clock. Only digests and counts
/// leave the process. A native viewport match establishes content readiness, not frame delivery.
@MainActor enum BenchmarkDiffEvidence {
    static func capture(_ presentation: CodePresentation, views: [NSTextView], split: Bool) -> [String: Any]?
    {
        guard let diff = presentation.diff, !diff.isCoarse, !presentation.syntaxLimited,
            presentation.hunkStarts.count == 100,
            let before = diff.lines.first(where: { $0.kind == .removed }),
            let after = diff.lines.first(where: { $0.kind == .added }),
            before.oldNumber == 6, after.newNumber == 6
        else { return nil }

        let editors = views.filter {
            !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty && $0.textLayoutManager != nil
                && $0.enclosingScrollView != nil
        }.sorted { $0.convert($0.visibleRect, to: nil).minX < $1.convert($1.visibleRect, to: nil).minX }
        guard editors.count == (split ? 2 : 1),
            editors.allSatisfy({ abs($0.visibleRect.minY) <= 1 })
        else { return nil }
        if split {
            guard let columns = presentation.sideBySide,
                columns.hunkStarts.count == presentation.hunkStarts.count,
                editors[0].convert(editors[0].visibleRect, to: nil).maxX
                    <= editors[1].convert(editors[1].visibleRect, to: nil).minX,
                editors[0].string.utf8.elementsEqual(columns.before.text.utf8),
                editors[1].string.utf8.elementsEqual(columns.after.text.utf8)
            else { return nil }
        } else {
            guard editors[0].string.utf8.elementsEqual(presentation.text.utf8) else { return nil }
        }
        guard let oldDigest = visibleHighlightedLine(before.text, in: editors[0]),
            let newDigest = visibleHighlightedLine(after.text, in: editors[split ? 1 : 0])
        else { return nil }
        return [
            "added": diff.added, "removed": diff.removed, "hunks": presentation.hunkStarts.count,
            "nativeTextSHA256": editors.map { digest($0.string) },
            "editorViewports": editors.compactMap { editor in
                editor.enclosingScrollView.map {
                    [$0.contentView.bounds.width, $0.contentView.bounds.height]
                }
            },
            "visibleBeforeSHA256": oldDigest, "visibleAfterSHA256": newDigest,
        ]
    }

    private static func visibleHighlightedLine(_ line: String, in editor: NSTextView) -> String? {
        guard line.hasSuffix("\n"), let storage = editor.textStorage, let window = editor.window else {
            return nil
        }
        let source = storage.string as NSString
        // Both versions occur near the top of the standard fixture. Bound the search on every retry.
        let range = source.range(
            of: line, options: .literal, range: NSRange(location: 0, length: min(4096, source.length)))
        guard range.location != NSNotFound else { return nil }
        let screenRect = editor.firstRect(
            forCharacterRange: NSRange(location: range.location, length: 1), actualRange: nil)
        let local = editor.convert(window.convertFromScreen(screenRect), from: nil)
        guard !local.isEmpty, editor.visibleRect.intersects(local) else { return nil }
        var colors = Set<NSColor>()
        let body = NSRange(location: range.location, length: range.length - 1)
        storage.enumerateAttribute(.foregroundColor, in: body) { value, _, _ in
            if let color = value as? NSColor { colors.insert(color) }
        }
        return colors.count >= 2 ? digest(source.substring(with: range)) : nil
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
