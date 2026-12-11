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
    @State private var fitsSplitDiff = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var model: WorkspaceModel
    private let markdown: (any MarkdownPreviewing)?
    private let markdownSyntax: (any SyntaxProviding)?
    @AppStorage("Loffo.diffDisplayMode.sideBySide") private var usesSideBySideDiff = false
    @State private var showsMarkdownPreview = false
    @State private var isWindowVisible = true
    @State private var showsHistory = false
    @State private var showsOutline = false
    private enum OutlineState {
        case preparing
        case ready(UUID, DocumentOutline)
        case failed(UUID)
    }
    @State private var outlineState: OutlineState = .preparing
    @State private var filter = ""
    @State private var showsFilter = false
    @State private var isSidebarCollapsed = false
    @State private var sidebarWidth = LoffoMetrics.sidebar
    @State private var sidebarDragOrigin: CGFloat?
    @ObservedObject private var editorThemes: EditorThemeSettings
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

    private var canPreviewMarkdown: Bool {
        guard markdown != nil, !model.showsDiff, let path = model.selected else { return false }
        return MarkdownPreview.supports(path: path)
    }

    private var isMarkdownPreviewSelected: Bool { canPreviewMarkdown && showsMarkdownPreview }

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
        .onChange(of: usesSideBySideDiff, initial: true) {
            model.setSideBySideEnabled(usesSideBySideDiff && fitsSplitDiff)
        }
        .onChange(of: model.displayedDocumentPath, initial: true) {
            if model.selected == nil { showsHistory = false }
            copyPathFeedback.reset()
        }
        .task(id: showsOutline ? model.presentation?.id : nil) {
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
            Spacer(minLength: 0)
            if model.folderOpenError == nil {
                if model.focusesSideEditor {
                    Button(action: { showsFilter = true }) { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.plain).accessibilityLabel(L10n.text("Filter files"))
                } else if model.showsDiff {
                    if isSidebarCollapsed { gitLogButton }
                    if !model.graphVisible(side: false) && !model.showingHistoricalPatch {
                        documentToolbarContent(compact: true)
                    }
                } else {
                    readerToolbarContent
                }
            }
        }.padding(.leading, 28).padding(.trailing, 24).frame(height: LoffoMetrics.header)
    }

    private var statusBar: some View {
        let currentError = model.staging.active ? model.staging.error : model.error
        let updating =
            model.isRefreshingFiles || (model.staging.active ? model.staging.loading : model.isUpdating)
        return HStack(spacing: 12) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.branch")
                Text(L10n.text(model.branchLabel)).lineLimit(1).truncationMode(.middle)
                    .help(model.branchLabel)
            }
            .accessibilityElement(children: .combine)

            if model.staging.active, let group = model.staging.selection?.group {
                Text(
                    L10n.text(
                        group == .staged
                            ? "HEAD → Index" : group == .conflicts ? "Conflicts" : "Index → Working Tree")
                )
                .lineLimit(1)
            } else if model.showsDiff, !model.staging.active, let baseline = model.displayedBaselineLabel {
                Label(L10n.text(baseline), systemImage: "arrow.left.arrow.right")
                    .lineLimit(1)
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

            Spacer(minLength: 8)

            if model.graphVisible(side: model.focusesSideEditor) {
                Text(L10n.text("Git Graph"))
            } else {
                if let path = model.focusedDocumentPath {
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

                if let fileExtension = model.focusedDocumentPath.map({
                    URL(fileURLWithPath: $0).pathExtension.uppercased()
                }), !fileExtension.isEmpty {
                    Text(fileExtension).font(LoffoTypography.section).lineLimit(1)
                        .help(L10n.format("File type: %@", fileExtension))
                }
                if model.focusedDocumentPath != nil
                    && (!model.staging.active || model.staging.presentation != nil)
                {
                    Text(L10n.text("UTF-8")).monospacedDigit()
                    if !model.showsDiff {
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
                    openFile: openQuickFile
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
                            companionEditor
                            mainEditorGroup
                        } else {
                            mainEditorGroup
                            companionEditor
                        }
                    }
                } else {
                    mainEditorGroup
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

    private var mainEditorGroup: some View {
        primaryEditor.frame(minWidth: 180)
            .modifier(EditorDropArea(model: model, side: false))
            .environment(
                \.loffoEditorFocused,
                { [weak model] in
                    if model?.focusesSideEditor == true { model?.focusesSideEditor = false }
                })
    }

    private var companionEditor: some View {
        VStack(spacing: 0) {
            EditorTabStrip(model: model, side: true).equatable()
            Group {
                if model.graphVisible(side: true) {
                    GitLogPanel(model: model)
                } else if let side = model.sideTabs.current {
                    switch side.id.kind {
                    case .patch: ComparisonTabPanel(model: model, item: side).id(side.id)
                    case .changes, .index:
                        if isWindowVisible {
                            ComparisonTabPanel(
                                model: model, item: side, revision: model.comparisonTabRevision
                            ).id(side.id)
                        }
                    case .source:
                        SideEditorSurface(model: model, item: side, visible: isWindowVisible)
                            .id(isWindowVisible).id(side.id)
                    }
                }
            }.loffoScrollCornerClearance(editorCornerRadius, edges: [.bottom, .trailing])
                .simultaneousGesture(
                    TapGesture().onEnded { if model.hasSideGroup { model.focusesSideEditor = true } })
        }.frame(minWidth: 180)
            .modifier(EditorDropArea(model: model, side: true))
            .environment(
                \.loffoEditorFocused,
                { [weak model] in
                    if model?.hasSideGroup == true && model?.focusesSideEditor == false {
                        model?.focusesSideEditor = true
                    }
                })
    }

    private var primaryEditor: some View {
        VStack(spacing: 0) {
            if !model.tabs.items.isEmpty || (!model.graphOnSide && model.historyTab != .closed) {
                EditorTabStrip(model: model).equatable()
            }
            Group {
                if model.graphVisible(side: false) {
                    GitLogPanel(model: model)
                } else if model.staging.active {
                    stagingSurface
                } else if let tab = model.tabs.current, case .patch = tab.id.kind {
                    ComparisonTabPanel(model: model, item: tab).id(tab.id)
                } else if let tab = model.tabs.current, case .index = tab.id.kind {
                    if isWindowVisible {
                        ComparisonTabPanel(model: model, item: tab, revision: model.comparisonTabRevision).id(
                            tab.id)
                    }
                } else {
                    documentSurface.id(model.tabs.active)
                }
            }
            .loffoScrollCornerClearance(editorCornerRadius, edges: [.bottom, .trailing])
            .simultaneousGesture(TapGesture().onEnded { model.focusesSideEditor = false })
        }
    }

    private var stagingSurface: some View {
        StagingComparisonSurface(
            model: model, split: usesSideBySideDiff && fitsSplitDiff, theme: editorThemes.theme
        )
        .id(usesSideBySideDiff && fitsSplitDiff)
        .id(model.staging.selection)
        .id(model.staging.opened)
    }

    private var documentSurface: some View {
        VStack(spacing: 0) {
            if case .none = model.filePreview, let error = model.error {
                VStack(alignment: .leading, spacing: 4) {
                    Label(
                        model.isPresentationStale
                            ? L10n.text("Showing the last readable version.") : error,
                        systemImage: "exclamationmark.circle"
                    )
                    .font(.system(size: 11)).foregroundStyle(LoffoPalette.secondary)
                    if model.isPresentationStale {
                        Text(error).font(.system(size: 11))
                            .foregroundStyle(LoffoPalette.secondary)
                    }
                }
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .padding(12).background(LoffoPalette.selection)
            }
            if model.syntaxLimited && !canPreviewMarkdown { syntaxWarning }
            if case .image(let imagePreview) = model.filePreview {
                VStack(spacing: 12) {
                    ThumbnailSurface(
                        imagePreview.thumbnail, store: model.thumbnailDisplay,
                        label: L10n.text("Image preview")
                    ).frame(maxWidth: .infinity, maxHeight: .infinity)
                    if model.showsDiff {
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
            } else if case .pdf(let preview) = model.filePreview {
                PDFPreviewSurface(preview: preview, store: model.thumbnailDisplay)
            } else if case .video(let playback) = model.filePreview {
                VideoPreviewSurface(playback: playback, showsDiff: model.showsDiff)
            } else if case .loading(let mediaKind) = model.filePreview {
                ProgressView(previewLoadingTitle(mediaKind))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if case .unavailable(let mediaKind, let error) = model.filePreview {
                ContentUnavailableView(
                    previewUnavailableTitle(mediaKind),
                    systemImage: previewSymbol(mediaKind),
                    description: Text(error)
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let presentation = model.presentation {
                if model.showsDiff, usesSideBySideDiff && fitsSplitDiff {
                    if presentation.sideBySide != nil {
                        SideBySideDiffView(
                            presentation: presentation, navigation: model.navigation,
                            hunkCursor: model.hunkCursor,
                            accessibilityName: model.selected ?? L10n.text("Code"),
                            syntaxTheme: editorThemes.theme, processingAdmission: model.processingAdmission,
                            editorContentIndexCache: model.editorContentIndexCache,
                            onColumnDisplay: { model.columnDisplayChanged($0, owner: $1, presentation: $2) })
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
                } else if canPreviewMarkdown, let markdown {
                    MarkdownDocumentSurface(
                        presentation: presentation, parser: markdown, isPreviewing: $showsMarkdownPreview,
                        syntax: markdownSyntax,
                        isWindowVisible: isWindowVisible, navigationID: model.navigation?.id,
                        tabBookmark: model.tabs.current?.bookmark
                    ) { session in
                        VStack(spacing: 0) {
                            if model.syntaxLimited { syntaxWarning }
                            sourceEditor(presentation, readingSession: session)
                        }
                    }
                    .id(model.root?.appending(path: model.selected ?? ""))
                } else {
                    sourceEditor(presentation)
                }
            } else if model.showsDiff, let changesError = model.changesError {
                ContentUnavailableView(
                    L10n.text("Changes unavailable"), systemImage: "exclamationmark.triangle",
                    description: Text(changesError)
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.showsDiff && model.selected == nil {
                changesSelectionPrompt
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.selected != nil && model.error == nil {
                // A cold read is pending, not a failed preview. Keep the content surface stable.
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(L10n.text("Loading file"))
            } else {
                ContentUnavailableView(
                    L10n.text(model.selected == nil ? "Select a file" : "No preview"),
                    systemImage: "doc.text",
                    description: Text(
                        L10n.text(
                            model.selected == nil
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

    private func sourceEditor(_ presentation: CodePresentation, readingSession: EditorReadingSession? = nil)
        -> some View
    {
        CodeEditor(
            presentation: presentation, navigation: model.navigation,
            accessibilityName: model.selected ?? L10n.text("Code"),
            syntaxTheme: editorThemes.theme, processingAdmission: model.processingAdmission,
            editorContentIndexCache: model.editorContentIndexCache,
            readingSession: readingSession ?? model.tabs.current?.bookmark,
            onDisplayChange: { owner, id in model.columnDisplayChanged(nil, owner: owner, presentation: id) })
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

    private var readerToolbarContent: some View {
        HStack(spacing: 8) {
            if canPreviewMarkdown { markdownPreviewToggle.padding(.trailing, 4) }

            Button {
                showsHistory.toggle()
            } label: {
                Label(L10n.text("History"), systemImage: "clock.arrow.circlepath")
                    .font(LoffoTypography.control)
            }
            .buttonStyle(.plain)
            .disabled(model.selected == nil)
            .accessibilityLabel(L10n.text("History"))
            .help(L10n.text("History"))
            .loffoPopover(isPresented: $showsHistory) {
                LoffoScrollView {
                    historyPanel.padding(18).frame(width: 300, alignment: .topLeading)
                }
                .frame(maxHeight: 520)
            }

            Button {
                showsOutline.toggle()
            } label: {
                Label(L10n.text("Outline"), systemImage: "list.bullet.indent")
                    .font(LoffoTypography.control)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Outline"))
            .help(L10n.text("Outline"))
            .loffoPopover(isPresented: $showsOutline) {
                outlinePopover
            }

            fileActionsMenu
        }
    }

    private var markdownPreviewToggle: some View {
        let selected = isMarkdownPreviewSelected
        let action = L10n.text(selected ? "Close Markdown preview" : "Show Markdown preview")
        return Button {
            showsOutline = false
            showsMarkdownPreview.toggle()
        } label: {
            MarkdownPreviewIcon()
                .stroke(style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                .frame(width: 17, height: 14)
                .foregroundStyle(selected ? LoffoPalette.accent : LoffoPalette.text)
                .frame(width: 28, height: 28)
                .background(
                    selected ? LoffoPalette.selection.opacity(0.7) : .clear, in: .rect(cornerRadius: 6)
                )
                .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(model.presentation == nil)
        .keyboardShortcut("v", modifiers: [.command, .shift])
        .accessibilityLabel(L10n.text("Markdown preview"))
        .accessibilityAddTraits(selected ? [.isToggle, .isSelected] : [.isToggle])
        .accessibilityIdentifier("markdown-preview-toggle")
        .help(action)
    }

    private func documentToolbarContent(compact: Bool) -> some View {
        let count = model.staging.active ? model.staging.presentation?.hunkStarts.count ?? 0 : model.hunkCount
        let cursor = model.staging.active ? model.staging.cursor : model.hunkCursor
        return HStack(spacing: compact ? 8 : 12) {
            if model.showsDiff && (model.staging.active || model.changesError == nil) {
                HStack(spacing: 10) {
                    Button {
                        model.navigateHunk(1)
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .accessibilityLabel(L10n.text("Next change")).help(L10n.text("Next change"))
                    .keyboardShortcut(.downArrow, modifiers: [.option])
                    Text("\(count == 0 ? 0 : cursor + 1) / \(count)")
                        .monospacedDigit()
                    Button {
                        model.navigateHunk(-1)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .accessibilityLabel(L10n.text("Previous change")).help(L10n.text("Previous change"))
                    .keyboardShortcut(.upArrow, modifiers: [.option])
                }.fixedSize(horizontal: true, vertical: false).disabled(count == 0).font(
                    LoffoTypography.metadata
                ).buttonStyle(.plain).padding(
                    .horizontal, 10
                ).padding(.vertical, 6)
                    .background(.black.opacity(0.015), in: RoundedRectangle(cornerRadius: 8))
                if fitsSplitDiff { diffModeToggle(compact: compact) }
                if !model.staging.active && (model.reviewed || model.canReview) {
                    reviewButton
                }
            }
            fileActionsMenu
        }
        .padding(.leading, compact ? 8 : 12)
    }

    private var reviewButton: some View {
        let title = L10n.text(model.reviewed ? "Reviewed" : "Mark as reviewed")
        let icon = model.reviewed ? "checkmark.circle.fill" : "circle"
        return Button {
            model.markReviewed()
        } label: {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: icon).fixedSize()
                Image(systemName: icon)
            }
            .font(LoffoTypography.control)
            .frame(minWidth: 24, minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("r", modifiers: [.command, .option])
        .disabled(model.reviewed)
        .accessibilityLabel(title)
        .help(title)
    }

    private var outlinePopover: some View {
        LoffoScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.text("File outline")).fontWeight(.medium)
                switch outlineState {
                case .ready(let id, .unsupported) where id == model.presentation?.id:
                    Text(L10n.text("Outline is unavailable for this file type."))
                        .foregroundStyle(LoffoPalette.secondary)
                case .ready(let id, .declarations(let symbols, let partial))
                where id == model.presentation?.id:
                    if partial {
                        Text(L10n.text("Showing a partial outline."))
                            .foregroundStyle(LoffoPalette.secondary)
                    } else if symbols.isEmpty {
                        Text(L10n.text("No recognized declarations in this file."))
                            .foregroundStyle(LoffoPalette.secondary)
                    }
                    ForEach(symbols) { symbol in
                        Button {
                            guard id == model.presentation?.id else { return }
                            model.navigateToLine(symbol.line)
                            showsOutline = false
                        } label: {
                            OutlineSymbolRow(name: symbol.displayText)
                        }
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                        .accessibilityLabel(symbol.displayText)
                    }
                case .failed(let id) where id == model.presentation?.id:
                    Text(L10n.text("The outline could not be prepared."))
                        .foregroundStyle(LoffoPalette.secondary)
                default:
                    if model.presentation == nil {
                        Text(L10n.text("Select a source file to view its outline."))
                            .foregroundStyle(LoffoPalette.secondary)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .padding(18)
            .frame(width: 360, alignment: .topLeading)
        }
        .frame(maxHeight: 520)
    }

    private var fileActionsMenu: some View {
        let reload =
            model.staging.active ? L10n.text("Reload Changes") : L10n.text("Reload File and Baseline")
        var items = [
            ToolbarMenuItem("reload", reload, icon: "arrow.clockwise"),
            ToolbarMenuItem("import", L10n.text("Import Editor Theme…"), icon: "square.and.arrow.down"),
            ToolbarMenuItem("reset", L10n.text("Use Default Syntax Theme"), icon: "paintpalette"),
            ToolbarMenuItem("filter", L10n.text("Filter Files"), icon: "line.3.horizontal.decrease"),
        ]
        if model.showsDiff && !model.staging.active {
            items.append(
                ToolbarMenuItem(
                    "context", L10n.text(model.expandsContext ? "Collapse Context" : "Show Full File"),
                    icon: "text.alignleft"))
        }
        return LoffoToolbarMenu(L10n.text("File actions"), icon: "ellipsis", items: items) { id in
            switch id {
            case "reload":
                if model.staging.active { model.refreshFiles(immediate: true) } else { model.reload() }
            case "import": chooseSyntaxTheme()
            case "reset": editorThemes.reset()
            case "filter": focusFilter()
            case "context": model.toggleContext()
            default: break
            }
        }
    }

    private func diffModeToggle(compact: Bool) -> some View {
        let currentMode = usesSideBySideDiff ? "Side-by-side diff" : "Unified diff"
        let nextMode = usesSideBySideDiff ? "Switch to unified diff" : "Switch to side-by-side diff"
        let icon = usesSideBySideDiff ? "rectangle.split.2x1" : "list.bullet"
        return Button {
            usesSideBySideDiff.toggle()
        } label: {
            Image(systemName: icon)
                .foregroundStyle(LoffoPalette.accent)
                .frame(width: compact ? 26 : 30, height: 28)
                .background(LoffoPalette.selection, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(L10n.text(nextMode))
        .accessibilityLabel(L10n.text("Toggle diff layout"))
        .accessibilityValue(L10n.text(currentMode))
        .accessibilityAddTraits(.isToggle)
    }

    @MainActor private func prepareOutline() async {
        guard showsOutline, let path = model.selected, let presentation = model.presentation else {
            outlineState = .preparing
            return
        }
        outlineState = .preparing
        do {
            let symbols =
                try await model.outlineProjectionCache?.outline(for: presentation, path: path) ?? .unsupported
            guard !Task.isCancelled, showsOutline, model.presentation?.id == presentation.id else { return }
            outlineState = .ready(presentation.id, symbols)
        } catch {
            guard !Task.isCancelled, showsOutline, model.presentation?.id == presentation.id else { return }
            outlineState = .failed(presentation.id)
        }
    }

    private var lastCommit: some View {
        CommitSummary(commits: model.history, error: model.historyError)
    }

    private var fileHistoryList: some View {
        FileHistoryList(commits: model.history, error: model.historyError)
    }

    private var historyPanel: some View {
        VStack(alignment: .leading, spacing: 20) {
            lastCommit
            Divider()
            fileHistoryList
        }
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

    private func focusFilter() {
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

    private func openQuickFile(_ path: String) {
        if model.staging.active {
            if let id = model.staging.rows.searchResult(path, group: model.staging.selection?.group) {
                model.showDocumentTab()
                model.staging.select(id)
            }
            dismissFilter()
            return
        }
        model.openEditor(
            EditorDestination(path: path, kind: model.showsDiff ? .changes : .source),
            toSide: model.focusesSideEditor)
        dismissFilter()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { Task { await model.open(url) } }
    }

    private func chooseSyntaxTheme() {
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

private struct BrandMark: View {
    private static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "LoffoMark", withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }()
    var body: some View {
        if let image = Self.image {
            Image(nsImage: image).resizable().scaledToFit()
                .frame(width: LoffoMetrics.brandMark, height: LoffoMetrics.brandMark)
                .accessibilityLabel(L10n.text("Loffo"))
        }
    }
}

struct PathTooltip: ViewModifier {
    let text: String
    @Binding var isPinned: Bool

    init(text: String, isPinned: Binding<Bool> = .constant(false)) {
        self.text = text
        _isPinned = isPinned
    }
    @State private var hover = PathTooltipHoverState()

    func body(content: Content) -> some View {
        content
            .onHover { hover.hoverChanged($0) }
            .task(id: hover.isHovering) {
                guard hover.isHovering else { return }
                do {
                    try await Task.sleep(for: .milliseconds(350))
                } catch {
                    return
                }
                hover.revealAfterDelay()
            }
            .loffoPopover(
                isPresented: presentation, arrowEdge: .leading, accessibilityTitle: text, cornerRadius: 7
            ) {
                PathTooltipCard(text: text)
            }
            .onAppear {
                #if DEBUG
                    if ProcessInfo.processInfo.environment["LOFFO_SMOKE_TOOLTIP"] == text {
                        hover.hoverChanged(true)
                        hover.revealAfterDelay()
                    }
                #endif
            }
            .onDisappear {
                hover.reset()
            }
    }

    private var presentation: Binding<Bool> {
        Binding(
            get: { hover.isPresented || isPinned },
            set: { visible in
                if visible {
                    hover.hoverChanged(true)
                    hover.revealAfterDelay()
                } else {
                    hover.hoverChanged(false)
                }
                if !visible { isPinned = false }
            })
    }
}

struct PathTooltipCard: View {
    let text: String

    private var textWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 11.5)
        let natural = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        return min(296, max(80, natural))
    }

    var body: some View {
        LoffoScrollView {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(LoffoPalette.text)
                .frame(width: textWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .frame(maxWidth: 320, maxHeight: 174)
        .fixedSize()
    }
}

struct OutlineSymbolRow: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.system(size: 11, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(width: 324, alignment: .leading)
            .clipped()
            .textSelection(.enabled)
            .help(name)
    }
}
