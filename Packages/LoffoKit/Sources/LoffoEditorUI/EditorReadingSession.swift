import AppKit
import LoffoDesignSystem
import LoffoDomain

/// One window owns this for a single text surface while its native editor is detached.
@MainActor public final class EditorReadingSession {
    struct Restoration: Sendable {
        let origin: CGPoint
        let selection: NSRange
        let hadFocus: Bool
    }

    struct Position: Sendable {
        var text: String?
        let contentID: UUID
        let anchor: ScrollAnchor
        let hasSourceLine: Bool
        let horizontalOffset: CGFloat
        let selection: NSRange
        let hadFocus: Bool
        let navigationID: UUID?

        func mapped(to next: CodePresentation, lineStarts: [Int]) throws -> Restoration {
            guard let text else {
                let line = min(max(anchor.line, 0), max(lineStarts.count - 1, 0))
                let length = next.readingUTF16Length ?? next.text.utf16.count
                let location = min(selection.location, length)
                return Restoration(
                    origin: CGPoint(
                        x: horizontalOffset, y: Double(line) * Double(LoffoMetrics.line) + anchor.intraLine),
                    selection: NSRange(location: location, length: min(selection.length, length - location)),
                    hadFocus: false)
            }
            let patch =
                contentID == (next.readingContentID ?? next.id)
                ? TextPatch(range: NSRange(), replacement: "", replacementUTF16Length: 0)
                : try TextPatch.between(text, next.text)
            let location = patch.map(selection.location)
            return Restoration(
                origin: CGPoint(
                    x: horizontalOffset, y: anchor.restoredY(lineStarts: lineStarts, patch: patch)),
                selection: NSRange(
                    location: location, length: max(0, patch.map(NSMaxRange(selection)) - location)),
                hadFocus: hadFocus
            )
        }
    }

    private weak var tabBookmark: EditorReadingSession?
    var position: Position? {
        didSet {
            guard let tabBookmark else { return }
            var bookmark = position
            bookmark?.text = nil
            tabBookmark.position = bookmark
        }
    }
    let retainsSourceForMapping: Bool
    public init(retainsSourceForMapping: Bool = true, tabBookmark: EditorReadingSession? = nil) {
        self.tabBookmark = tabBookmark
        self.position = tabBookmark?.position
        self.retainsSourceForMapping = retainsSourceForMapping
    }
}
