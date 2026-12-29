import AppKit
import LoffoDesignSystem
import LoffoDomain

/// One window owns this for a single text surface while its native editor is detached.
@MainActor public final class EditorReadingSession {
    struct Restoration: Sendable {
        let origin: CGPoint
        let line: Int
        let intraLine: Double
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

        func mapped(
            to next: CodePresentation, lineStarts: [Int],
            lineHeight: Double = Double(LoffoMetrics.line)
        ) throws -> Restoration {
            guard let text else {
                let line = min(max(anchor.line, 0), max(lineStarts.count - 1, 0))
                let length = next.readingUTF16Length ?? next.text.utf16.count
                let location = min(selection.location, length)
                return Restoration(
                    origin: CGPoint(
                        x: horizontalOffset, y: Double(line) * lineHeight + anchor.intraLine),
                    line: line,
                    intraLine: anchor.intraLine,
                    selection: NSRange(location: location, length: min(selection.length, length - location)),
                    hadFocus: false)
            }
            let patch =
                contentID == (next.readingContentID ?? next.id)
                ? TextPatch(range: NSRange(), replacement: "", replacementUTF16Length: 0)
                : try TextPatch.between(text, next.text)
            let location = patch.map(selection.location)
            let restoredLine = anchor.restoredLine(lineStarts: lineStarts, patch: patch)
            return Restoration(
                origin: CGPoint(
                    x: horizontalOffset,
                    y: Double(restoredLine) * lineHeight + anchor.intraLine),
                line: restoredLine,
                intraLine: anchor.intraLine,
                selection: NSRange(
                    location: location, length: max(0, patch.map(NSMaxRange(selection)) - location)),
                hadFocus: hadFocus
            )
        }
    }

    // A tab has a single owner even when Markdown wraps it in a temporary source session.
    // SwiftUI can install a new native editor before dismantling the previous one.
    private weak var tabBookmark: EditorReadingSession?
    private var owner: EditorReadingSession { tabBookmark ?? self }
    private weak var liveEditor: CodeEditor.Coordinator?

    func attach(_ editor: CodeEditor.Coordinator) {
        let owner = self.owner
        guard owner.liveEditor !== editor else { return }
        owner.liveEditor?.saveReadingPosition()
        owner.liveEditor = editor
    }

    func detach(_ editor: CodeEditor.Coordinator) {
        if owner.liveEditor === editor { owner.liveEditor = nil }
    }

    package func selectedLine(contentID: UUID) -> Int? {
        owner.liveEditor?.selectedLine(contentID: contentID)
    }

    // Keep the full source only in the session that captured it. A wrapper constructed before
    // the transfer must read the latest compact bookmark when it actually starts rendering.
    private weak var capturedBy: EditorReadingSession?
    private var savedPosition: Position?
    var position: Position? {
        if let tabBookmark, tabBookmark.capturedBy !== self { return tabBookmark.savedPosition }
        return savedPosition
    }

    func record(_ position: Position?, from editor: CodeEditor.Coordinator) {
        guard owner.liveEditor === editor else { return }
        savedPosition = position
        owner.capturedBy = self
        if let tabBookmark {
            tabBookmark.savedPosition = position
            tabBookmark.savedPosition?.text = nil
        }
    }

    let retainsSourceForMapping: Bool
    public init(retainsSourceForMapping: Bool = true, tabBookmark: EditorReadingSession? = nil) {
        self.tabBookmark = tabBookmark
        self.retainsSourceForMapping = retainsSourceForMapping
    }
}
