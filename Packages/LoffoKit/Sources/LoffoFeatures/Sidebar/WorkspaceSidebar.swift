import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct WorkspaceSidebar: View {
    @ObservedObject private var model: WorkspaceModel
    @Binding private var filter: String
    private let isCollapsed: Bool
    private let openStagingRow: (StagingRow.ID) -> Void
    private let openFile: (String) -> Void

    @FocusState private var focusedStaging: Data?
    @State private var requestedStagingFocus: Data?
    @FocusState private var focusedChange: FileTreePathID?
    @FocusState private var focusedFileTreeRow: FileTreePathID?
    @State private var requestedChangeFocus: FileTreePathID?
    @State private var focusedChangeIndex: Int?
    @State private var expanded = ExpandedFileTreePaths()
    @State private var treeRowsRevision = UUID()
    @State private var visibleFileRows: [FileTreeRow] = []
    @State private var sidebarMatches: SidebarMatches?
    @State private var fileTreeScrollView: NSScrollView?

    private struct SidebarQuery: Equatable {
        let text: String
        let revision: UUID
    }

    private enum SidebarSelection: Equatable {
        case file(FileTreePathID?)
        case review(FileTreePathID?)
        case staging(Data?)
    }

    private var selectedFilePath: String? {
        model.focusesSideEditor ? model.sideTabs.active?.path : model.selected
    }

    private var selectedStagingPath: Data? {
        if model.focusesSideEditor, case .index(let row) = model.sideTabs.active?.kind {
            return row.path
        }
        return model.staging.selection?.path
    }

    private var sidebarSelection: SidebarSelection {
        if model.staging.active { return .staging(selectedStagingPath) }
        let pathID = selectedFilePath.map { FileTreePathID(value: $0[...]) }
        return model.showsDiff ? .review(pathID) : .file(pathID)
    }

    private struct SidebarMatches {
        let revision = UUID()
        let query: SidebarQuery
        var treeRows: [FileTreeRow] = []
        var changes: [ProjectFile] = []
        var error: String?
    }

    init(
        model: WorkspaceModel, filter: Binding<String>, isCollapsed: Bool,
        openStagingRow: ((StagingRow.ID) -> Void)? = nil,
        openFile: @escaping (String) -> Void
    ) {
        self.model = model
        self._filter = filter
        self.isCollapsed = isCollapsed
        self.openStagingRow =
            openStagingRow ?? { id in
                model.showDocumentTab()
                model.staging.selectFile(id)
            }
        self.openFile = openFile
    }

    var body: some View {
        sidebar
            .onChange(of: model.root) {
                focusedFileTreeRow = nil
                focusedChange = nil
                requestedChangeFocus = nil
                focusedChangeIndex = nil
                expanded = FileTreeNode.ancestors(of: selectedFilePath)
                rebuildVisibleFileRows()
            }
            .onChange(of: model.fileTreeRevision) { rebuildVisibleFileRows() }
            .onChange(of: model.showsDiff) { rebuildVisibleFileRows() }
            .onChange(of: isCollapsed) { rebuildVisibleFileRows() }
            .onChange(of: selectedFilePath.map { Data($0.utf8) }, initial: true) {
                let ancestors = FileTreeNode.ancestors(of: selectedFilePath)
                if !ancestors.isSubset(of: expanded) {
                    expanded.formUnion(ancestors)
                    rebuildVisibleFileRows()
                }
            }
    }

    private var sidebarQuery: SidebarQuery? {
        filter.isEmpty || isCollapsed || model.staging.active
            ? nil : SidebarQuery(text: filter, revision: model.quickOpenRevision)
    }

    private var currentSidebarMatches: SidebarMatches? {
        guard sidebarMatches?.query == sidebarQuery else { return nil }
        return sidebarMatches
    }

    private var changedFilesForSidebar: [ProjectFile] {
        guard !filter.isEmpty else { return model.changedFiles }
        guard let matches = currentSidebarMatches else { return [] }
        return matches.changes
    }

    private func filterSidebar(_ query: SidebarQuery?) async {
        guard !Task.isCancelled else { return }
        sidebarMatches = nil
        guard let query else { return }
        guard let listing = model.quickOpenListing else { return }
        let memory = FileTreeNode.estimatedProjectionWorkingBytes(for: listing)
        do {
            let matches: SidebarMatches
            if model.showsDiff {
                matches = try await model.processingAdmission.run(memory: .estimate(memory)) {
                    [files = model.changedFiles] in
                    try SidebarMatches(query: query, changes: FileTreeNode.matching(files, query: query.text))
                }
            } else {
                matches = try await model.processingAdmission.run(memory: .estimate(memory)) {
                    [tree = model.fileTree] in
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
                    if model.staging.reader != nil && model.repositorySupportsChanges {
                        comparisonScopeMenu
                    }
                    gitLogButton
                }
                .padding(.leading, LoffoMetrics.changesListInset + 8)
                .padding(.trailing, LoffoMetrics.changesListInset)
                .frame(height: LoffoMetrics.reviewColumnHeader)
                .overlay(alignment: .bottom) { LoffoPalette.border.frame(height: 0.5) }
            }
            ScrollViewReader { proxy in
                LoffoScrollView(onScrollView: { fileTreeScrollView = $0 }) {
                    LazyVStack(spacing: 0) {
                        if model.staging.active {
                            stagingRows(in: proxy)
                        } else if model.showsDiff {
                            changesRows(in: proxy)
                            if let error = model.changesError ?? model.changesWarning {
                                Text(error).font(.system(size: 10)).foregroundStyle(LoffoPalette.secondary)
                                    .padding(8)
                            }
                        } else {
                            let rows =
                                filter.isEmpty
                                ? visibleFileRows : currentSidebarMatches?.treeRows ?? []
                            let revision = filter.isEmpty ? treeRowsRevision : currentSidebarMatches?.revision
                            let selected = selectedFilePath.map { FileTreePathID(value: $0[...]) }
                            let focused = focusedFileTreeRow
                            ForEach(rows) { row in
                                TreeRowControl(
                                    revision: revision, path: row.id, selected: selected == row.id,
                                    focused: focused == row.id
                                ) {
                                    treeRow(row, rows: rows, proxy: proxy)
                                }.equatable()
                            }
                        }
                    }
                    .id(model.showsDiff)
                    .padding(.horizontal, model.showsDiff ? LoffoMetrics.changesListInset : 0)
                    .padding(.top, model.showsDiff ? 4 : 8)
                }
                .onReceive(model.staging.$rows) { incoming in
                    // Capture the focused row before SwiftUI removes its button from the hierarchy.
                    guard let focused = focusedStaging, incoming.filePositions[focused] == nil else { return }
                    requestedStagingFocus = incoming.file(afterReplacing: focused)?.id
                }
                .onChange(of: requestedStagingFocus) { _, next in
                    if let next { proxy.scrollTo(next) }
                }
                .task(id: sidebarSelection) {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    switch sidebarSelection {
                    case .file(let id?): proxy.scrollTo(id)
                    case .review(let id?): proxy.scrollTo(id)
                    case .staging(let id?): proxy.scrollTo(id)
                    default: break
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
            focusedFileTreeRow = nil
            focusedChange = nil
            requestedChangeFocus = nil
            focusedChangeIndex = nil
            requestedStagingFocus = nil
            sidebarMatches = nil
            fileTreeScrollView = nil
        }
    }

    @ViewBuilder private func changesRows(in proxy: ScrollViewProxy) -> some View {
        let rows = ChangedFileRows(files: changedFilesForSidebar)
        ForEach(rows, id: \.id) { entry in
            let file = entry.file
            ChangedFileSidebarRow(
                id: entry.id, path: file.path,
                focus: $focusedChange,
                moveFocus: { step in
                    // Preserve fast key repeats without searching the full changed-file list.
                    let currentIndex =
                        rows.matchingIndex(
                            focusedChangeIndex,
                            path: String((requestedChangeFocus ?? focusedChange ?? entry.id).value))
                        ?? entry.index
                    guard
                        let index = ChangedFileFocus.neighborIndex(
                            current: currentIndex,
                            step: step,
                            count: rows.count)
                    else { return }
                    let next = rows[index].id
                    requestedChangeFocus = next
                    focusedChangeIndex = index
                    focusedChange = next
                    proxy.scrollTo(next)
                },
                changeKind: file.changeKind,
                isSelected: selectedFilePath?.utf8.elementsEqual(file.path.utf8) == true,
                isReviewed: model.isReviewed(file.path),
                focusChanged: { focusedChangeIndex = entry.index }
            ) {
                openFile(file.path)
            }
            .onDrag { model.editorDrag.begin(.file(EditorDestination(path: file.path, kind: .changes))) }
            .onChange(of: requestedChangeFocus == entry.id, initial: true) {
                if requestedChangeFocus == entry.id {
                    focusedChange = entry.id
                    requestedChangeFocus = nil
                }
            }
        }
    }

    @ViewBuilder private func stagingRows(in proxy: ScrollViewProxy) -> some View {
        let rows = model.staging.rows
        ForEach(rows.files) { row in
            let selected = model.stagingRowForOpening(path: row.id)
            ChangedFileSidebarRow(
                id: row.id, accessibilityName: row.accessibilityName,
                path: row.path,
                focus: $focusedStaging,
                moveFocus: { step in
                    let current = focusedStaging ?? row.id
                    guard let index = rows.filePositions[current],
                        rows.files.indices.contains(index + step)
                    else { return }
                    let next = rows.files[index + step].id
                    focusedStaging = next
                    proxy.scrollTo(next)
                }, changeKind: selected.flatMap { rows.byID[$0]?.kind } ?? row.kind,
                statusLabel: row.statusLabel,
                statusDescription: row.statusDescription,
                isSelected: selectedStagingPath == row.id,
                isReviewed: false
            ) {
                if let selected { openStagingRow(selected) }
            }
            .onDrag {
                guard let id = selected else { return NSItemProvider() }
                return model.editorDrag.begin(.file(EditorDestination(path: row.path, kind: .index(id))))
            }
            .onChange(of: requestedStagingFocus == row.id, initial: true) {
                if requestedStagingFocus == row.id {
                    focusedStaging = row.id
                    requestedStagingFocus = nil
                }
            }
        }
        if rows.filtered {
            Text(L10n.text("Some paths are hidden by repository filters."))
                .font(LoffoTypography.metadata).foregroundStyle(LoffoPalette.secondary).padding(8)
        }
    }

    private func treeRow(_ row: FileTreeRow, rows: [FileTreeRow], proxy: ScrollViewProxy) -> some View {
        let node = row.node
        let path = node.path
        let isDirectory = node.isDirectory
        let isSelected = selectedFilePath.map { row.id.value.utf8.elementsEqual($0.utf8) } ?? false
        let indentation = CGFloat(min(row.depth, 5)) * 20
        let background: Color = {
            if isSelected { return LoffoPalette.selection }
            if focusedFileTreeRow == row.id { return LoffoPalette.sidebarKeyboardFocus }
            return .clear
        }()
        let activateRow = {
            focusedFileTreeRow = row.id
            if isDirectory {
                toggleDirectory(row.id, visibleIndex: row.visibleIndex)
            } else {
                openFile(path)
            }
        }
        let button = Button(action: activateRow) {
            HStack(spacing: 8) {
                if isDirectory {
                    Image(systemName: !row.isExpanded ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8)).frame(width: 8)
                } else {
                    Color.clear.frame(width: 8, height: 1)
                }
                Image(systemName: isDirectory ? "folder" : "doc")
                    .font(.system(size: 11, weight: .light)).frame(width: 14)
                    .foregroundStyle(LoffoPalette.secondary)
                Text(node.name).padding(.leading, isDirectory ? 4 : 0)
                    .font(LoffoTypography.body).fontWeight(isDirectory ? .medium : .regular)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.leading, indentation + 3).padding(.trailing, 8)
            .frame(height: LoffoMetrics.row)
            .background {
                HStack(spacing: 0) {
                    Color.clear.frame(width: indentation + 4)
                    RoundedRectangle(cornerRadius: 9).fill(background)
                }
            }
            .overlay(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(0..<min(row.depth, 5), id: \.self) { _ in
                        LoffoPalette.border.frame(width: 0.5).frame(width: 20, alignment: .leading)
                    }
                }.padding(.leading, 4).allowsHitTesting(false).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).modifier(PathTooltip(text: path))
        .focusable(true)
        .focused($focusedFileTreeRow, equals: row.id)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) {
            moveTreeFocus(from: row.visibleIndex, step: -1, rows: rows, proxy: proxy)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveTreeFocus(from: row.visibleIndex, step: 1, rows: rows, proxy: proxy)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard isDirectory else { return .handled }
            if !row.isExpanded {
                toggleDirectory(row.id, visibleIndex: row.visibleIndex)
            } else if rows.indices.contains(row.visibleIndex + 1),
                rows[row.visibleIndex + 1].depth > row.depth
            {
                moveTreeFocus(from: row.visibleIndex, step: 1, rows: rows, proxy: proxy)
            }
            return .handled
        }
        .onKeyPress(.leftArrow) {
            if isDirectory, row.isExpanded {
                toggleDirectory(row.id, visibleIndex: row.visibleIndex)
            } else if let parentIndex = row.parentIndex, rows.indices.contains(parentIndex) {
                let parentRow = rows[parentIndex]
                focusedFileTreeRow = parentRow.id
                keepTreeRowVisible(parentRow, proxy: proxy)
            }
            return .handled
        }
        .onKeyPress(.return) {
            activateRow()
            return .handled
        }
        .accessibilityLabel(path)
        .accessibilityValue(
            L10n.text(
                isDirectory
                    ? (row.isExpanded ? "Expanded" : "Collapsed")
                    : (isSelected ? "Selected" : "Not selected")))
        return Group {
            if isDirectory {
                button
            } else {
                button.onDrag { model.editorDrag.begin(.file(EditorDestination(path: path, kind: .source))) }
            }
        }
    }

    private func moveTreeFocus(
        from index: Int, step: Int, rows: [FileTreeRow], proxy: ScrollViewProxy
    ) {
        guard rows.indices.contains(index), rows.indices.contains(index + step) else { return }
        let next = rows[index + step]
        focusedFileTreeRow = next.id
        keepTreeRowVisible(next, proxy: proxy)
    }

    private func keepTreeRowVisible(
        _ row: FileTreeRow, proxy: ScrollViewProxy
    ) {
        guard let scrollView = fileTreeScrollView else { return }
        let rowHeight = LoffoMetrics.row
        let rowTop = 8 + CGFloat(row.visibleIndex) * rowHeight
        let bounds = scrollView.contentView.bounds
        guard
            let boundary = FileTreeNode.scrollBoundary(
                rowTop: rowTop, rowHeight: rowHeight, visibleTop: bounds.minY,
                visibleHeight: bounds.height
            )
        else { return }
        switch boundary {
        case .top: proxy.scrollTo(row.id, anchor: .top)
        case .bottom: proxy.scrollTo(row.id, anchor: .bottom)
        }
    }

    private func toggleDirectory(_ path: FileTreePathID, visibleIndex: Int) {
        if !expanded.insert(path.value) { expanded.remove(path.value) }
        toggleVisibleFileRows(for: path, visibleIndex: visibleIndex)
    }

    private func rebuildVisibleFileRows() {
        treeRowsRevision = UUID()
        guard !isCollapsed, !model.showsDiff else {
            visibleFileRows = []
            return
        }
        visibleFileRows = FileTreeNode.visibleRows(model.fileTree, expanded: expanded)
    }

    private func toggleVisibleFileRows(for path: FileTreePathID, visibleIndex rowIndex: Int) {
        let index: Int
        if filter.isEmpty {
            guard visibleFileRows.indices.contains(rowIndex),
                visibleFileRows[rowIndex].id == path
            else { return }
            index = rowIndex
        } else {
            guard let matchingIndex = visibleFileRows.firstIndex(where: { $0.id == path }) else { return }
            index = matchingIndex
        }
        let oldCount = visibleFileRows.count
        let scrollY = fileTreeScrollView?.contentView.bounds.minY ?? 0
        treeRowsRevision = UUID()
        FileTreeNode.updateExpansion(at: index, expanded: expanded, rows: &visibleFileRows)
        guard filter.isEmpty, let scroll = fileTreeScrollView else { return }
        let preservedOffset = FileTreeNode.preservedScrollOffset(
            currentOffset: scrollY, changedRowIndex: index, oldRowCount: oldCount,
            newRowCount: visibleFileRows.count, rowHeight: LoffoMetrics.row)
        guard preservedOffset != scrollY else { return }
        var origin = scroll.contentView.bounds.origin
        origin.y = preservedOffset
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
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

    private var comparisonScopeMenu: some View {
        let selectedGroup = model.comparisonScope
        return LoffoToolbarMenu(
            L10n.text("Compare revisions"), icon: "arrow.left.arrow.right",
            items: [
                ToolbarMenuItem(
                    "head", L10n.text("Compare files to HEAD"), icon: "arrow.triangle.branch",
                    selected: selectedGroup == nil),
                ToolbarMenuItem(
                    "staged", L10n.text("HEAD → Index"), icon: "tray",
                    selected: selectedGroup == .staged),
                ToolbarMenuItem(
                    "unstaged", L10n.text("Index → Working Tree"), icon: "doc",
                    selected: selectedGroup != nil && selectedGroup != .staged),
            ]
        ) { id in
            // The comparison menu controls the live review. A second group's tab keeps its version.
            model.focusesSideEditor = false
            model.setComparisonScope(id == "head" ? nil : (id == "staged" ? .staged : .unstaged))
        }
        .help(
            L10n.text(
                selectedGroup == .staged
                    ? "HEAD → Index"
                    : selectedGroup == nil ? "Compare files to HEAD" : "Index → Working Tree"
            )
        )
    }
}

/// A selection change invalidates the two affected rows. A new projection invalidates every
/// action that captured keyboard neighbours, including after expansion or filtering.
private struct TreeRowControl<Content: View>: View, Equatable {
    let revision: UUID?
    let path: FileTreePathID
    let selected: Bool
    let focused: Bool
    let content: () -> Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.revision == rhs.revision && lhs.path == rhs.path
            && lhs.selected == rhs.selected && lhs.focused == rhs.focused
    }

    var body: some View { content() }
}
