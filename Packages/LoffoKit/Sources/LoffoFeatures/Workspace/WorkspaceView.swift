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
    @State var fitsSplitDiff = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: WorkspaceModel
    private let markdown: (any MarkdownPreviewing)?
    private let markdownSyntax: (any SyntaxProviding)?
    @AppStorage("Loffo.diffDisplayMode.sideBySide") var usesSideBySideDiff = false
    @State private var primaryMarkdown = false
    @State private var companionMarkdown = false
    @State private var windowFill = WindowFill()
    @State private var isWindowVisible = true
    @State var showsHistory = false
    @State var showsOutline = false
    enum OutlineState {
        case preparing
        case ready(UUID, DocumentOutline)
        case failed(UUID)
    }
    @State var outlineState: OutlineState = .preparing
    @State private var filter = ""
    @State private var showsFilter = false
    @State var isSidebarCollapsed = false
    @State private var sidebarWidth = LoffoMetrics.sidebar
    @State private var sidebarDragOrigin: CGFloat?
    @ObservedObject var editorThemes: EditorThemeSettings
    @State private var themeImportFailed = false
    @State private var isFileNameHovered = false
    @StateObject private var copyPathFeedback = CopyPathFeedback()
    @FocusState private var copyPathFocused: Bool
    public init(
        model: WorkspaceModel, markdown: (any MarkdownPreviewing)? = nil,
        markdownSyntax: (any SyntaxProviding)? = nil
    ) {
        self.model = model
        self.editorThemes = model.editorThemes
        self.markdown = markdown
        self.markdownSyntax = markdownSyntax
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

    public var body: some View {
        HStack(spacing: 0) {
            navigationRail.disabled(model.folderOpenError != nil)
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
        }
        .environment(\.markdownTableAdmission, model.processingAdmission)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.root != nil { statusBar }
        }
        .environment(\.windowFill, windowFill)
        .overlay {
            if showsFilter {
                QuickOpenPanel(
                    query: $filter,
                    listing: model.quickOpenListing, navigationIndices: model.navigationIndices,
                    filesRevision: model.quickOpenRevision, admission: model.processingAdmission,
                    onOpen: { path, revision in
                        guard showsFilter, revision == model.quickOpenRevision else { return }
                        openQuickFile(path)
                    },
                    onDismiss: dismissFilter)
            }
        }
        .font(LoffoTypography.listRow)
        .foregroundStyle(LoffoPalette.text)
        .background(LoffoPalette.canvas)
        .tint(LoffoPalette.accent)
        .preferredColorScheme(.light)
        .frame(minWidth: Self.minimumWindowSize.width, minHeight: Self.minimumWindowSize.height)
        .ignoresSafeArea()
        .background(
            WorkspaceWindowLifecycle(
                visibilityChanged: {
                    isWindowVisible = $0
                    model.setVisible($0)
                }, closing: model.close)
        )
        .onChange(of: showsHistory) { model.setFileHistoryPresented(showsHistory) }
        .onChange(of: model.root) { showsHistory = false }
        .onChange(of: model.focusesSideEditor) {
            showsHistory = false
            showsOutline = false
        }
        .onChange(of: usesSideBySideDiff, initial: true) {
            model.setSideBySideEnabled(usesSideBySideDiff && fitsSplitDiff)
        }
        .onChange(of: model.focusedPane.destination, initial: true) {
            showsHistory = false
            showsOutline = false
            copyPathFeedback.reset()
        }
        .task(id: showsOutline ? model.focusedPane.presentation?.id : nil) {
            await prepareOutline()
        }
        .onDisappear {
            copyPathFeedback.reset()
            model.close()
        }
        .alert(L10n.text("Could not import theme"), isPresented: $themeImportFailed) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: {
            Text(L10n.text("Choose a valid VS Code or Zed theme JSON file."))
        }
        .focusedSceneValue(\.workspaceOpenFolder, chooseFolder)
        .focusedSceneValue(\.workspaceCycleTab, showsFilter ? nil : model.tabCycleAction)
    }

    private var navigationRail: some View {
        VStack(spacing: 10) {
            Color.clear.frame(height: LoffoMetrics.railTopInset)
            BrandMark().frame(height: LoffoMetrics.header, alignment: .bottom)
                .padding(.bottom, LoffoMetrics.brandBottomSpacing)
            railButton("folder", title: "Files", active: !isSidebarCollapsed && !model.showsDiff) {
                selectSidebar(diff: false)
            }
            .keyboardShortcut("b", modifiers: [.command])
            railButton("branch", title: "Changes", active: !isSidebarCollapsed && model.showsDiff) {
                selectSidebar(diff: true)
            }
            railButton("magnifyingglass", title: "Filter files", active: false) { focusFilter() }
                .keyboardShortcut("p", modifiers: [.command])
            Spacer()
        }
        .frame(width: LoffoMetrics.rail)
        .frame(maxHeight: .infinity)
        .background(LoffoPalette.navigationSurface)
        .overlay(alignment: .trailing) {
            Rectangle().fill(LoffoPalette.border).frame(width: 0.5)
        }
    }

    private func selectSidebar(diff: Bool) {
        if diff { model.focusesSideEditor = false }
        let collapse = model.showsDiff == diff && !isSidebarCollapsed
        setSidebarCollapsed(collapse)
        if !collapse { model.setDiff(diff) }
    }

    private func setSidebarCollapsed(_ collapsed: Bool) {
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
            Group {
                if icon == "branch" {
                    BranchSymbol().fill(active ? LoffoPalette.accent : LoffoPalette.secondary)
                        .frame(width: 16, height: 18)
                } else {
                    Image(systemName: icon).font(.system(size: 17, weight: .light))
                }
            }
            .foregroundStyle(active ? LoffoPalette.accent : LoffoPalette.secondary)
            .frame(width: 40, height: 36)
            .contentShape(Rectangle())
            .background(
                active ? LoffoPalette.selection.opacity(0.65) : .clear,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(alignment: .bottomTrailing) {
                if icon == "branch", let badge = changesBadge {
                    Text(badge).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                        .background(LoffoPalette.accent, in: Capsule())
                        .offset(x: 2, y: 2).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }.buttonStyle(.plain).help(icon == "branch" ? changesIndicatorDescription : L10n.text(title))
            .accessibilityLabel(L10n.text(title))
            .accessibilityValue(icon == "branch" ? changesIndicatorDescription : "")
    }

    var changesBadge: String? {
        switch model.changesIndicator {
        case .count(let count): count > 99 ? "99+" : String(count)
        case .partial(let count): count == 0 ? "!" : (count > 99 ? "99+" : String(count))
        case .checking:
            model.previousChangesBadgeCount.map { $0 > 99 ? "99+" : String($0) }
        case .unavailable: "!"
        case .hidden, .clean: nil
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
            L10n.format(count == 1 ? "%ld file changed" : "%ld files changed", count)
        }
    }

    private var gitLogButton: some View {
        Button {
            model.setGitLogPresented(true)
        } label: {
            CommitGraphIcon()
                .frame(width: 16, height: 16)
                .padding(.horizontal, 6)
                .frame(minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(model.isGitLogPresented ? LoffoPalette.accent : LoffoPalette.secondary)
        .accessibilityAddTraits(model.isGitLogPresented ? [.isSelected] : [])
        .accessibilityLabel(L10n.text("Git Graph"))
        .help(L10n.text("Git Graph"))
    }

    private var repositoryHeader: some View {
        HStack(spacing: 8) {
            Text(projectDisplayName).font(LoffoTypography.workspaceTitle).foregroundStyle(LoffoPalette.text)
                .lineLimit(1).truncationMode(.middle).accessibilityLabel(projectDisplayName)
            Spacer(minLength: 0).frame(height: LoffoMetrics.header).background(WindowTitleBarBackground())
            if model.folderOpenError == nil {
                let pane = model.focusedPane
                if model.showsDiff && isSidebarCollapsed { gitLogButton }
                if pane.route != .graph {
                    if pane.isComparison || (pane.destination == nil && model.showsDiff) {
                        documentToolbarContent(compact: true)
                    } else {
                        readerToolbarContent
                    }
                }
            }
        }.padding(.leading, 28).padding(.trailing, 24).frame(height: LoffoMetrics.header)
    }

    private var statusBar: some View {
        let pane = model.focusedPane
        let currentError = pane.failure
        let updating = model.isRefreshingFiles || pane.loading
        return HStack(spacing: 12) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.branch")
                Text(L10n.text(model.branchLabel)).lineLimit(1).truncationMode(.middle)
                    .help(model.branchLabel)
            }
            .accessibilityElement(children: .combine)

            if let label = pane.scopeLabel {
                Label(label, systemImage: "arrow.left.arrow.right").lineLimit(1).help(label)
            }

            HStack(spacing: 5) {
                Circle()
                    .fill(currentError == nil && model.monitoringAvailable ? LoffoPalette.added : .orange)
                    .frame(width: 5, height: 5)
                Text(
                    L10n.text(
                        !model.monitoringAvailable
                            ? "File monitoring unavailable"
                            : (updating ? "Updating" : "Watching files")
                    )
                )
                .lineLimit(1)
            }

            Spacer(minLength: 8).frame(height: LoffoMetrics.statusBar).background(WindowTitleBarBackground())

            if pane.route == .graph {
                Text(L10n.text("Git Graph"))
            } else {
                if let path = pane.path {
                    HStack(spacing: 5) {
                        Text(path).lineLimit(1).truncationMode(.middle).help(path)
                        Button {
                            copyPathFeedback.copy(path) { value in
                                NSPasteboard.general.clearContents()
                                return NSPasteboard.general.setString(value, forType: .string)
                            }
                        } label: {
                            Image(systemName: copyPathFeedback.isCopied ? "checkmark" : "square.on.square")
                                .font(.system(size: 10))
                                .foregroundStyle(
                                    copyPathFeedback.isCopied ? LoffoPalette.added : LoffoPalette.text
                                )
                                .frame(width: 18, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focused($copyPathFocused)
                        .opacity(isFileNameHovered || copyPathFeedback.isCopied || copyPathFocused ? 1 : 0)
                        .allowsHitTesting(isFileNameHovered || copyPathFeedback.isCopied || copyPathFocused)
                        .help(L10n.text(copyPathFeedback.isCopied ? "Copied" : "Copy path"))
                        .accessibilityLabel(L10n.text(copyPathFeedback.isCopied ? "Copied" : "Copy path"))
                    }
                    .frame(maxWidth: 420, alignment: .trailing)
                    .contentShape(Rectangle())
                    .onHover { isFileNameHovered = $0 }
                }

                if let fileExtension = pane.path.map({
                    URL(fileURLWithPath: $0).pathExtension.uppercased()
                }), !fileExtension.isEmpty {
                    Text(fileExtension).font(LoffoTypography.section).lineLimit(1)
                        .help(L10n.format("File type: %@", fileExtension))
                }
                if pane.path != nil
                    && pane.presentation != nil
                {
                    Text(L10n.text("UTF-8")).monospacedDigit()
                    if pane.isSource {
                        Image(systemName: "lock").help(L10n.text("Read only"))
                    }
                }
            }
        }
        .font(LoffoTypography.metadata)
        .foregroundStyle(LoffoPalette.secondary)
        .padding(.horizontal, 12)
        .frame(height: LoffoMetrics.statusBar)
        .background(LoffoPalette.canvas)
        .overlay(alignment: .top) { Rectangle().fill(LoffoPalette.border).frame(height: 0.5) }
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
                WorkspaceSidebar(
                    model: model, filter: $filter, isCollapsed: isSidebarCollapsed,
                    openStagingRow: openStagingRow, openFile: openQuickFile
                ).frame(width: displayedWidth)
                    .clipped().opacity(isSidebarCollapsed ? 0 : 1)
                    .transition(.move(edge: .leading).combined(with: .opacity))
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
            }.frame(minWidth: 400)
                .background(model.showsDiff ? LoffoPalette.comparisonSurface : LoffoPalette.surface)
                .clipShape(
                    RoundedRectangle(cornerRadius: editorCornerRadius, style: .circular)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: editorCornerRadius, style: .circular).stroke(
                        LoffoPalette.border.opacity(0.3), lineWidth: 0.5)
                )
                .padding(.trailing, model.showsDiff ? 4 : 0)
        }.padding(.trailing, 4)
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
        return VStack(spacing: 0) {
            if side || model.staging.active || !model.tabs.items.isEmpty
                || (!model.graphOnSide && model.historyTab != .closed)
            {
                EditorTabStrip(model: model, side: side).equatable()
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
            if case .image(let imagePreview) = pane.preview {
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
                        SideBySideDiffView(
                            presentation: presentation, navigation: pane.navigation,
                            hunkCursor: pane.cursor,
                            accessibilityName: pane.path ?? L10n.text("Code"),
                            syntaxTheme: editorThemes.theme, processingAdmission: model.processingAdmission,
                            editorContentIndexCache: model.editorContentIndexCache,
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
                        tabBookmark: pane.item?.bookmark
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
            Rectangle().fill(LoffoPalette.border.opacity(0.7)).frame(width: 1)
        }.contentShape(Rectangle()).gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if sidebarDragOrigin == nil { onBegin() }
                    onChange(value.translation.width)
                }
                .onEnded { _ in onEnd() }
        ).onHover { hovering in
            if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .accessibilityElement()
        .accessibilityLabel(L10n.text(title))
        .accessibilityValue(L10n.format("Sidebar width, %ld points", Int(value.rounded())))
        .accessibilityAdjustableAction(onAdjust)
    }

    private func folderRecovery(error: String) -> some View {
        VStack(spacing: 18) {
            Text(L10n.text("Folder unavailable")).font(LoffoTypography.welcomeTitle)
            Text(error).font(LoffoTypography.body).foregroundStyle(LoffoPalette.secondary)
                .multilineTextAlignment(.center).textSelection(.enabled)
            HStack(spacing: 12) {
                Button(L10n.text("Try Again")) { model.reload() }
                Button(L10n.text("Open Folder…"), action: chooseFolder).buttonStyle(.borderedProminent)
            }.font(LoffoTypography.control)
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Text(L10n.text("A clear view of your code.")).font(LoffoTypography.welcomeTitle)
            Text(L10n.text("Open a local project to read files and follow changes."))
                .font(LoffoTypography.body).foregroundStyle(LoffoPalette.secondary)
            Button(L10n.text("Open Folder…"), action: chooseFolder)
                .font(LoffoTypography.control).buttonStyle(.borderedProminent)
            Text(L10n.text("Local. Read only. No account required.")).font(LoffoTypography.metadata)
                .foregroundStyle(
                    LoffoPalette.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    func focusFilter() {
        showsFilter = true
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
        showsFilter = false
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

    private func openQuickFile(_ path: String) {
        if model.staging.active {
            if let id = model.stagingRowForOpening(path: model.staging.rows.rawPath(path)) {
                openStagingRow(id)
            }
            dismissFilter()
            return
        }
        model.openEditor(
            EditorDestination(path: path, kind: model.showsDiff ? .changes : .source),
            toSide: model.focusesSideEditor)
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
