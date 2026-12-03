import AppKit
import LoffoDomain

/// One Markdown document in one window owns this while the compact preview replaces its source.
@MainActor public final class EditorReadingSession {
    struct Position: Sendable {
        let text: String
        let contentID: UUID
        let anchor: ScrollAnchor
        let horizontalOffset: CGFloat
        let selection: NSRange
        let hadFocus: Bool
        let navigationID: UUID?

        func mapped(to next: CodePresentation, lineStarts: [Int]) throws -> (CGPoint, NSRange) {
            let patch =
                contentID == (next.readingContentID ?? next.id)
                ? TextPatch(range: NSRange(), replacement: "", replacementUTF16Length: 0)
                : try TextPatch.between(text, next.text)
            let location = patch.map(selection.location)
            return (
                CGPoint(x: horizontalOffset, y: anchor.restoredY(lineStarts: lineStarts, patch: patch)),
                NSRange(location: location, length: max(0, patch.map(NSMaxRange(selection)) - location))
            )
        }
    }

    var position: Position?
    public init() {}
}
