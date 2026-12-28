import AppKit
import LoffoDesignSystem
import LoffoDomain
import SwiftUI

public struct EditorSideFindHighlights: Equatable, Sendable {
    public let matches: [NSRange]
    public let activeIndex: Int?
    public let scrollRevision: UUID

    public init(
        matches: [NSRange], activeIndex: Int?, scrollRevision: UUID = UUID()
    ) {
        self.matches = matches
        self.activeIndex = activeIndex
        self.scrollRevision = scrollRevision
    }
}

public struct EditorFindHighlights: Equatable, Sendable {
    public let contentID: UUID
    public let unified: EditorSideFindHighlights
    public let before: EditorSideFindHighlights?
    public let after: EditorSideFindHighlights?

    public var matches: [NSRange] { unified.matches }
    public var activeIndex: Int? { unified.activeIndex }
    public var scrollRevision: UUID { unified.scrollRevision }

    public init(
        contentID: UUID, matches: [NSRange], activeIndex: Int?, scrollRevision: UUID = UUID()
    ) {
        self.contentID = contentID
        self.unified = EditorSideFindHighlights(
            matches: matches, activeIndex: activeIndex, scrollRevision: scrollRevision)
        self.before = nil
        self.after = nil
    }

    public init(
        contentID: UUID,
        unified: EditorSideFindHighlights,
        before: EditorSideFindHighlights? = nil,
        after: EditorSideFindHighlights? = nil
    ) {
        self.contentID = contentID
        self.unified = unified
        self.before = before
        self.after = after
    }

    public func resolved(for diffSide: CodeDiffSide?) -> EditorSideFindHighlights? {
        switch diffSide {
        case nil:
            return unified.matches.isEmpty ? nil : unified
        case .before:
            guard let before, !before.matches.isEmpty else { return nil }
            return before
        case .after:
            guard let after, !after.matches.isEmpty else { return nil }
            return after
        }
    }
}

public struct EditorSelectionContext: Sendable, Equatable {
    public let startLine: Int
    public let endLine: Int
    public let selectedText: String
    public let isDiff: Bool
    public let diffSide: CodeDiffSide?
    public let preferBefore: Bool

    public init(
        startLine: Int, endLine: Int, selectedText: String, isDiff: Bool, diffSide: CodeDiffSide?,
        preferBefore: Bool? = nil
    ) {
        self.startLine = startLine
        self.endLine = endLine
        self.selectedText = selectedText
        self.isDiff = isDiff
        self.diffSide = diffSide
        self.preferBefore = preferBefore ?? (diffSide == .before)
    }
}

public struct EditorCommandClickContext: Sendable, Equatable {
    public let lineNumber: Int
    public let lineText: String
    public let columnUTF16: Int
    public let openToSide: Bool

    public init(lineNumber: Int, lineText: String, columnUTF16: Int, openToSide: Bool) {
        self.lineNumber = lineNumber
        self.lineText = lineText
        self.columnUTF16 = columnUTF16
        self.openToSide = openToSide
    }
}

public struct EditorContextMenuCallbacks: Sendable {
    public var goToDefinitionTitle: String
    public var copyForAITitle: String
    public var copyPathWithLineTitle: String
    public var addReviewNoteTitle: String
    public var searchSelectionTitle: String
    public var goToDefinition: (@MainActor @Sendable (EditorSelectionContext) -> Void)?
    public var copyForAI: (@MainActor @Sendable (EditorSelectionContext) -> Void)?
    public var copyPathWithLine: (@MainActor @Sendable (EditorSelectionContext) -> Void)?
    public var addReviewNote: (@MainActor @Sendable (EditorSelectionContext) -> Void)?
    public var searchSelection: (@MainActor @Sendable (EditorSelectionContext) -> Void)?

    public init(
        goToDefinitionTitle: String = "Go to Definition",
        copyForAITitle: String = "Copy for AI",
        copyPathWithLineTitle: String = "Copy Path:Line",
        addReviewNoteTitle: String = "Add Review Note…",
        searchSelectionTitle: String = "Search Selection in Project",
        goToDefinition: (@MainActor @Sendable (EditorSelectionContext) -> Void)? = nil,
        copyForAI: (@MainActor @Sendable (EditorSelectionContext) -> Void)? = nil,
        copyPathWithLine: (@MainActor @Sendable (EditorSelectionContext) -> Void)? = nil,
        addReviewNote: (@MainActor @Sendable (EditorSelectionContext) -> Void)? = nil,
        searchSelection: (@MainActor @Sendable (EditorSelectionContext) -> Void)? = nil
    ) {
        self.goToDefinitionTitle = goToDefinitionTitle
        self.copyForAITitle = copyForAITitle
        self.copyPathWithLineTitle = copyPathWithLineTitle
        self.addReviewNoteTitle = addReviewNoteTitle
        self.searchSelectionTitle = searchSelectionTitle
        self.goToDefinition = goToDefinition
        self.copyForAI = copyForAI
        self.copyPathWithLine = copyPathWithLine
        self.addReviewNote = addReviewNote
        self.searchSelection = searchSelection
    }
}

private enum EditorFocusAction: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable () -> Void)? = nil
}

private enum EditorFontSizeKey: EnvironmentKey {
    static let defaultValue: CGFloat = LoffoMetrics.codeSize
}

private enum EditorSoftWrapKey: EnvironmentKey {
    static let defaultValue = false
}

private enum EditorFindHighlightsKey: EnvironmentKey {
    static let defaultValue: EditorFindHighlights? = nil
}

private enum EditorAnnotatedLinesKey: EnvironmentKey {
    static let defaultValue: Set<Int> = []
}

private enum EditorContextMenuKey: EnvironmentKey {
    static let defaultValue = EditorContextMenuCallbacks()
}

private enum EditorSelectionObserverKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (EditorSelectionContext?) -> Void)? = nil
}

private enum EditorCommandClickKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (EditorCommandClickContext) -> Bool)? = nil
}

private enum EditorObscuredKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    public var loffoEditorObscured: Bool {
        get { self[EditorObscuredKey.self] }
        set { self[EditorObscuredKey.self] = newValue }
    }
    public var loffoEditorFocused: (@MainActor @Sendable () -> Void)? {
        get { self[EditorFocusAction.self] }
        set { self[EditorFocusAction.self] = newValue }
    }
    public var loffoEditorFontSize: CGFloat {
        get { self[EditorFontSizeKey.self] }
        set { self[EditorFontSizeKey.self] = newValue }
    }
    public var loffoEditorSoftWrap: Bool {
        get { self[EditorSoftWrapKey.self] }
        set { self[EditorSoftWrapKey.self] = newValue }
    }
    public var loffoEditorFindHighlights: EditorFindHighlights? {
        get { self[EditorFindHighlightsKey.self] }
        set { self[EditorFindHighlightsKey.self] = newValue }
    }
    public var loffoEditorAnnotatedLines: Set<Int> {
        get { self[EditorAnnotatedLinesKey.self] }
        set { self[EditorAnnotatedLinesKey.self] = newValue }
    }
    public var loffoEditorContextMenu: EditorContextMenuCallbacks {
        get { self[EditorContextMenuKey.self] }
        set { self[EditorContextMenuKey.self] = newValue }
    }
    public var loffoEditorSelectionChanged: (@MainActor @Sendable (EditorSelectionContext?) -> Void)? {
        get { self[EditorSelectionObserverKey.self] }
        set { self[EditorSelectionObserverKey.self] = newValue }
    }
    /// Handles `⌘+Click` path, relative import, and symbol definition jumps with the exact clicked line.
    public var loffoEditorCommandClick: (@MainActor @Sendable (EditorCommandClickContext) -> Bool)? {
        get { self[EditorCommandClickKey.self] }
        set { self[EditorCommandClickKey.self] = newValue }
    }
}
