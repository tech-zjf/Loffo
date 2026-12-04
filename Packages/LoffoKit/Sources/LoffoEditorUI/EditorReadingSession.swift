import AppKit
import LoffoDomain

/// One window owns this for a single text surface while its native editor is detached.
@MainActor public final class EditorReadingSession {
    struct Restoration: Sendable {
        let origin: CGPoint
        let selection: NSRange
        let hadFocus: Bool
    }

    struct Position: Sendable {
        let text: String
        let contentID: UUID
        let anchor: ScrollAnchor
        let hasSourceLine: Bool
        let horizontalOffset: CGFloat
        let selection: NSRange
        let hadFocus: Bool
        let navigationID: UUID?

        func mapped(to next: CodePresentation, lineStarts: [Int]) throws -> Restoration {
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

    var position: Position?
    public init() {}
}
