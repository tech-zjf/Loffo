import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI
import UniformTypeIdentifiers

public struct WorkspaceView: View {
    public static let minimumWindowSize = CGSize(width: 720, height: 540)
    private static let minimumSplitContentWidth: CGFloat = 680
    private static let sidebarDividerWidth: CGFloat = 5
    private static let comparisonInsets: CGFloat = 8
    public static var minimumDefaultSplitWindowWidth: CGFloat {
        LoffoMetrics.rail + LoffoMetrics.sidebar + sidebarDividerWidth + comparisonInsets
            + minimumSplitContentWidth
    }

    enum SidebarSection: Equatable {
        case files
        case changes
        case search
    }

    @State var fitsSplitDiff = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var model: WorkspaceModel
    private let markdown: (any MarkdownPreviewing)?
    private let markdownSyntax: (any SyntaxProviding)?
    let followsAppAppearance: Bool
    @AppStorage("Loffo.diffDisplayMode.sideBySide") var usesSideBySideDiff = false
    @AppStorage("Loffo.diff.ignoreWhitespace") var ignoreWhitespacePref = false
    @AppStorage("Loffo.diff.expandContext") var expandContextPref = false
    @AppStorage("Loffo.appearance") var appearanceRaw = AppearancePreference.system.rawValue
    @AppStorage("Loffo.language") var languageRaw = AppLanguagePreference.system.rawValue
    @AppStorage("Loffo.softWrap") var softWrap = false
    @AppStorage("Loffo.editorFontSize") var editorFontSize: Double = Double(LoffoMetrics.codeSize)
    @State private var localAppearance: AppearancePreference = .light
    @State private var primaryMarkdown = false
    @State private var companionMarkdown = false
    @State private var windowFill = WindowFill()
    @State private var isWindowVisible = true
    @State private var windowInstanceID = UUID()
    @State private var hostWindow: NSWindow?
    @State var showsHistory = false
    @State var showsOutline = false
    @State var showsReviewNotes = false
    @State var showsWorktrees = false
    @State var showsAppQuickMenu = false
    @State var showsSettings = false
    @State var settingsSection: WorkspaceSettingsSection = .general
    @StateObject private var overlays = WorkspaceOverlayCoordinator()
    enum OutlineState {
        case preparing
        case ready(UUID, DocumentOutline)
        case failed(UUID)
    }
    @State var outlineState: OutlineState = .preparing
    @State private var filter = ""
    @State var showsProjectSearch = false
    @State private var searchFocusTrigger = UUID()
    @State var isSidebarCollapsed = false
    @State private var sidebarWidth = LoffoMetrics.sidebar
    @State private var sidebarDragOrigin: CGFloat?
    @State private var isDividerHovered = false
    @ObservedObject var editorThemes: EditorThemeSettings
    @ObservedObject var windowTracker: OpenWindowTracker
    @ObservedObject var recentProjectsStore: RecentProjectsStore
    @StateObject private var findSession = DocumentFindSession()
    @State var activeSelection: EditorSelectionContext?
    @State private var themeImportFailed = false
    @State var isFileNameHovered = false
    @State var isBranchHovered = false
    @State var isWelcomeDropTargeted = false
    @State var hoveredRecentPath: String?
    @StateObject var copyPathFeedback = CopyPathFeedback()
    @StateObject private var aiCopyToast = CopyPathFeedback(duration: .seconds(1.6))
    @State private var aiCopyToastTitle = ""
    @FocusState var copyPathFocused: Bool

    public init(
        model: WorkspaceModel,
        markdown: (any MarkdownPreviewing)? = nil,
        markdownSyntax: (any SyntaxProviding)? = nil,
        windowTracker: OpenWindowTracker? = nil,
        followsAppAppearance: Bool = false
    ) {
        self.model = model
        self.editorThemes = model.editorThemes
        self.markdown = markdown
        self.markdownSyntax = markdownSyntax
        self._windowTracker = ObservedObject(wrappedValue: windowTracker ?? OpenWindowTracker())
        self._recentProjectsStore = ObservedObject(
            wrappedValue: model.recentProjects
                ?? RecentProjectsStore(
                    defaults: UserDefaults(suiteName: "app.loffo.ephemeral") ?? .standard))
        self.followsAppAppearance = followsAppAppearance
    }

    var effectiveAppearancePreference: AppearancePreference {
        followsAppAppearance
            ? (AppearancePreference(rawValue: appearanceRaw) ?? .system)
            : localAppearance
    }

    func setAppearance(_ next: AppearancePreference) {
        if followsAppAppearance {
            appearanceRaw = next.rawValue
            NSApp.appearance = next.nsAppearance
        } else {
            localAppearance = next
            hostWindow?.appearance = next.nsAppearance
        }
    }

    var effectiveLanguagePreference: AppLanguagePreference {
        AppLanguagePreference(rawValue: languageRaw) ?? .system
    }

    func setLanguage(_ next: AppLanguagePreference) {
        LoffoLocalization.setPreference(next)
        languageRaw = next.rawValue
    }

    func setIgnoreWhitespacePreference(_ enabled: Bool) {
        if followsAppAppearance {
            ignoreWhitespacePref = enabled
        }
        model.setIgnoreWhitespace(enabled)
    }

    func setExpandContextPreference(_ enabled: Bool) {
        if followsAppAppearance {
            expandContextPref = enabled
        }
        model.setExpandsContext(enabled)
    }

    private var activeSidebarSection: SidebarSection {
        if showsProjectSearch { return .search }
        return model.showsDiff ? .changes : .files
    }

    private var editorCornerRadius: CGFloat {
        model.showsDiff ? LoffoMetrics.comparisonRadius : LoffoMetrics.radius
    }

    var projectDisplayName: String { model.displayedRoot?.lastPathComponent ?? L10n.text("Loffo") }

    private func canPreview(_ pane: EditorPane) -> Bool {
        guard markdown != nil, pane.isSource, let path = pane.path else { return false }
        return MarkdownPreview.supports(path: path)
    }

    var canPreviewMarkdown: Bool { canPreview(model.focusedPane) }
    var markdownBinding: Binding<Bool> {
        model.focusesSideEditor ? $companionMarkdown : $primaryMarkdown
    }

    var isMarkdownPreviewSelected: Bool { canPreviewMarkdown && markdownBinding.wrappedValue }

    private var focusedTotalLines: Int {
        model.focusedPane.presentation?.maximumSourceLine ?? 1
    }

    public var body: some View {
        observedShell
            .task(id: showsOutline ? model.focusedPane.presentation?.id : nil) {
                await prepareOutline()
            }
            .onDisappear {
                overlays.cancelBackgroundWork()
                copyPathFeedback.reset()
                aiCopyToast.reset()
                findSession.close()
                windowTracker.unregister(id: windowInstanceID)
                model.close()
            }
            .alert(L10n.text("Could not import theme"), isPresented: $themeImportFailed) {
                Button(L10n.text("OK"), role: .cancel) {}
            } message: {
                Text(L10n.text("Choose a valid VS Code or Zed theme JSON file."))
            }
            .focusedSceneValue(\.focusedWorkspaceActions, focusedActions)
    }

    private var observedShell: some View {
        lifecycleShell
            .onChange(of: filter) { _, next in
                if overlays.isQuickOpenPresented,
                    next.trimmingCharacters(in: .whitespaces).hasPrefix(">")
                {
                    let seed = String(next.trimmingCharacters(in: .whitespaces).dropFirst())
                        .trimmingCharacters(in: .whitespaces)
                    filter = ""
                    openCommandPalette(initialQuery: seed, startedFromQuickOpen: true)
                }
            }
            .onChange(of: model.focusedPane.destination, initial: true) {
                showsHistory = false
                showsOutline = false
                activeSelection = nil
                copyPathFeedback.reset()
                refreshFindMatches()
            }
            .onChange(of: model.focusedPane.presentation?.id) {
                refreshFindMatches()
            }
            .onChange(of: model.focusedPane.presentation?.sideBySide != nil) {
                refreshFindMatches()
            }
            .onChange(of: findSession.query) { refreshFindMatches() }
            .onChange(of: findSession.isCaseSensitive) { refreshFindMatches() }
            .onChange(of: findSession.isRegex) { refreshFindMatches() }
    }

    private var lifecycleShell: some View {
        rootShell
            .overlay { activeOverlayLayer }
            .overlay(alignment: .bottom) { aiCopyToastOverlay }
            .background(windowLifecycleBridge)
            .onChange(of: appearanceRaw) {
                if followsAppAppearance {
                    NSApp.appearance = effectiveAppearancePreference.nsAppearance
                }
            }
            .onChange(of: languageRaw) { _, next in
                if followsAppAppearance {
                    LoffoLocalization.setPreference(
                        AppLanguagePreference(rawValue: next) ?? .system)
                }
            }
            .onChange(of: showsHistory) { model.setFileHistoryPresented(showsHistory) }
            .onChange(of: model.root) {
                showsHistory = false
                showsWorktrees = false
                showsReviewNotes = false
                findSession.close()
                if let hostWindow {
                    windowTracker.register(
                        id: windowInstanceID, window: hostWindow, model: model, root: model.root)
                }
            }
            .onChange(of: model.focusesSideEditor) {
                showsHistory = false
                showsOutline = false
                activeSelection = nil
                refreshFindMatches()
            }
            .onChange(of: usesSideBySideDiff, initial: true) {
                model.setSideBySideEnabled(usesSideBySideDiff && fitsSplitDiff)
                refreshFindMatches()
            }
            .onChange(of: ignoreWhitespacePref, initial: true) {
                if followsAppAppearance {
                    model.setIgnoreWhitespace(ignoreWhitespacePref)
                }
            }
            .onChange(of: expandContextPref, initial: true) {
                if followsAppAppearance {
                    model.setExpandsContext(expandContextPref)
                }
            }
    }

    private var rootShell: some View {
        ZStack {
            HStack(spacing: 0) {
                navigationRail
                    .disabled(model.folderOpenError != nil)
                    .zIndex(2)
                VStack(spacing: 0) {
                    repositoryHeader
                    if let error = model.folderOpenError {
                        folderRecovery(error: error)
                    } else if model.displayedRoot == nil {
                        welcome
                    } else {
                        workspace
                    }
                }
                .clipped()
            }
            .background {
                // Keep ⌘P, ⌘B, and ⌘, responsive even in standalone test windows without a menu bar.
                Group {
                    Button("") { focusFilter() }
                        .keyboardShortcut("p", modifiers: [.command])
                    Button("") { setSidebarCollapsed(!isSidebarCollapsed) }
                        .keyboardShortcut("b", modifiers: [.command])
                    Button("") { openSettings(.general) }
                        .keyboardShortcut(",", modifiers: [.command])
                }
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            if showsSettings {
                WorkspaceSettingsView(
                    selectedSection: $settingsSection,
                    appearance: effectiveAppearancePreference,
                    language: effectiveLanguagePreference,
                    softWrap: $softWrap,
                    editorFontSize: $editorFontSize,
                    usesSideBySideDiff: $usesSideBySideDiff,
                    ignoresWhitespace: Binding(
                        get: { model.ignoresWhitespace },
                        set: { setIgnoreWhitespacePreference($0) }),
                    expandsContext: Binding(
                        get: { model.expandsContext },
                        set: { setExpandContextPreference($0) }),
                    model: model,
                    editorThemes: editorThemes,
                    recentProjects: model.recentProjects ?? recentProjectsStore,
                    onSelectAppearance: { setAppearance($0) },
                    onSelectLanguage: { setLanguage($0) },
                    onImportTheme: { chooseSyntaxTheme() },
                    onClose: {
                        showsSettings = false
                        WorkspaceOverlayCoordinator.restoreEditorFocus(in: hostWindow)
                    }
                )
                .zIndex(10)
            }
        }
        .environment(\.markdownTableAdmission, model.processingAdmission)
        .environment(\.loffoEditorFontSize, CGFloat(editorFontSize))
        .environment(\.loffoEditorSoftWrap, softWrap)
        .environment(\.loffoEditorFindHighlights, findSession.highlights)
        .environment(
            \.loffoEditorAnnotatedLines,
            model.reviewNotesSession.annotatedLines(forPath: model.focusedPane.path)
        )
        .environment(\.loffoEditorContextMenu, editorContextMenu)
        .environment(\.loffoEditorSelectionChanged, { activeSelection = $0 })
        .environment(\.loffoEditorCommandClick, handleEditorCommandClick)
        .environment(
            \.loffoEditorObscured,
            showsSettings || overlays.isPresented || model.reviewNotesSession.activeDraft != nil
        )
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.root != nil && !showsSettings { statusBar }
        }
        .environment(\.windowFill, windowFill)
        .font(LoffoTypography.listRow)
        .foregroundStyle(LoffoPalette.text)
        .background(LoffoPalette.canvas)
        .tint(LoffoPalette.accent)
        .preferredColorScheme(effectiveAppearancePreference.colorScheme)
        .frame(minWidth: Self.minimumWindowSize.width, minHeight: Self.minimumWindowSize.height)
        .ignoresSafeArea()
        #if DEBUG
            .onReceive(
                NotificationCenter.default.publisher(
                    for: Notification.Name("app.loffo.debug-workspace-action"))
            ) { notification in
                guard let action = notification.object as? String else { return }
                switch action {
                case "open-settings-appearance":
                    openSettings(.appearance)
                case "open-settings-shortcuts":
                    openSettings(.shortcuts)
                case "open-command-palette":
                    overlays.openCommandPalette()
                default:
                    break
                }
            }
        #endif
    }

    @ViewBuilder private var activeOverlayLayer: some View {
        if let draft = model.reviewNotesSession.activeDraft {
            ReviewNoteComposerModal(
                draft: draft,
                onSave: { text in
                    _ = model.reviewNotesSession.commitDraft(text)
                    WorkspaceOverlayCoordinator.restoreEditorFocus(in: hostWindow)
                },
                onCancel: {
                    model.reviewNotesSession.cancelDraft()
                    WorkspaceOverlayCoordinator.restoreEditorFocus(in: hostWindow)
                })
        } else {
            switch overlays.active {
            case .commandPalette(let initialQuery, let startedFromQuickOpen):
                CommandPalettePanel(
                    items: commandPaletteItems,
                    initialQuery: initialQuery,
                    onSwitchToQuickOpen: startedFromQuickOpen
                        ? { overlays.openQuickOpen() } : nil,
                    onDismiss: { overlays.dismiss(restoringFocusIn: hostWindow) })
            case .quickOpen:
                QuickOpenPanel(
                    query: $filter,
                    listing: model.quickOpenListing, navigationIndices: model.navigationIndices,
                    filesRevision: model.quickOpenRevision, admission: model.processingAdmission,
                    onOpen: { path, revision, line in
                        guard overlays.isQuickOpenPresented, revision == model.quickOpenRevision else {
                            return
                        }
                        openQuickFile(path, line: line)
                    },
                    onDismiss: dismissFilter)
            case .goToLine:
                GoToLinePanel(
                    totalLines: focusedTotalLines,
                    onGo: { line in
                        overlays.dismiss(restoringFocusIn: hostWindow)
                        model.navigateToSourceLine(line)
                    },
                    onDismiss: { overlays.dismiss(restoringFocusIn: hostWindow) })
            case .symbolDefinitions(let symbol, let items):
                SymbolDefinitionsPanel(
                    symbol: symbol,
                    definitions: items,
                    onSelect: { target, toSide in
                        overlays.dismiss(restoringFocusIn: hostWindow)
                        model.openEditor(
                            EditorDestination(path: target.path, kind: .source),
                            toSide: toSide || model.focusesSideEditor,
                            initialNavigation: CodeNavigation.sourceLine(target.line))
                    },
                    onDismiss: { overlays.dismiss(restoringFocusIn: hostWindow) })
            case nil:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var aiCopyToastOverlay: some View {
        if aiCopyToast.isCopied {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(LoffoPalette.added)
                Text(verbatim: aiCopyToastTitle)
                    .font(LoffoTypography.control)
                    .foregroundStyle(LoffoPalette.text)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(LoffoPalette.elevatedSurface, in: Capsule())
            .overlay { Capsule().strokeBorder(LoffoPalette.border, lineWidth: 0.75) }
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            .padding(.bottom, 42)
            .allowsHitTesting(false)
        }
    }

    private var windowLifecycleBridge: some View {
        WorkspaceWindowLifecycle(
            visibilityChanged: {
                isWindowVisible = $0
                model.setVisible($0)
            },
            windowChanged: { win in
                hostWindow = win
                if let win {
                    if followsAppAppearance {
                        NSApp.appearance = effectiveAppearancePreference.nsAppearance
                    } else {
                        win.appearance = localAppearance.nsAppearance
                    }
                    let open = openWindow
                    windowTracker.register(
                        id: windowInstanceID, window: win, model: model, root: model.root,
                        openWindow: { open(id: "workspace") })
                } else {
                    windowTracker.unregister(id: windowInstanceID)
                }
            },
            closing: {
                windowTracker.unregister(id: windowInstanceID)
                model.close()
            })
    }

    private var focusedActions: FocusedWorkspaceActions {
        let hasPresentation = model.focusedPane.presentation != nil && model.focusedPane.route != .graph
        let overlayOpen =
            overlays.isPresented || model.reviewNotesSession.activeDraft != nil
        let cycleTab: (@MainActor (TabDirection) -> Void)? = overlayOpen ? nil : model.tabCycleAction
        let findInFile: (@MainActor () -> Void)? = hasPresentation ? { @MainActor in openFindBar() } : nil
        let canStepFind = hasPresentation && findSession.isPresented && findSession.totalNavigableCount > 0
        let findNext: (@MainActor () -> Void)? = canStepFind ? { @MainActor in findSession.step(1) } : nil
        let findPrevious: (@MainActor () -> Void)? =
            canStepFind ? { @MainActor in findSession.step(-1) } : nil
        let searchInProject: (@MainActor () -> Void)? =
            model.root != nil ? { @MainActor in activateProjectSearch(seedingSelection: true) } : nil
        let goToLine: (@MainActor () -> Void)? = hasPresentation ? { @MainActor in openGoToLine() } : nil
        let selectedIdent = activeSelection.flatMap {
            SymbolDeclarationMatcher.sanitizedIdentifier($0.selectedText)
        }
        let goToDefinition: (@MainActor () -> Void)? =
            (model.root != nil && selectedIdent != nil)
            ? { @MainActor in triggerGoToDefinitionFromSelection() } : nil
        let copyForAI: (@MainActor () -> Void)? =
            hasPresentation ? { @MainActor in copyCurrentSelectionForAI() } : nil
        let hasUnreviewed = model.reviewedChangesCount < model.changedFiles.count
        let copyUnreviewed: (@MainActor () -> Void)? =
            (model.repositorySupportsChanges && hasUnreviewed)
            ? { @MainActor in copyUnreviewedDiffsForAI() } : nil
        let addReviewNote: (@MainActor () -> Void)? =
            hasPresentation ? { @MainActor in beginReviewNoteForCurrentSelection() } : nil
        let toggleReviewNotes: (@MainActor () -> Void)? =
            model.root != nil ? { @MainActor in showsReviewNotes.toggle() } : nil
        let toggleWorktrees: (@MainActor () -> Void)? =
            model.repositorySupportsChanges ? { @MainActor in toggleWorktreePopover() } : nil
        let pinCheckpoint: (@MainActor () -> Void)? =
            (model.repositorySupportsChanges && model.checkpointSession.isAvailable)
            ? { @MainActor in model.pinWorkingTreeCheckpoint() } : nil
        let clearCheckpoint: (@MainActor () -> Void)? =
            model.checkpointSession.checkpoint != nil
            ? { @MainActor in model.clearWorkingTreeCheckpoint() } : nil
        let nextUnreviewed: (@MainActor () -> Void)? =
            model.changedFiles.isEmpty ? nil : { @MainActor in _ = model.selectNextUnreviewedChange() }
        let openQuickOpen: (@MainActor () -> Void)? =
            model.root != nil ? { @MainActor in focusFilter() } : nil
        return FocusedWorkspaceActions(
            openFolder: { chooseFolder() },
            openRecent: { url in openProjectURL(url) },
            openQuickOpen: openQuickOpen,
            openCommandPalette: { openCommandPalette() },
            openSettings: { openSettings(.general) },
            openShortcuts: { openSettings(.shortcuts) },
            cycleTab: cycleTab,
            findInFile: findInFile,
            findNext: findNext,
            findPrevious: findPrevious,
            searchInProject: searchInProject,
            goToLine: goToLine,
            goToDefinition: goToDefinition,
            copyForAI: copyForAI,
            copyUnreviewedForAI: copyUnreviewed,
            addReviewNote: addReviewNote,
            toggleReviewNotes: toggleReviewNotes,
            toggleWorktrees: toggleWorktrees,
            pinCheckpoint: pinCheckpoint,
            clearCheckpoint: clearCheckpoint,
            nextUnreviewed: nextUnreviewed)
    }

    private var editorContextMenu: EditorContextMenuCallbacks {
        var goToDefAction: (@MainActor @Sendable (EditorSelectionContext) -> Void)?
        var searchAction: (@MainActor @Sendable (EditorSelectionContext) -> Void)?
        if model.root != nil {
            goToDefAction = { @MainActor ctx in
                if let ident = SymbolDeclarationMatcher.sanitizedIdentifier(ctx.selectedText) {
                    jumpToSymbolDefinition(
                        ident, currentLine: ctx.startLine, openToSide: false)
                }
            }
            searchAction = { @MainActor ctx in
                activateProjectSearch(explicitQuery: ctx.selectedText)
            }
        }
        return EditorContextMenuCallbacks(
            goToDefinitionTitle: L10n.text("Go to Definition"),
            copyForAITitle: L10n.text("Copy for AI"),
            copyPathWithLineTitle: L10n.text("Copy Path:Line"),
            addReviewNoteTitle: L10n.text("Add Review Note…"),
            searchSelectionTitle: L10n.text("Search Selection in Project"),
            goToDefinition: goToDefAction,
            copyForAI: { @MainActor ctx in copySelectionForAI(ctx) },
            copyPathWithLine: { @MainActor ctx in copyPathAndLines(ctx) },
            addReviewNote: { @MainActor ctx in openReviewNoteDraft(from: ctx) },
            searchSelection: searchAction)
    }

    func openCommandPalette(initialQuery: String = "", startedFromQuickOpen: Bool = false) {
        overlays.openCommandPalette(
            initialQuery: initialQuery, startedFromQuickOpen: startedFromQuickOpen)
    }

    func openFindBar() {
        findSession.open(seeding: activeSelection?.selectedText)
        refreshFindMatches()
    }

    func openGoToLine() {
        guard model.focusedPane.presentation != nil else { return }
        overlays.openGoToLine()
    }

    var isFocusedPaneSideBySide: Bool {
        let pane = model.focusedPane
        guard usesSideBySideDiff, fitsSplitDiff, pane.presentation?.sideBySide != nil else {
            return false
        }
        return (pane.route == .workspace && model.showsDiff) || pane.route == .staging
    }

    private func refreshFindMatches() {
        guard findSession.isPresented else { return }
        findSession.updateSearch(
            presentation: model.focusedPane.presentation,
            admission: model.processingAdmission,
            sideBySideActive: isFocusedPaneSideBySide)
    }

    func activateProjectSearch(
        seedingSelection: Bool = false, explicitQuery: String? = nil
    ) {
        let candidate = explicitQuery ?? (seedingSelection ? activeSelection?.selectedText : nil)
        if let candidate {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !trimmed.contains("\n"), trimmed.count <= 200 {
                model.projectSearchSession.query = trimmed
            }
        }
        showsProjectSearch = true
        setSidebarCollapsed(false)
        searchFocusTrigger = UUID()
    }

    func toggleWorktreePopover() {
        if !showsWorktrees {
            model.refreshWorktrees()
        }
        showsWorktrees.toggle()
    }

    func copyCurrentSelectionForAI() {
        if let activeSelection {
            copySelectionForAI(activeSelection)
            return
        }
        guard let pane = Optional(model.focusedPane),
            let path = pane.path,
            let presentation = pane.presentation
        else { return }
        // If no selection is active in Diff mode, copy the focused hunk; otherwise copy the top lines.
        if pane.isComparison || (model.showsDiff && pane.route == .workspace),
            let rows = presentation.rows, !rows.isEmpty
        {
            let startRow =
                presentation.hunkStarts.indices.contains(pane.cursor)
                ? presentation.hunkStarts[pane.cursor] : 0
            let endRow =
                presentation.hunkStarts.indices.contains(pane.cursor + 1)
                ? max(startRow, presentation.hunkStarts[pane.cursor + 1] - 1)
                : min(rows.count - 1, startRow + 40)
            var linesOut: [String] = []
            var firstLine: Int?
            var lastLine: Int?
            for idx in startRow...min(endRow, rows.count - 1) {
                if let heading = rows[idx].heading {
                    linesOut.append(heading)
                } else if let dl = rows[idx].line {
                    let num = dl.newNumber ?? dl.oldNumber
                    if firstLine == nil { firstLine = num }
                    if let num { lastLine = num }
                    let prefix: String
                    switch dl.kind {
                    case .added: prefix = "+ "
                    case .removed: prefix = "- "
                    case .context: prefix = "  "
                    }
                    let body = dl.text.last?.isNewline == true ? String(dl.text.dropLast()) : dl.text
                    linesOut.append(prefix + body)
                }
            }
            let formatted = AIContextFormatter.formatSnippetForAI(
                path: path,
                startLine: firstLine ?? 1,
                endLine: lastLine ?? (firstLine ?? 1),
                snippet: linesOut.joined(separator: "\n"),
                isDiff: true)
            writeClipboardWithToast(formatted, toast: L10n.text("Copied Hunk for AI"))
            return
        }
        let previewLines = presentation.text.split(separator: "\n", omittingEmptySubsequences: false)
        let capped = previewLines.prefix(60).joined(separator: "\n")
        let formatted = AIContextFormatter.formatSnippetForAI(
            path: path, startLine: 1, endLine: max(1, min(60, previewLines.count)),
            snippet: capped, isDiff: false)
        writeClipboardWithToast(formatted, toast: L10n.text("Copied for AI"))
    }

    private func copySelectionForAI(_ ctx: EditorSelectionContext) {
        guard let path = model.focusedPane.path else { return }
        let formatted = AIContextFormatter.formatSnippetForAI(
            path: path,
            startLine: ctx.startLine,
            endLine: ctx.endLine,
            snippet: ctx.selectedText,
            isDiff: ctx.isDiff && ctx.diffSide == nil)
        writeClipboardWithToast(formatted, toast: L10n.text("Copied for AI"))
    }

    private func copyPathAndLines(_ ctx: EditorSelectionContext) {
        guard let path = model.focusedPane.path else { return }
        let formatted = AIContextFormatter.formatPathWithLines(
            path: path, startLine: ctx.startLine, endLine: ctx.endLine)
        writeClipboardWithToast(formatted, toast: L10n.text("Copied Path:Line"))
    }

    private func writeClipboardWithToast(_ value: String, toast: String) {
        aiCopyToastTitle = toast
        aiCopyToast.copy(value) { text in
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        }
    }

    func beginReviewNoteForCurrentSelection() {
        if let activeSelection {
            openReviewNoteDraft(from: activeSelection)
            return
        }
        guard let path = model.focusedPane.path,
            let presentation = model.focusedPane.presentation
        else { return }
        let firstLines = presentation.text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(6)
            .joined(separator: "\n")
        model.reviewNotesSession.beginDraft(
            path: path, startLine: 1, endLine: 1,
            isDiff: model.focusedPane.isComparison || model.showsDiff,
            codeExcerpt: firstLines)
    }

    private func openReviewNoteDraft(from ctx: EditorSelectionContext) {
        guard let path = model.focusedPane.path else { return }
        model.reviewNotesSession.beginDraft(
            path: path,
            startLine: ctx.startLine,
            endLine: ctx.endLine,
            isDiff: ctx.isDiff && ctx.diffSide == nil,
            opensInComparison: ctx.isDiff,
            preferBefore: ctx.preferBefore,
            codeExcerpt: ctx.selectedText)
    }

    func jumpToReviewNote(_ note: ReviewNote) {
        let kind: EditorDestination.Kind =
            (note.opensInComparison && model.repositorySupportsChanges) ? .changes : .source
        model.openEditor(
            EditorDestination(path: note.path, kind: kind),
            toSide: model.focusesSideEditor,
            initialNavigation: CodeNavigation.sourceLine(
                note.startLine, preferBefore: note.preferBefore))
    }

    func copyUnreviewedDiffsForAI() {
        let name = projectDisplayName
        Task { @MainActor in
            guard let built = await model.buildUnreviewedDiffsPrompt(projectName: name) else {
                writeClipboardWithToast(
                    "", toast: L10n.text("No unreviewed text diffs to copy"))
                return
            }
            let toast =
                built.includedCount < built.totalUnreviewed
                ? L10n.format(
                    "Copied %ld/%ld Unreviewed Diffs (128 KB cap)",
                    built.includedCount, built.totalUnreviewed)
                : L10n.format("Copied %ld Unreviewed Diffs for AI", built.includedCount)
            writeClipboardWithToast(built.prompt, toast: toast)
        }
    }

    func triggerGoToDefinitionFromSelection() {
        guard let ctx = activeSelection,
            let ident = SymbolDeclarationMatcher.sanitizedIdentifier(ctx.selectedText)
        else { return }
        jumpToSymbolDefinition(ident, currentLine: ctx.startLine, openToSide: false)
    }

    func jumpToSymbolDefinition(_ symbol: String, currentLine: Int?, openToSide: Bool) {
        overlays.lookupSymbolDefinition(
            symbol,
            currentLine: currentLine,
            openToSide: openToSide,
            model: model,
            hostWindow: hostWindow
        ) { targetSymbol in
            // Fallback: open Project Search pre-seeded with whole-word symbol so user sees every reference.
            model.projectSearchSession.isWholeWord = true
            model.projectSearchSession.isCaseSensitive = true
            activateProjectSearch(explicitQuery: targetSymbol)
        }
    }

    private func handleEditorCommandClick(_ ctx: EditorCommandClickContext) -> Bool {
        let catalog = model.files.map(\.path)
        if let resolved = SourcePathLinkResolver.resolveCommandClick(
            lineText: ctx.lineText,
            columnUTF16: ctx.columnUTF16,
            currentFilePath: model.focusedPane.path,
            catalogPaths: catalog)
        {
            let nav = resolved.line.map { CodeNavigation.sourceLine($0) }
            model.openEditor(
                EditorDestination(path: resolved.path, kind: .source),
                toSide: ctx.openToSide || model.focusesSideEditor,
                initialNavigation: nav)
            return true
        }
        if model.root != nil,
            let symbol = SymbolDeclarationMatcher.extractIdentifier(
                from: ctx.lineText, columnUTF16: ctx.columnUTF16)
        {
            jumpToSymbolDefinition(
                symbol, currentLine: ctx.lineNumber, openToSide: ctx.openToSide)
            return true
        }
        return false
    }

    private func handleMarkdownRelativeLink(_ rawRef: String) -> Bool {
        let catalog = model.files.map(\.path)
        guard
            let resolved = SourcePathLinkResolver.resolve(
                rawReference: rawRef,
                currentFilePath: model.focusedPane.path,
                catalogPaths: catalog)
        else { return false }
        let nav = resolved.line.map { CodeNavigation.sourceLine($0) }
        model.openEditor(
            EditorDestination(path: resolved.path, kind: .source),
            toSide: model.focusesSideEditor,
            initialNavigation: nav)
        return true
    }

    func openSettings(_ section: WorkspaceSettingsSection = .general) {
        showsAppQuickMenu = false
        overlays.dismiss(restoringFocusIn: nil)
        settingsSection = section
        showsSettings = true
    }

    private var navigationRail: some View {
        VStack(spacing: 8) {
            Color.clear.frame(height: LoffoMetrics.railTopInset)
            BrandMark().frame(height: LoffoMetrics.header, alignment: .bottom)
                .padding(.bottom, LoffoMetrics.brandBottomSpacing)
            railButton(
                "folder", title: "Files",
                active: !isSidebarCollapsed && activeSidebarSection == .files
            ) {
                selectSidebarSection(.files)
            }
            .keyboardShortcut("1", modifiers: [.command])
            railButton(
                "branch", title: "Changes",
                active: !isSidebarCollapsed && activeSidebarSection == .changes
            ) {
                selectSidebarSection(.changes)
            }
            .keyboardShortcut("2", modifiers: [.command])
            railButton(
                "magnifyingglass", title: "Search",
                active: !isSidebarCollapsed && activeSidebarSection == .search
            ) {
                selectSidebarSection(.search)
            }
            .keyboardShortcut("3", modifiers: [.command])
            Spacer()
            Button {
                showsAppQuickMenu.toggle()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundStyle(
                        showsAppQuickMenu || showsSettings
                            ? LoffoPalette.text : LoffoPalette.secondary
                    )
                    .frame(width: 36, height: 34)
                    .background(
                        showsAppQuickMenu || showsSettings
                            ? LoffoPalette.neutralSelection : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .loffoCursor(.pointingHand)
            .help(L10n.text("Settings…"))
            .accessibilityLabel(L10n.text("Settings…"))
            .loffoPopover(isPresented: $showsAppQuickMenu, arrowEdge: .trailing) {
                AppQuickMenuPopover(
                    appearance: effectiveAppearancePreference,
                    hasProject: model.root != nil,
                    hasGitRepository: model.repositorySupportsChanges,
                    onSelectAppearance: { pref in
                        setAppearance(pref)
                    },
                    onOpenCommandPalette: {
                        showsAppQuickMenu = false
                        openCommandPalette()
                    },
                    onOpenQuickOpen: {
                        showsAppQuickMenu = false
                        focusFilter()
                    },
                    onOpenWorktrees: {
                        showsAppQuickMenu = false
                        toggleWorktreePopover()
                    },
                    onOpenSettings: { section in
                        openSettings(section)
                    })
            }
            .padding(.bottom, 10)
        }
        .frame(width: LoffoMetrics.rail)
        .frame(maxHeight: .infinity)
        .background(LoffoPalette.navigationSurface)
        .overlay(alignment: .trailing) {
            Rectangle().fill(LoffoPalette.border.opacity(0.85)).frame(width: 0.5)
        }
    }

    func selectSidebarSection(_ target: SidebarSection) {
        if target == .changes { model.focusesSideEditor = false }
        let collapse = activeSidebarSection == target && !isSidebarCollapsed
        setSidebarCollapsed(collapse)
        guard !collapse else { return }
        switch target {
        case .files:
            showsProjectSearch = false
            model.setDiff(false)
        case .changes:
            showsProjectSearch = false
            model.setDiff(true)
        case .search:
            showsProjectSearch = true
            searchFocusTrigger = UUID()
        }
    }

    func setSidebarCollapsed(_ collapsed: Bool) {
        guard collapsed != isSidebarCollapsed else { return }
        withTransaction(PaneResize.visibilityTransaction(reduceMotion: reduceMotion)) {
            isSidebarCollapsed = collapsed
        }
    }

    private func applySidebarResize(_ resolution: PaneResizeResolution) {
        setSidebarCollapsed(resolution.isCollapsed)
        if !resolution.isCollapsed { sidebarWidth = resolution.width }
    }

    private func railButton(_ icon: String, title: String, active: Bool, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            ZStack {
                Group {
                    if icon == "branch" {
                        BranchSymbol()
                            .fill(active ? LoffoPalette.text : LoffoPalette.secondary)
                            .frame(width: 15, height: 16.5)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 15.5, weight: active ? .medium : .regular))
                            .foregroundStyle(active ? LoffoPalette.text : LoffoPalette.secondary)
                    }
                }
                .frame(width: 38, height: 34)
                .background(
                    active ? LoffoPalette.neutralSelection : .clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(alignment: .bottomTrailing) {
                    if icon == "branch", let badge = changesBadge {
                        Text(badge)
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 15)
                            .background(LoffoPalette.accent, in: Capsule())
                            .offset(x: 3, y: 2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .frame(width: LoffoMetrics.rail, height: 34)
            .overlay(alignment: .leading) {
                if active {
                    Capsule()
                        .fill(LoffoPalette.accent)
                        .frame(width: 2.5, height: 18)
                        .padding(.leading, 2)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .help(icon == "branch" ? changesIndicatorDescription : L10n.text(title))
        .accessibilityLabel(L10n.text(title))
        .accessibilityValue(icon == "branch" ? changesIndicatorDescription : "")
    }

    var changesBadge: String? {
        switch model.changesIndicator {
        case .count(let count):
            return count > 99 ? "99+" : String(count)
        case .partial(let count):
            if count == 0 { return "!" }
            return count > 99 ? "99+" : String(count)
        case .checking:
            return model.previousChangesBadgeCount.map { $0 > 99 ? "99+" : String($0) }
        case .unavailable:
            return "!"
        case .hidden, .clean:
            return nil
        }
    }

    private var changesIndicatorDescription: String {
        switch model.changesIndicator {
        case .hidden: L10n.text("Changes")
        case .checking: L10n.text("Checking for changes")
        case .unavailable: L10n.text("Changes unavailable")
        case .clean: model.cleanChangesTitle
        case .partial(let count):
            L10n.format("%ld reviewable changes; some paths are unavailable", count)
        case .count(let count):
            if count == 1 {
                L10n.format("%ld file changed", count)
            } else {
                L10n.format("%ld files changed", count)
            }
        }
    }

    private var repositoryHeader: some View {
        HStack(spacing: 10) {
            Text(projectDisplayName)
                .font(LoffoTypography.workspaceTitle)
                .foregroundStyle(LoffoPalette.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityLabel(projectDisplayName)

            if model.folderOpenError == nil {
                headerBranchControl
            }

            Spacer(minLength: 8)
                .frame(height: LoffoMetrics.header)
                .background(WindowTitleBarBackground())

            if model.folderOpenError == nil && model.displayedRoot != nil {
                let pane = model.focusedPane
                HStack(spacing: 6) {
                    repositoryGlobalControls
                    if pane.route != .graph {
                        Rectangle()
                            .fill(LoffoPalette.border.opacity(0.8))
                            .frame(width: 0.75, height: 14)
                            .padding(.horizontal, 2)
                        if pane.isComparison || (pane.destination == nil && model.showsDiff) {
                            documentToolbarContent(compact: false)
                        } else {
                            readerToolbarContent
                        }
                    }
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .frame(height: LoffoMetrics.header)
        .background(LoffoPalette.canvas)
        .overlay(alignment: .bottom) {
            Rectangle().fill(LoffoPalette.border.opacity(0.85)).frame(height: 0.5)
        }
    }

    private var workspace: some View {
        GeometryReader { geometry in
            workspaceColumns(availableWidth: geometry.size.width)
        }
    }

    private func workspaceColumns(availableWidth: CGFloat) -> some View {
        let maxWidth = SidebarResize.maximumWidth(for: availableWidth)
        let displayedWidth = isSidebarCollapsed ? 0 : min(sidebarWidth, maxWidth)
        let fitsSplit =
            !model.hasSideGroup
            && availableWidth - displayedWidth - (isSidebarCollapsed ? 0 : Self.sidebarDividerWidth)
                - Self.comparisonInsets >= Self.minimumSplitContentWidth
        return HStack(alignment: .top, spacing: 0) {
            if !isSidebarCollapsed || sidebarDragOrigin != nil {
                Group {
                    if showsProjectSearch {
                        ProjectSearchSidebar(
                            model: model,
                            session: model.projectSearchSession,
                            focusTrigger: searchFocusTrigger,
                            onOpenMatch: { path, line, queryText in
                                openSearchMatch(path: path, line: line, query: queryText)
                            })
                    } else {
                        WorkspaceSidebar(
                            model: model, filter: $filter, isCollapsed: isSidebarCollapsed,
                            openStagingRow: openStagingRow,
                            onQuickOpen: { focusFilter() },
                            onCopyUnreviewedForAI: { copyUnreviewedDiffsForAI() },
                            openFile: { openQuickFile($0, line: nil) }
                        )
                    }
                }
                .frame(width: displayedWidth)
                .clipped()
                .opacity(isSidebarCollapsed ? 0 : 1)
                .transition(.opacity)

                paneDivider(title: "Resize sidebar", value: displayedWidth) { direction in
                    let adjustment: SidebarResizeDirection
                    switch direction {
                    case .increment: adjustment = .increase
                    case .decrement: adjustment = .decrease
                    @unknown default: return
                    }
                    let resolution = SidebarResize.adjust(
                        startWidth: displayedWidth, direction: adjustment, maximumWidth: maxWidth)
                    applySidebarResize(resolution)
                } onChange: { delta in
                    let resolution = SidebarResize.resolve(
                        startWidth: sidebarDragOrigin ?? displayedWidth,
                        translation: delta,
                        maximumWidth: maxWidth)
                    applySidebarResize(resolution)
                } onBegin: {
                    sidebarDragOrigin = displayedWidth
                } onEnd: {
                    sidebarDragOrigin = nil
                }.frame(width: isSidebarCollapsed && sidebarDragOrigin == nil ? 0 : Self.sidebarDividerWidth)
            }
            ZStack(alignment: .topTrailing) {
                Group {
                    if model.hasSideGroup {
                        HSplitView {
                            if model.sideLeads {
                                editorGroup(side: true)
                                editorGroup(side: false)
                            } else {
                                editorGroup(side: false)
                                editorGroup(side: true)
                            }
                        }
                    } else {
                        editorGroup(side: false)
                    }
                }
                if findSession.isPresented && model.focusedPane.route != .graph {
                    let hasTabStrip =
                        model.hasSideGroup || model.staging.active || !model.tabs.items.isEmpty
                        || (!model.graphOnSide && model.historyTab != .closed)
                    EditorFindBar(
                        session: findSession,
                        onStep: { findSession.step($0) },
                        onClose: {
                            findSession.close()
                            WorkspaceOverlayCoordinator.restoreEditorFocus(in: hostWindow)
                        }
                    )
                    .padding(.top, hasTabStrip ? 38 : 10)
                    .padding(.trailing, 18)
                }
            }
            .frame(minWidth: 400)
            .background(model.showsDiff ? LoffoPalette.comparisonSurface : LoffoPalette.surface)
            .clipShape(
                RoundedRectangle(cornerRadius: editorCornerRadius, style: .circular)
            )
        }
        .onChange(of: fitsSplit, initial: true) {
            fitsSplitDiff = fitsSplit
            model.setSideBySideEnabled(usesSideBySideDiff && fitsSplit)
        }
    }

    private struct TabRequest: Hashable {
        let target: EditorDestination
        let revision: UUID
    }

    private func editorGroup(side: Bool) -> some View {
        let pane = model.pane(side: side)
        let isFocusedPane = model.focusesSideEditor == side
        return VStack(spacing: 0) {
            if side || model.staging.active || !model.tabs.items.isEmpty
                || (!model.graphOnSide && model.historyTab != .closed)
            {
                EditorTabStrip(model: model, side: side).equatable().id(languageRaw)
            }
            Group {
                switch pane.route {
                case .graph: GitLogPanel(model: model)
                case .staging: stagingSurface
                case .workspace:
                    documentSurface(pane).id(pane.surfaceIdentity)
                case .tab:
                    if let target = pane.destination, isWindowVisible {
                        let session = side ? model.companionPane : model.primaryPane
                        let revision =
                            target.kind == .changes || target.isIndex
                            ? model.comparisonTabRevision : session.reloadID
                        documentSurface(pane)
                            .task(id: TabRequest(target: target, revision: revision)) {
                                await session.load(target, model: model)
                            }
                            .onDisappear {
                                if session.destination == target { session.clear() }
                            }
                            .id(pane.surfaceIdentity)
                    }
                }
            }
            .environment(
                \.loffoEditorFindHighlights,
                isFocusedPane ? findSession.highlights : nil
            )
            .environment(
                \.loffoEditorAnnotatedLines,
                model.reviewNotesSession.annotatedLines(forPath: pane.path)
            )
            .loffoScrollCornerClearance(editorCornerRadius, edges: [.bottom, .trailing])
            .simultaneousGesture(TapGesture().onEnded { focusPane(side: side) })
        }
        .frame(minWidth: 180)
        .modifier(EditorDropArea(model: model, side: side))
        .environment(
            \.loffoEditorFocused,
            { [weak model] in
                guard let model, model.focusesSideEditor != side, !side || model.hasSideGroup else { return }
                model.focusesSideEditor = side
            })
    }

    private func focusPane(side: Bool) {
        if !side || model.hasSideGroup { model.focusesSideEditor = side }
    }

    private var stagingSurface: some View {
        StagingComparisonSurface(
            model: model, split: usesSideBySideDiff && fitsSplitDiff, theme: editorThemes.theme
        )
        .id(usesSideBySideDiff && fitsSplitDiff)
        .id(model.staging.selection)
        .id(model.staging.opened)
    }

    private func documentSurface(_ pane: EditorPane) -> some View {
        let isReview = pane.route == .workspace && model.showsDiff
        return VStack(spacing: 0) {
            if case .none = pane.preview, let error = pane.failure {
                VStack(alignment: .leading, spacing: 4) {
                    Label(
                        pane.stale
                            ? L10n.text("Showing the last readable version.") : error,
                        systemImage: "exclamationmark.circle"
                    )
                    .font(.system(size: 11)).foregroundStyle(LoffoPalette.secondary)
                    if pane.stale {
                        Text(error).font(.system(size: 11))
                            .foregroundStyle(LoffoPalette.secondary)
                    }
                }
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .padding(12).background(LoffoPalette.selection)
            }
            if pane.presentation?.diff?.isCoarse == true { CoarseDiffNotice() }
            if pane.presentation?.syntaxLimited == true && !canPreview(pane) { syntaxWarning }
            if case .imageComparison(let comparison) = pane.preview {
                let onPresented: (@MainActor () -> Void)? =
                    (pane.route == .workspace && model.showsDiff)
                    ? { @MainActor [model] in model.markImageComparisonDisplayed(comparison) }
                    : nil
                ImageDiffSurface(
                    comparison: comparison,
                    path: pane.path,
                    store: model.thumbnailDisplay,
                    onPresented: onPresented)
            } else if case .image(let imagePreview) = pane.preview {
                VStack(spacing: 12) {
                    ThumbnailSurface(
                        imagePreview.thumbnail, store: model.thumbnailDisplay,
                        label: L10n.text("Image preview")
                    ).frame(maxWidth: .infinity, maxHeight: .infinity)
                    if isReview {
                        Text(
                            L10n.text(
                                "Current image. Visual comparison is not available.")
                        )
                        .font(.system(size: 11)).foregroundStyle(LoffoPalette.secondary)
                    }
                    if imagePreview.frameCount > 1 {
                        Text(L10n.text("Showing only the first frame."))
                            .font(.system(size: 11)).foregroundStyle(LoffoPalette.secondary)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if case .pdf(let preview) = pane.preview {
                PDFPreviewSurface(preview: preview, store: model.thumbnailDisplay)
            } else if case .video(let playback) = pane.preview {
                VideoPreviewSurface(playback: playback, showsDiff: isReview)
            } else if case .loading(let mediaKind) = pane.preview {
                ProgressView(previewLoadingTitle(mediaKind))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if case .unavailable(let mediaKind, let error) = pane.preview {
                ContentUnavailableView(
                    previewUnavailableTitle(mediaKind),
                    systemImage: previewSymbol(mediaKind),
                    description: Text(error)
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if case .patch = pane.destination?.kind, pane.presentation?.text.isEmpty == true {
                ContentUnavailableView(L10n.text("No differences in this file"), systemImage: "equal")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if pane.isSource, !canPreview(pane),
                pane.presentation != nil
                    || (pane.failure == nil
                        && pane.path.map { PreviewMediaKind.classify(path: $0) == nil } == true)
            {
                // Keep a single TextKit surface through cold and warm reads in this group.
                sourceEditor(pane.presentation, pane: pane)
            } else if let presentation = pane.presentation {
                if isReview, usesSideBySideDiff && fitsSplitDiff {
                    if presentation.sideBySide != nil {
                        let titles = model.sideBySideColumnTitles
                        SideBySideDiffView(
                            presentation: presentation, navigation: pane.navigation,
                            hunkCursor: pane.cursor,
                            accessibilityName: pane.path ?? L10n.text("Code"),
                            syntaxTheme: editorThemes.theme, processingAdmission: model.processingAdmission,
                            editorContentIndexCache: model.editorContentIndexCache,
                            beforeTitle: titles.before,
                            afterTitle: titles.after,
                            onColumnDisplay: { model.columnDisplayChanged($0, owner: $1, presentation: $2) },
                            beforeReading: pane.item?.splitBookmarks.before,
                            afterReading: pane.item?.splitBookmarks.after)
                    } else if model.isPreparingSideBySide {
                        ProgressView(L10n.text("Preparing side-by-side diff…"))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView(
                            L10n.text("Side-by-side view unavailable"),
                            systemImage: "rectangle.split.2x1",
                            description: Text(
                                model.sideBySidePreparationError
                                    ?? L10n.text("The side-by-side diff could not be prepared."))
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if canPreview(pane), let markdown {
                    MarkdownDocumentSurface(
                        presentation: presentation, parser: markdown,
                        isPreviewing: pane.side ? $companionMarkdown : $primaryMarkdown,
                        syntax: markdownSyntax,
                        isWindowVisible: isWindowVisible, navigationID: pane.navigation?.id,
                        tabBookmark: pane.item?.bookmark,
                        onOpenRelativeLink: { handleMarkdownRelativeLink($0) }
                    ) { session in
                        VStack(spacing: 0) {
                            if pane.presentation?.syntaxLimited == true { syntaxWarning }
                            sourceEditor(presentation, pane: pane, readingSession: session)
                        }
                    }
                    .id(model.root?.appending(path: pane.path ?? ""))
                } else {
                    sourceEditor(presentation, pane: pane)
                }
            } else if isReview, let changesError = model.changesError {
                ContentUnavailableView(
                    L10n.text("Changes unavailable"), systemImage: "exclamationmark.triangle",
                    description: Text(changesError)
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isReview && pane.path == nil {
                changesSelectionPrompt
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if pane.path != nil && pane.failure == nil {
                // A cold read is pending, not a failed preview. Keep the content surface stable.
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(L10n.text("Loading file"))
            } else {
                ContentUnavailableView(
                    L10n.text(pane.path == nil ? "Select a file" : "No preview"),
                    systemImage: "doc.text",
                    description: Text(
                        L10n.text(
                            pane.path == nil
                                ? "Open a file from the project tree."
                                : "The file could not be loaded."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder private var changesSelectionPrompt: some View {
        switch model.changesIndicator {
        case .clean:
            ContentUnavailableView(
                model.cleanChangesTitle, systemImage: "checkmark",
                description: Text(L10n.text("Save a change in your editor to see it here."))
            )
        case .checking:
            ProgressView(L10n.text("Checking for changes"))
        case .unavailable, .hidden:
            ContentUnavailableView(
                L10n.text("Changes unavailable"), systemImage: "exclamationmark.triangle")
        case .partial(0):
            ContentUnavailableView(
                L10n.text("No reviewable changes"), systemImage: "doc.text.magnifyingglass",
                description: model.changesWarning.map { Text($0) })
        case .count, .partial:
            ContentUnavailableView(
                L10n.text("Select a file"), systemImage: "doc.text",
                description: Text(L10n.text("Choose a file in Changes to review its diff."))
            )
        }
    }

    private var syntaxWarning: some View {
        Label(
            L10n.text("Syntax highlighting is incomplete for this file."),
            systemImage: "exclamationmark.circle"
        )
        .font(.system(size: 11)).foregroundStyle(LoffoPalette.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(LoffoPalette.selection)
    }

    private func sourceEditor(
        _ presentation: CodePresentation?, pane: EditorPane, readingSession: EditorReadingSession? = nil
    )
        -> some View
    {
        CodeEditor(
            presentation: presentation, navigation: pane.navigation,
            accessibilityName: presentation == nil
                ? L10n.text("Loading file") : (pane.path ?? L10n.text("Code")),
            syntaxTheme: editorThemes.theme, processingAdmission: model.processingAdmission,
            editorContentIndexCache: model.editorContentIndexCache,
            readingSession: readingSession ?? pane.item?.bookmark,
            onDisplayChange: pane.route == .workspace && model.showsDiff ? reviewDisplay : nil)
    }

    private func reviewDisplay(_ owner: UUID, _ id: UUID?) {
        model.columnDisplayChanged(nil, owner: owner, presentation: id)
    }

    private func paneDivider(
        title: String, value: CGFloat,
        onAdjust: @escaping (AccessibilityAdjustmentDirection) -> Void,
        onChange: @escaping (CGFloat) -> Void,
        onBegin: @escaping () -> Void, onEnd: @escaping () -> Void
    ) -> some View {
        Rectangle().fill(.clear).frame(width: 5).overlay {
            Rectangle()
                .fill(LoffoPalette.border.opacity(isDividerHovered ? 1.0 : 0.8))
                .frame(width: isDividerHovered ? 1.5 : 0.5)
        }.contentShape(Rectangle()).gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if sidebarDragOrigin == nil { onBegin() }
                    onChange(value.translation.width)
                }
                .onEnded { _ in onEnd() }
        ).onHover { hovering in
            isDividerHovered = hovering
        }
        .loffoCursor(.resizeLeftRight)
        .accessibilityElement()
        .accessibilityLabel(L10n.text(title))
        .accessibilityValue(L10n.format("Sidebar width, %ld points", Int(value.rounded())))
        .accessibilityAdjustableAction(onAdjust)
    }

    func openProjectURL(_ url: URL) {
        Task { await model.open(url) }
    }

    func focusFilter() {
        overlays.openQuickOpen()
    }

    private func previewLoadingTitle(_ kind: PreviewMediaKind) -> String {
        switch kind {
        case .image: L10n.text("Loading image preview…")
        case .pdf: L10n.text("Loading PDF preview…")
        case .video: L10n.text("Loading video preview…")
        }
    }

    private func previewUnavailableTitle(_ kind: PreviewMediaKind) -> String {
        switch kind {
        case .image: L10n.text("Image preview unavailable")
        case .pdf: L10n.text("PDF preview unavailable")
        case .video: L10n.text("Video preview unavailable")
        }
    }

    private func previewSymbol(_ kind: PreviewMediaKind) -> String {
        switch kind {
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .video: "video"
        }
    }

    private func dismissFilter() {
        overlays.dismiss(restoringFocusIn: hostWindow)
        filter = ""
    }

    private func openStagingRow(_ id: StagingRow.ID) {
        if model.focusesSideEditor, let row = model.staging.rows.byID[id] {
            model.openEditor(EditorDestination(path: row.path, kind: .index(id)), toSide: true)
        } else {
            model.showDocumentTab()
            model.staging.selectFile(id)
        }
    }

    private func openSearchMatch(path: String, line: Int, query: String) {
        if !query.isEmpty {
            findSession.isCaseSensitive = model.projectSearchSession.isCaseSensitive
            findSession.isRegex = model.projectSearchSession.isRegex
            findSession.open(seeding: query)
        }
        model.openEditor(
            EditorDestination(path: path, kind: .source),
            toSide: model.focusesSideEditor,
            initialNavigation: CodeNavigation.sourceLine(line))
    }

    private func openQuickFile(_ path: String, line: Int? = nil) {
        if model.staging.active {
            if let id = model.stagingRowForOpening(path: model.staging.rows.rawPath(path)) {
                openStagingRow(id)
                if let line, line >= 1 {
                    model.navigateToSourceLine(line)
                }
            }
            dismissFilter()
            return
        }
        let nav = line.flatMap { $0 >= 1 ? CodeNavigation.sourceLine($0) : nil }
        model.openEditor(
            EditorDestination(path: path, kind: model.showsDiff ? .changes : .source),
            toSide: model.focusesSideEditor,
            initialNavigation: nav)
        dismissFilter()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { Task { await model.open(url) } }
    }

    func chooseSyntaxTheme() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await editorThemes.importFile(url)
            } catch is CancellationError {
                return
            } catch {
                themeImportFailed = true
            }
        }
    }
}
