import AppKit
import LoffoDomain

struct EditorLineClickHit {
    let lineNumber: Int
    let lineText: String
    let columnUTF16: Int
    let tokenDocumentRange: NSRange?
}

/// AppKit read-only text surface with exact diff copy, context menu, and `⌘+Click` / `⌘+Hover`
/// navigation affordances using zero-mutation TextKit 2 rendering attributes.
@MainActor final class TrackingTextView: NSTextView {
    var wrapsLines = false
    var contextMenuCallbacks = EditorContextMenuCallbacks()
    var selectionContextProvider: ((NSPoint?) -> EditorSelectionContext?)?
    var lineClickContextProvider: ((NSPoint) -> EditorLineClickHit?)?
    var onCommandClick: (@MainActor @Sendable (EditorCommandClickContext) -> Bool)?

    private var hoverTrackingArea: NSTrackingArea?
    private var underlinedRange: NSTextRange?
    private var isCommandHoverActive = false
    private(set) var isObscured = false

    func setObscured(_ obscured: Bool) {
        guard isObscured != obscured else { return }
        isObscured = obscured
        if obscured {
            clearCommandHoverAffordance(restoreIBeam: false)
        }
        window?.invalidateCursorRects(for: self)
        if obscured {
            NSCursor.arrow.set()
        }
    }

    override func resetCursorRects() {
        guard !isObscured else { return }
        super.resetCursorRects()
    }

    override func cursorUpdate(with event: NSEvent) {
        guard !isObscured else { return }
        if let contentView = window?.contentView,
            let hit = contentView.hitTest(event.locationInWindow),
            hit !== self && !hit.isDescendant(of: self)
        {
            return
        }
        super.cursorUpdate(with: event)
    }

    // In unwrapped mode, fixed insets and line height let us skip AppKit's whole-document layout
    // lookup. In soft-wrap mode, delegate back to AppKit so TextKit 2 fragment layout stays exact.
    override var textContainerOrigin: NSPoint {
        wrapsLines
            ? super.textContainerOrigin
            : NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    }

    private(set) var focusedWhenDetached = false

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            focusedWhenDetached = window?.firstResponder === self
            clearCommandHoverAffordance()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    var afterVisibleDraw: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let notify = afterVisibleDraw, dirtyRect.intersects(visibleRect),
            window?.isVisible == true, !isHiddenOrHasHiddenAncestor
        else { return }
        afterVisibleDraw = nil
        notify()
    }

    var isTrackingSelection = false
    var diffDisplay: (rows: [PresentedLine], lineStarts: [Int])?

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return super.writeSelection(to: pboard, type: type) }
        let range = selectedRange()
        guard range.length > 0, let textStorage, NSMaxRange(range) <= textStorage.length else { return false }
        let copied: String
        if let diffDisplay {
            copied = UnifiedProjection.copy(
                range: range, rows: diffDisplay.rows, lineStarts: diffDisplay.lineStarts)
        } else {
            copied = textStorage.mutableString.substring(with: range)
        }
        return pboard.setString(copied, forType: .string)
    }

    var onFocus: (@MainActor @Sendable () -> Void)?

    override func becomeFirstResponder() -> Bool {
        let focused = super.becomeFirstResponder()
        if focused { onFocus?() }
        return focused
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard !isObscured else { return }
        updateCommandHover(
            modifiers: event.modifierFlags, windowPoint: window?.mouseLocationOutsideOfEventStream)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !isObscured else { return }
        updateCommandHover(modifiers: event.modifierFlags, windowPoint: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearCommandHoverAffordance(restoreIBeam: !isObscured)
    }

    private func updateCommandHover(modifiers: NSEvent.ModifierFlags, windowPoint: NSPoint?) {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        guard !isObscured,
            onCommandClick != nil,
            flags.contains(.command),
            !flags.contains(.control),
            let windowPoint
        else {
            clearCommandHoverAffordance(restoreIBeam: !isObscured)
            return
        }
        if let contentView = window?.contentView,
            let hit = contentView.hitTest(windowPoint),
            hit !== self && !hit.isDescendant(of: self)
        {
            clearCommandHoverAffordance(restoreIBeam: false)
            return
        }
        let localPoint = convert(windowPoint, from: nil)
        guard bounds.contains(localPoint),
            let hit = lineClickContextProvider?(localPoint),
            let docRange = hit.tokenDocumentRange,
            docRange.length > 0,
            let manager = textLayoutManager,
            let content = manager.textContentManager,
            let startLoc = content.location(content.documentRange.location, offsetBy: docRange.location),
            let endLoc = content.location(startLoc, offsetBy: docRange.length),
            let textRange = NSTextRange(location: startLoc, end: endLoc)
        else {
            clearCommandHoverAffordance(restoreIBeam: !isObscured)
            return
        }

        if underlinedRange != textRange {
            if let previous = underlinedRange {
                manager.removeRenderingAttribute(.underlineStyle, for: previous)
            }
            manager.addRenderingAttribute(
                .underlineStyle, value: NSUnderlineStyle.single.rawValue, for: textRange)
            underlinedRange = textRange
        }
        if !isCommandHoverActive {
            isCommandHoverActive = true
            NSCursor.pointingHand.set()
        }
    }

    func clearCommandHoverAffordance(restoreIBeam: Bool = true) {
        if let previous = underlinedRange, let manager = textLayoutManager {
            manager.removeRenderingAttribute(.underlineStyle, for: previous)
        }
        underlinedRange = nil
        if isCommandHoverActive {
            isCommandHoverActive = false
            if restoreIBeam {
                NSCursor.iBeam.set()
            }
        }
    }

    var selectionEnded: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onFocus?()
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command), !flags.contains(.control), event.clickCount == 1,
            let onCommandClick,
            let hit = lineClickContextProvider?(convert(event.locationInWindow, from: nil))
        {
            let ctx = EditorCommandClickContext(
                lineNumber: hit.lineNumber,
                lineText: hit.lineText,
                columnUTF16: hit.columnUTF16,
                openToSide: flags.contains(.option))
            if onCommandClick(ctx) {
                clearCommandHoverAffordance()
                return
            }
        }
        clearCommandHoverAffordance()
        isTrackingSelection = true
        super.mouseDown(with: event)
        isTrackingSelection = false
        selectionEnded?()
    }

    private var pendingMenuContext: EditorSelectionContext?

    override func menu(for event: NSEvent) -> NSMenu? {
        onFocus?()
        let localPoint = convert(event.locationInWindow, from: nil)
        let ctx = selectionContextProvider?(localPoint)
        pendingMenuContext = ctx
        let hasNonEmptySelection = selectedRange().length > 0
        let canSearchSelection =
            hasNonEmptySelection
            && contextMenuCallbacks.searchSelection != nil
            && ctx.map { !$0.selectedText.contains("\n") && !$0.selectedText.isEmpty } == true
        let canGoToDefinition =
            hasNonEmptySelection
            && contextMenuCallbacks.goToDefinition != nil
            && ctx.flatMap { SymbolDeclarationMatcher.sanitizedIdentifier($0.selectedText) } != nil
        let hasCustom =
            ctx != nil
            && (canGoToDefinition
                || contextMenuCallbacks.copyForAI != nil
                || contextMenuCallbacks.copyPathWithLine != nil
                || contextMenuCallbacks.addReviewNote != nil
                || canSearchSelection)
        let base = super.menu(for: event)
        guard hasCustom else { return base }
        let menu = NSMenu()
        if canGoToDefinition {
            let item = NSMenuItem(
                title: contextMenuCallbacks.goToDefinitionTitle,
                action: #selector(triggerGoToDefinition), keyEquivalent: "j")
            item.keyEquivalentModifierMask = [.command, .control]
            item.target = self
            menu.addItem(item)
            menu.addItem(.separator())
        }
        if contextMenuCallbacks.copyForAI != nil {
            let item = NSMenuItem(
                title: contextMenuCallbacks.copyForAITitle,
                action: #selector(triggerCopyForAI), keyEquivalent: "C")
            item.keyEquivalentModifierMask = [.command, .shift]
            item.target = self
            menu.addItem(item)
        }
        if contextMenuCallbacks.copyPathWithLine != nil {
            let item = NSMenuItem(
                title: contextMenuCallbacks.copyPathWithLineTitle,
                action: #selector(triggerCopyPathLine), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        if contextMenuCallbacks.addReviewNote != nil {
            let item = NSMenuItem(
                title: contextMenuCallbacks.addReviewNoteTitle,
                action: #selector(triggerAddReviewNote), keyEquivalent: "N")
            item.keyEquivalentModifierMask = [.command, .shift]
            item.target = self
            menu.addItem(item)
        }
        if canSearchSelection {
            let item = NSMenuItem(
                title: contextMenuCallbacks.searchSelectionTitle,
                action: #selector(triggerSearchSelection), keyEquivalent: "F")
            item.keyEquivalentModifierMask = [.command, .shift]
            item.target = self
            menu.addItem(item)
        }
        if let base, !base.items.isEmpty {
            menu.addItem(.separator())
            for existing in base.items {
                if let copy = existing.copy() as? NSMenuItem {
                    menu.addItem(copy)
                }
            }
        }
        return menu
    }

    @objc private func triggerCopyForAI() {
        guard let ctx = pendingMenuContext else { return }
        contextMenuCallbacks.copyForAI?(ctx)
    }

    @objc private func triggerCopyPathLine() {
        guard let ctx = pendingMenuContext else { return }
        contextMenuCallbacks.copyPathWithLine?(ctx)
    }

    @objc private func triggerAddReviewNote() {
        guard let ctx = pendingMenuContext else { return }
        contextMenuCallbacks.addReviewNote?(ctx)
    }

    @objc private func triggerSearchSelection() {
        guard let ctx = pendingMenuContext else { return }
        contextMenuCallbacks.searchSelection?(ctx)
    }

    @objc private func triggerGoToDefinition() {
        guard let ctx = pendingMenuContext else { return }
        contextMenuCallbacks.goToDefinition?(ctx)
    }
}
