import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI
import UniformTypeIdentifiers

public struct WorkspaceView: View {
    public static let minimumWindowSize = CGSize(width: 720, height: 540)
    @State private var fitsSplitDiff = true
    @State private var changeDirectories: [String: String] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var model: WorkspaceModel
    private let markdown: (any MarkdownPreviewing)?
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
    @State private var expanded: Set<Substring> = []
    @State private var visibleFileRows: [FileTreeRow] = []
    @State private var sidebarMatches: SidebarMatches?
    @State private var fileTreeScrollView: NSScrollView?
    @State private var isSidebarCollapsed = false
    @State private var sidebarWidth = LoffoMetrics.sidebar
    @State private var sidebarDragOrigin: CGFloat?
    @ObservedObject private var editorThemes: EditorThemeSettings
    @State private var themeImportFailed = false
    @State private var isFileNameHovered = false
    @StateObject private var copyPathFeedback = CopyPathFeedback()
    @FocusState private var copyPathFocused: Bool
    public init(model: WorkspaceModel, markdown: (any MarkdownPreviewing)? = nil) {
        self.model = model
        self.editorThemes = model.editorThemes
        self.markdown = markdown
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
            navigationRail
            VStack(spacing: 0) {
                repositoryHeader
                if model.displayedRoot == nil { welcome } else { workspace }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.displayedRoot != nil { statusBar }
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
            WindowVisibility {
                isWindowVisible = $0
                model.setVisible($0)
            }
        )
        .onChange(of: showsHistory) { model.setFileHistoryPresented(showsHistory) }
        .onChange(of: model.root) {
            showsHistory = false
            expanded = FileTreeNode.ancestors(of: model.selected)
            rebuildVisibleFileRows()
        }
        .onChange(of: model.fileTreeRevision) { rebuildVisibleFileRows() }
        .onChange(of: model.showsDiff) { rebuildVisibleFileRows() }
        .onChange(of: isSidebarCollapsed) { rebuildVisibleFileRows() }
        .onChange(of: usesSideBySideDiff, initial: true) {
            model.setSideBySideEnabled(usesSideBySideDiff && fitsSplitDiff)
        }
        .task(id: model.showsDiff ? model.quickOpenRevision : nil) {
            changeDirectories = [:]
            guard model.showsDiff else { return }
            let files = model.changedFiles
            do {
                let titles = try await model.processingAdmission.run(bytes: max(65_536, files.count * 320)) {
                    try ChangedFileTitles.distinguishingParents(files)
                }
                try Task.checkCancellation()
                changeDirectories = titles
            } catch {
                // Each row can still display its full parent path.
            }
        }
        .onChange(of: model.selected, initial: true) {
            if model.selected == nil { showsHistory = false }
            copyPathFeedback.reset()
            let ancestors = FileTreeNode.ancestors(of: model.selected)
            if !ancestors.isSubset(of: expanded) {
                expanded.formUnion(ancestors)
                rebuildVisibleFileRows()
            }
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
        let collapse = model.showsDiff == diff && !isSidebarCollapsed
        setSidebarCollapsed(collapse)
        if !collapse { model.setDiff(diff) }
    }

    static func sidebarVisibilityTransaction(reduceMotion: Bool) -> Transaction {
        var transaction = Transaction(animation: reduceMotion ? nil : .easeInOut(duration: 0.2))
        transaction.disablesAnimations = reduceMotion
        return transaction
    }

    private func setSidebarCollapsed(_ collapsed: Bool) {
        guard collapsed != isSidebarCollapsed else { return }
        withTransaction(Self.sidebarVisibilityTransaction(reduceMotion: reduceMotion)) {
            isSidebarCollapsed = collapsed
        }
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
        case .clean: L10n.text("No changes")
        case .partial(let count):
            L10n.format("%ld reviewable changes; some paths are unavailable", count)
        case .count(let count):
            L10n.format(count == 1 ? "%ld file changed" : "%ld files changed", count)
        }
    }

    private var repositoryHeader: some View {
        HStack(spacing: 8) {
            Text(projectDisplayName).font(LoffoTypography.workspaceTitle).foregroundStyle(LoffoPalette.text)
                .lineLimit(1).truncationMode(.middle).accessibilityLabel(projectDisplayName)
            Spacer(minLength: 0)
            if model.showsDiff {
                if isSidebarCollapsed { gitLogButton }
                if !model.isGitLogPresented { documentToolbarContent(compact: true) }
            } else {
                readerToolbarContent
            }
        }.padding(.leading, 28).padding(.trailing, 24).frame(height: LoffoMetrics.header)
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.branch")
                Text(L10n.text(model.branchLabel)).lineLimit(1).truncationMode(.middle)
                    .help(model.branchLabel)
            }
            .accessibilityElement(children: .combine)

            if model.showsDiff {
                Label(L10n.text(model.baselineLabel), systemImage: "arrow.left.arrow.right")
                    .lineLimit(1)
            }

            HStack(spacing: 5) {
                Circle()
                    .fill(model.error == nil && model.monitoringAvailable ? LoffoPalette.added : .orange)
                    .frame(width: 5, height: 5)
                Text(
                    L10n.text(
                        !model.monitoringAvailable
                            ? "File monitoring unavailable"
                            : (model.isUpdating || model.isRefreshingFiles ? "Updating" : "Watching files")
                    )
                )
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            if model.isGitLogPresented {
                Text(L10n.text("Git Graph"))
            } else {
                if let path = model.selected {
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

                if let fileExtension = model.selected.map({
                    URL(fileURLWithPath: $0).pathExtension.uppercased()
                }), !fileExtension.isEmpty {
                    Text(fileExtension).font(LoffoTypography.section).lineLimit(1)
                        .help(L10n.format("File type: %@", fileExtension))
                }
                if model.selected != nil {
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

    private var workspace: some View {
        GeometryReader { geometry in
            workspaceColumns(availableWidth: geometry.size.width)
        }
    }

    private func workspaceColumns(availableWidth: CGFloat) -> some View {
        let maxWidth = SidebarResize.maximumWidth(for: availableWidth)
        let displayedWidth = isSidebarCollapsed ? 0 : min(sidebarWidth, maxWidth)
        let fitsSplit = availableWidth - displayedWidth - (isSidebarCollapsed ? 0 : 5) - 8 >= 680
        return HStack(alignment: .top, spacing: 0) {
            if !isSidebarCollapsed || sidebarDragOrigin != nil {
                sidebar.frame(width: displayedWidth)
                    .clipped().opacity(isSidebarCollapsed ? 0 : 1)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                paneDivider(title: "Resize sidebar") { delta in
                    let resolution = SidebarResize.resolve(
                        startWidth: sidebarDragOrigin ?? displayedWidth,
                        translation: delta,
                        maximumWidth: maxWidth)
                    setSidebarCollapsed(resolution.isCollapsed)
                    if !resolution.isCollapsed { sidebarWidth = resolution.width }
                } onBegin: {
                    sidebarDragOrigin = displayedWidth
                } onEnd: {
                    sidebarDragOrigin = nil
                }.frame(width: isSidebarCollapsed && sidebarDragOrigin == nil ? 0 : 5)
            }
            VStack(spacing: 0) {
                if model.historyTab != .closed { GitGraphTabs(model: model) }
                ZStack {
                    documentSurface
                        .loffoScrollCornerClearance(
                            editorCornerRadius,
                            edges: model.historyTab == .closed
                                ? [.top, .bottom, .trailing] : [.bottom, .trailing]
                        )
                        .opacity(model.isGitLogPresented ? 0 : 1)
                        .accessibilityHidden(model.isGitLogPresented)
                        .allowsHitTesting(!model.isGitLogPresented)
                    if model.isGitLogPresented {
                        GitLogPanel(model: model)
                            .loffoScrollCornerClearance(
                                editorCornerRadius, edges: [.leading, .bottom, .trailing])
                    }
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
                            editorContentIndexCache: model.editorContentIndexCache)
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
                        isWindowVisible: isWindowVisible, navigationID: model.navigation?.id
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
            editorContentIndexCache: model.editorContentIndexCache, readingSession: readingSession)
    }

    private func paneDivider(
        title: String, onChange: @escaping (CGFloat) -> Void,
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
        }.accessibilityLabel(L10n.text(title))
    }

    private struct SidebarQuery: Equatable {
        let text: String
        let revision: UUID
    }

    private struct SidebarMatches {
        let query: SidebarQuery
        var treeRows: [FileTreeRow] = []
        var changes: [ProjectFile] = []
        var error: String?
    }

    private var sidebarQuery: SidebarQuery? {
        filter.isEmpty || isSidebarCollapsed
            ? nil : SidebarQuery(text: filter, revision: model.quickOpenRevision)
    }

    private var currentSidebarMatches: SidebarMatches? {
        guard sidebarMatches?.query == sidebarQuery else { return nil }
        return sidebarMatches
    }

    private func filterSidebar(_ query: SidebarQuery?) async {
        guard !Task.isCancelled else { return }
        sidebarMatches = nil
        guard let query else { return }
        do {
            let matches: SidebarMatches
            if model.showsDiff {
                matches = try await model.processingAdmission.run(bytes: 0) { [files = model.changedFiles] in
                    try SidebarMatches(query: query, changes: FileTreeNode.matching(files, query: query.text))
                }
            } else {
                matches = try await model.processingAdmission.run(bytes: 0) { [tree = model.fileTree] in
                    try SidebarMatches(
                        query: query, treeRows: FileTreeNode.filteredRows(tree, query: query.text))
                }
            }
            guard !Task.isCancelled, sidebarQuery == query else { return }
            sidebarMatches = matches
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, sidebarQuery == query else { return }
            sidebarMatches = SidebarMatches(query: query, error: error.localizedDescription)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.showsDiff {
                HStack {
                    Text(L10n.text("Changes")).font(LoffoTypography.section)
                        .foregroundStyle(LoffoPalette.secondary)
                    Spacer()
                    gitLogButton
                }
                .padding(.leading, LoffoMetrics.changesListInset + 8)
                .padding(.trailing, LoffoMetrics.changesListInset)
                .frame(height: LoffoMetrics.reviewColumnHeader)
                .overlay(alignment: .bottom) { LoffoPalette.border.frame(height: 0.5) }
            }
            ScrollViewReader { proxy in
                LoffoScrollView(
                    onScrollView: { fileTreeScrollView = $0 }
                ) {
                    LazyVStack(spacing: 0) {
                        if model.showsDiff {
                            ForEach(
                                filter.isEmpty ? model.changedFiles : currentSidebarMatches?.changes ?? []
                            ) { file in
                                Button {
                                    openQuickFile(file.path)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "doc").font(.system(size: 11))
                                        ChangedFileTitle(
                                            path: file.path, parent: changeDirectories[file.path])
                                        if model.isReviewed(file.path) {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 10)).foregroundStyle(
                                                    LoffoPalette.secondary)
                                        }
                                        Spacer(minLength: 4)
                                        changeMarker(file.changeKind)
                                    }.padding(.horizontal, 8).frame(
                                        height: LoffoMetrics.changesRow
                                    )
                                    .background(
                                        model.selected == file.path ? LoffoPalette.selection : .clear,
                                        in: RoundedRectangle(cornerRadius: 6)
                                    ).contentShape(Rectangle())
                                }.buttonStyle(.plain).modifier(DelayedPathTooltip(text: file.path))
                                    .accessibilityLabel(file.path)
                                    .accessibilityValue(
                                        L10n.text(model.selected == file.path ? "Selected" : "Not selected")
                                            + ", "
                                            + L10n.text(file.changeKind?.accessibilityLabel ?? "Modified")
                                            + (model.isReviewed(file.path)
                                                ? ", " + L10n.text("Reviewed") : ""))
                            }
                            if let error = model.changesError ?? model.changesWarning {
                                Text(error).font(.system(size: 10)).foregroundStyle(LoffoPalette.secondary)
                                    .padding(8)
                            }
                        } else {
                            ForEach(filter.isEmpty ? visibleFileRows : currentSidebarMatches?.treeRows ?? [])
                            { row in
                                treeRow(row)
                            }
                        }
                    }
                    // The same path has different row content in Files and Changes.
                    .id(model.showsDiff)
                    .padding(.horizontal, model.showsDiff ? LoffoMetrics.changesListInset : 0)
                    .padding(.top, model.showsDiff ? 4 : 8)
                }
                .task(id: SidebarSelection(path: model.selected, diff: model.showsDiff)) {
                    // Expansion must produce the lazy row before asking ScrollViewReader to reveal it.
                    await Task.yield()
                    guard !Task.isCancelled, let selected = model.selected else { return }
                    if model.showsDiff {
                        proxy.scrollTo(selected)
                    } else {
                        proxy.scrollTo(selected[...])
                    }
                }
            }
            if let matches = currentSidebarMatches, matches.treeRows.isEmpty && matches.changes.isEmpty {
                Text(matches.error ?? L10n.text("No matching files")).font(.system(size: 11))
                    .foregroundStyle(LoffoPalette.secondary).padding(.vertical, 8)
            }
            if let warning = model.fileListingWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 10)).foregroundStyle(LoffoPalette.secondary)
                    .lineLimit(2).padding(.vertical, 6)
                    .padding(.horizontal, model.showsDiff ? LoffoMetrics.changesListInset : 0)
            }
        }
        .padding(.leading, model.showsDiff ? 0 : 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LoffoPalette.sidebarSurface)
        .overlay(alignment: .trailing) {
            Rectangle().fill(LoffoPalette.border).frame(width: 0.5)
        }
        .task(id: sidebarQuery) { await filterSidebar(sidebarQuery) }
        .onAppear { rebuildVisibleFileRows() }
        .onDisappear {
            sidebarMatches = nil
            fileTreeScrollView = nil
        }
    }

    private func treeRow(_ row: FileTreeRow) -> some View {
        let node = row.node
        let path = node.path
        let isDirectory = node.isDirectory
        // Preserve a readable filename column even for deeply nested repositories.
        let indentation = CGFloat(min(row.depth, 5)) * 20
        return
            Button {
                if isDirectory {
                    let id = row.id
                    if !expanded.insert(id).inserted { expanded.remove(id) }
                    toggleVisibleFileRows(for: id)
                } else {
                    openQuickFile(path)
                }
            } label: {
                HStack(spacing: 8) {
                    if isDirectory {
                        Image(
                            systemName: !row.isExpanded
                                ? "chevron.right" : "chevron.down"
                        )
                        .font(.system(size: 8)).frame(width: 8)
                    } else {
                        Color.clear.frame(width: 8, height: 1)
                    }
                    Image(systemName: isDirectory ? "folder" : "doc")
                        .font(.system(size: 11, weight: .light)).frame(width: 14).foregroundStyle(
                            LoffoPalette.secondary)
                    Text(node.name).padding(.leading, isDirectory ? 4 : 0)
                        .font(LoffoTypography.body).fontWeight(isDirectory ? .medium : .regular)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.padding(.leading, indentation + 3).padding(.trailing, 8)
                    .frame(height: LoffoMetrics.row)
                    .background {
                        HStack(spacing: 0) {
                            Color.clear.frame(width: indentation + 4)
                            RoundedRectangle(cornerRadius: 9).fill(
                                model.selected == path ? LoffoPalette.selection : .clear)
                        }
                    }
                    .overlay(alignment: .leading) {
                        HStack(spacing: 0) {
                            ForEach(0..<min(row.depth, 5), id: \.self) { _ in
                                LoffoPalette.border.frame(width: 0.5)
                                    .frame(width: 20, alignment: .leading)
                            }
                        }.padding(.leading, 4).allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).modifier(DelayedPathTooltip(text: path))
            .accessibilityLabel(path)
            .accessibilityValue(
                L10n.text(
                    isDirectory
                        ? (row.isExpanded ? "Expanded" : "Collapsed")
                        : (model.selected == path ? "Selected" : "Not selected")
                ))
    }

    private func rebuildVisibleFileRows() {
        guard !isSidebarCollapsed, !model.showsDiff else {
            visibleFileRows = []
            return
        }
        visibleFileRows = FileTreeNode.visibleRows(model.fileTree, expanded: expanded)
    }

    private func toggleVisibleFileRows(for path: Substring) {
        // A search forces matching folders open. Keep the user's expansion for when it clears.
        guard let rowIndex = visibleFileRows.firstIndex(where: { $0.id == path }) else {
            return
        }
        let oldCount = visibleFileRows.count
        let scrollY = fileTreeScrollView?.contentView.bounds.minY ?? 0
        FileTreeNode.updateExpansion(at: rowIndex, expanded: expanded, rows: &visibleFileRows)
        guard filter.isEmpty, let scroll = fileTreeScrollView else { return }
        let preservedOffset = FileTreeNode.preservedScrollOffset(
            currentOffset: scrollY, changedRowIndex: rowIndex, oldRowCount: oldCount,
            newRowCount: visibleFileRows.count, rowHeight: LoffoMetrics.row)
        guard preservedOffset != scrollY else { return }
        var origin = scroll.contentView.bounds.origin
        origin.y = preservedOffset
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func changeMarker(_ kind: FileChangeKind?) -> some View {
        let kind = kind ?? .modified
        let color: Color
        switch kind {
        case .untracked, .added: color = LoffoPalette.added
        case .deleted: color = LoffoPalette.removed
        case .modified, .renamed, .indexDeleted: color = LoffoPalette.modified
        case .conflicted: color = LoffoPalette.removed
        }
        return Text(kind.marker)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(color)
            .frame(width: 14, alignment: .center)
            .help(L10n.text(kind.accessibilityLabel))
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
        HStack(spacing: compact ? 8 : 12) {
            if model.showsDiff && model.changesError == nil {
                HStack(spacing: 10) {
                    Button {
                        model.navigateHunk(1)
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .accessibilityLabel(L10n.text("Next change")).help(L10n.text("Next change"))
                    .keyboardShortcut(.downArrow, modifiers: [.option])
                    Text("\(model.hunkCount == 0 ? 0 : model.hunkCursor + 1) / \(model.hunkCount)")
                        .monospacedDigit()
                    Button {
                        model.navigateHunk(-1)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .accessibilityLabel(L10n.text("Previous change")).help(L10n.text("Previous change"))
                    .keyboardShortcut(.upArrow, modifiers: [.option])
                }.fixedSize(horizontal: true, vertical: false).disabled(model.hunkCount == 0).font(
                    LoffoTypography.metadata
                ).buttonStyle(.plain).padding(
                    .horizontal, 10
                ).padding(.vertical, 6)
                    .background(.black.opacity(0.015), in: RoundedRectangle(cornerRadius: 8))
                if fitsSplitDiff { diffModeToggle(compact: compact) }
                if model.reviewed || model.canReview {
                    Button {
                        model.markReviewed()
                    } label: {
                        Image(systemName: model.reviewed ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(.plain).disabled(model.reviewed)
                    .accessibilityLabel(L10n.text(model.reviewed ? "Reviewed" : "Mark as reviewed"))
                    .help(L10n.text(model.reviewed ? "Reviewed" : "Mark as reviewed"))
                }
            }
            fileActionsMenu
        }
        .padding(.leading, compact ? 8 : 12)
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
        Menu {
            Button(L10n.text("Reload File and Baseline")) { model.reload() }
            Button(L10n.text("Import Editor Theme…"), action: chooseSyntaxTheme)
            Button(L10n.text("Use Default Syntax Theme")) {
                editorThemes.reset()
            }
            Button(L10n.text("Filter Files")) { focusFilter() }
            if model.showsDiff {
                Button(L10n.text(model.expandsContext ? "Collapse Context" : "Show Full File")) {
                    model.toggleContext()
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(LoffoPalette.text)
        .accessibilityLabel(L10n.text("File actions"))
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
        let returningToSelection = model.isGitLogPresented && model.selected == path
        model.showDocumentTab()
        if !returningToSelection { model.select(path) }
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

private struct SidebarSelection: Equatable {
    let path: String?
    let diff: Bool
}

private struct DelayedPathTooltip: ViewModifier {
    let text: String
    @State private var isHovering = false
    @State private var isHoveringTooltip = false
    @State private var isVisible = false
    @State private var showTask: Task<Void, Never>?
    @State private var dismissTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                isHovering = hovering
                showTask?.cancel()
                dismissTask?.cancel()
                guard hovering else {
                    scheduleDismiss()
                    return
                }
                guard !isVisible else { return }
                showTask = Task { @MainActor in
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard !Task.isCancelled, isHovering else { return }
                    isVisible = true
                }
            }
            .loffoPopover(isPresented: $isVisible, arrowEdge: .trailing) {
                PathTooltipCard(text: text)
                    .onHover { hovering in
                        isHoveringTooltip = hovering
                        dismissTask?.cancel()
                        if !hovering { scheduleDismiss() }
                    }
            }
            .onChange(of: isVisible) {
                if !isVisible { isHoveringTooltip = false }
            }
            .onAppear {
                #if DEBUG
                    if ProcessInfo.processInfo.environment["LOFFO_SMOKE_TOOLTIP"] == text {
                        isVisible = true
                    }
                #endif
            }
            .onDisappear {
                showTask?.cancel()
                dismissTask?.cancel()
            }
    }

    private func scheduleDismiss() {
        dismissTask?.cancel()
        dismissTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            if !isHovering && !isHoveringTooltip { isVisible = false }
        }
    }
}

struct PathTooltipCard: View {
    let text: String

    private var contentSize: CGSize {
        let font = NSFont.systemFont(ofSize: 11)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let width = min(300, max(80, ceil((text as NSString).size(withAttributes: attributes).width)))
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
        return CGSize(width: width, height: min(160, max(16, ceil(bounds.height))))
    }

    var body: some View {
        let size = contentSize
        LoffoScrollView {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(LoffoPalette.text)
                .frame(width: size.width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: size.width, height: size.height)
        .padding(.vertical, 7)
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
