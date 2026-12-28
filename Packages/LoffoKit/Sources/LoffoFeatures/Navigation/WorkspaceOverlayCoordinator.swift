import AppKit
import Combine
import Foundation
import LoffoDomain

/// Single-responsibility coordinator for mutually-exclusive top-floating workspace overlays
/// (Quick Open, Command Palette, Go to Line, Symbol Definitions) and editor focus restoration.
@MainActor final class WorkspaceOverlayCoordinator: ObservableObject {
    enum ActiveOverlay: Equatable {
        case quickOpen
        case commandPalette(initialQuery: String, startedFromQuickOpen: Bool)
        case goToLine
        case symbolDefinitions(symbol: String, items: [WorkspaceSymbolDefinition])
    }

    @Published private(set) var active: ActiveOverlay?
    private var symbolLookupTask: Task<Void, Never>?

    var isPresented: Bool { active != nil }

    var isQuickOpenPresented: Bool {
        active == .quickOpen
    }

    func openQuickOpen() {
        symbolLookupTask?.cancel()
        active = .quickOpen
    }

    func openCommandPalette(initialQuery: String = "", startedFromQuickOpen: Bool = false) {
        symbolLookupTask?.cancel()
        active = .commandPalette(
            initialQuery: initialQuery,
            startedFromQuickOpen: startedFromQuickOpen)
    }

    func openGoToLine() {
        symbolLookupTask?.cancel()
        active = .goToLine
    }

    func dismiss(restoringFocusIn window: NSWindow?) {
        let wasPresented = active != nil
        symbolLookupTask?.cancel()
        symbolLookupTask = nil
        active = nil
        if wasPresented {
            Self.restoreEditorFocus(in: window)
        }
    }

    func cancelBackgroundWork() {
        symbolLookupTask?.cancel()
        symbolLookupTask = nil
    }

    func lookupSymbolDefinition(
        _ symbol: String,
        currentLine: Int?,
        openToSide: Bool,
        model: WorkspaceModel,
        hostWindow: NSWindow?,
        onFallbackToSearch: @escaping @MainActor (String) -> Void
    ) {
        guard let root = model.root else { return }
        symbolLookupTask?.cancel()
        let currentPath = model.focusedPane.path
        let currentPresentation = model.focusedPane.presentation
        let catalog = model.files.map(\.path)
        let rootIdentity = model.rootIdentity
        let outlineCache = model.outlineProjectionCache
        let searcher = model.workspace

        symbolLookupTask = Task { @MainActor [weak self] in
            let definitions = await SymbolDefinitionResolver.resolve(
                symbol: symbol,
                currentPath: currentPath,
                currentLine: currentLine,
                currentPresentation: currentPresentation,
                outlineCache: outlineCache,
                searcher: searcher,
                root: root,
                catalogPaths: catalog,
                expectedRootIdentity: rootIdentity)
            guard let self, !Task.isCancelled else { return }
            if definitions.count == 1, let single = definitions.first {
                model.openEditor(
                    EditorDestination(path: single.path, kind: .source),
                    toSide: openToSide || model.focusesSideEditor,
                    initialNavigation: CodeNavigation.sourceLine(single.line))
                Self.restoreEditorFocus(in: hostWindow)
            } else if definitions.count > 1 {
                self.active = .symbolDefinitions(symbol: symbol, items: definitions)
            } else {
                onFallbackToSearch(symbol)
            }
        }
    }

    static func restoreEditorFocus(in window: NSWindow?) {
        guard let contentView = window?.contentView else { return }
        func firstVisibleTextView(in view: NSView) -> NSTextView? {
            if let tv = view as? NSTextView, !tv.isEditable, tv.isSelectable,
                !tv.isHiddenOrHasHiddenAncestor
            {
                return tv
            }
            for child in view.subviews {
                if let found = firstVisibleTextView(in: child) {
                    return found
                }
            }
            return nil
        }
        guard let target = firstVisibleTextView(in: contentView) else { return }
        Task { @MainActor in
            await Task.yield()
            window?.makeFirstResponder(target)
        }
    }
}
