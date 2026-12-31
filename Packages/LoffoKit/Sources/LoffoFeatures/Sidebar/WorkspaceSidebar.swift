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
    private let onQuickOpen: (() -> Void)?
    private let onCopyUnreviewedForAI: (() -> Void)?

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
        onQuickOpen: (() -> Void)? = nil,
        onCopyUnreviewedForAI: (() -> Void)? = nil,
        openFile: @escaping (String) -> Void
    ) {
        self.model = model
        self._filter = filter
        self.isCollapsed = isCollapsed
        self.onQuickOpen = onQuickOpen
        self.onCopyUnreviewedForAI = onCopyUnreviewedForAI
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

    private var availableTriageCounts: [(category: ChangeTriageCategory, count: Int)] {
        model.changesTriageCounts
    }

    private var effectiveTriageFilter: ChangeTriageCategory? {
        guard let active = model.changesTriageFilter else { return nil }
        return availableTriageCounts.contains(where: { $0.category == active }) ? active : nil
    }

    private var changedFilesForSidebar: [ProjectFile] {
        let base: [ProjectFile]
        if filter.isEmpty {
            base = model.changedFiles
        } else if let matches = currentSidebarMatches {
            base = matches.changes
        } else {
            return []
        }
        guard let triage = effectiveTriageFilter else { return base }
        return base.filter { ChangeTriageCategory.classify(path: $0.path) == triage }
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
                changesHeader
                if !model.staging.active, let active = effectiveTriageFilter {
                    let count =
                        availableTriageCounts.first(where: { $0.category == active })?.count ?? 0
                    activeTriageStrip(category: active, count: count)
                }
            } else {
                filesHeader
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
                            let languageCode = LoffoLocalization.resolvedLanguageCode()
                            ForEach(rows) { row in
                                let gitStatus =
                                    row.node.isDirectory ? nil : model.changeKind(forPath: row.node.path)
                                TreeRowControl(
                                    revision: revision, path: row.id, selected: selected == row.id,
                                    focused: focused == row.id, changeKind: gitStatus,
                                    languageCode: languageCode
                                ) {
                                    treeRow(row, rows: rows, proxy: proxy, changeKind: gitStatus)
                                }.equatable()
                            }
                        }
                    }
                    .id(model.showsDiff)
                    .padding(.horizontal, LoffoMetrics.changesListInset)
                    .padding(.top, model.showsDiff ? 4 : 6)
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
                    case .file(let id?):
                        if !isFileRowVisible(id) { proxy.scrollTo(id, anchor: .center) }
                    case .review(let id?):
                        if !isChangeRowVisible(id) { proxy.scrollTo(id, anchor: .center) }
                    case .staging(let id?):
                        if !isStagingRowVisible(id) { proxy.scrollTo(id, anchor: .center) }
                    default: break
                    }
                }
            }
            if let matches = currentSidebarMatches, matches.treeRows.isEmpty && matches.changes.isEmpty {
                Text(matches.error ?? L10n.text("No matching files")).font(.system(size: 11))
                    .foregroundStyle(LoffoPalette.secondary).padding(.vertical, 8)
                    .padding(.horizontal, 12)
            }
            if let warning = model.fileListingWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 10)).foregroundStyle(LoffoPalette.secondary)
                    .lineLimit(2).padding(.vertical, 6)
                    .padding(.horizontal, 12)
            }
            if model.showsDiff && !model.staging.active && !model.changedFiles.isEmpty {
                changesReviewFooter
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LoffoPalette.sidebarSurface)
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

    private var filesHeader: some View {
        HStack(spacing: 6) {
            Text(L10n.text("Files"))
                .font(LoffoTypography.section)
                .foregroundStyle(LoffoPalette.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let onQuickOpen {
                LoffoIconButton(
                    systemImage: "magnifyingglass",
                    label: L10n.text("Quick Open File…"),
                    size: 24,
                    iconSize: 11.5,
                    action: onQuickOpen)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: LoffoMetrics.reviewColumnHeader)
        .overlay(alignment: .bottom) { LoffoPalette.border.opacity(0.85).frame(height: 0.5) }
    }

    private var changesHeader: some View {
        HStack(spacing: 4) {
            if model.staging.reader != nil && model.repositorySupportsChanges {
                comparisonScopeMenu
            } else {
                Text(L10n.text("Changes"))
                    .font(LoffoTypography.section)
                    .foregroundStyle(LoffoPalette.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if model.repositorySupportsChanges && model.checkpointSession.isAvailable {
                checkpointPinButton
            }
            let triageBuckets = availableTriageCounts
            if !model.staging.active && triageBuckets.count >= 2 {
                triageFilterMenu(buckets: triageBuckets)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(height: LoffoMetrics.reviewColumnHeader)
        .overlay(alignment: .bottom) { LoffoPalette.border.opacity(0.85).frame(height: 0.5) }
    }

    private var changesReviewFooter: some View {
        let reviewed = model.reviewedChangesCount
        let total = model.changedFiles.count
        let hasUnreviewed = reviewed < total
        return HStack(spacing: 6) {
            Button {
                if hasUnreviewed {
                    model.selectNextUnreviewedChange()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(
                        systemName: hasUnreviewed
                            ? "arrow.down.circle" : "checkmark.circle.fill"
                    )
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(hasUnreviewed ? LoffoPalette.secondary : LoffoPalette.added)
                    Text(
                        hasUnreviewed
                            ? "\(L10n.text("Reviewed")) \(reviewed)/\(total)"
                            : L10n.text("All Reviewed")
                    )
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(hasUnreviewed ? LoffoPalette.text : LoffoPalette.added)
                    .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(
                    hasUnreviewed ? LoffoPalette.toolbarControlFill : LoffoPalette.addedSubtle,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!hasUnreviewed)
            .loffoCursor(.pointingHand)
            .help(
                hasUnreviewed
                    ? L10n.format(
                        "Reviewed %ld of %ld · Click for next unreviewed (⌥⌘↓)", reviewed, total)
                    : L10n.format("Reviewed %ld of %ld changed files", reviewed, total)
            )
            .accessibilityLabel(
                hasUnreviewed
                    ? L10n.text("Next unreviewed file")
                    : L10n.format("Reviewed %ld of %ld changed files", reviewed, total)
            )

            Spacer(minLength: 4)

            if hasUnreviewed, let onCopyUnreviewedForAI {
                LoffoPillButton(
                    L10n.text("Copy for AI"),
                    icon: "doc.on.doc",
                    style: .bordered,
                    height: 24,
                    action: onCopyUnreviewedForAI
                )
                .help(L10n.text("Copy Unreviewed Diffs for AI"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(LoffoPalette.sidebarSurface)
        .overlay(alignment: .top) { LoffoPalette.border.opacity(0.85).frame(height: 0.5) }
    }

    private func triageFilterMenu(
        buckets: [(category: ChangeTriageCategory, count: Int)]
    ) -> some View {
        let active = effectiveTriageFilter
        var items: [ToolbarMenuItem] = [
            ToolbarMenuItem(
                "all",
                L10n.text("All"),
                icon: "line.3.horizontal.decrease",
                selected: active == nil,
                shortcut: "\(model.changedFiles.count)")
        ]
        for (index, item) in buckets.enumerated() {
            items.append(
                ToolbarMenuItem(
                    item.category.rawValue,
                    L10n.text(item.category.displayTitle),
                    icon: triageIcon(for: item.category),
                    selected: active == item.category,
                    shortcut: "\(item.count)",
                    sectionBreakBefore: index == 0))
        }
        return LoffoToolbarMenu(
            L10n.text("Filter Files"),
            icon: active == nil
                ? "line.3.horizontal.decrease"
                : "line.3.horizontal.decrease.circle.fill",
            items: items
        ) { chosen in
            model.changesTriageFilter =
                chosen == "all" ? nil : ChangeTriageCategory(rawValue: chosen)
        }
        .help(L10n.text("Filter Files"))
    }

    private func activeTriageStrip(category: ChangeTriageCategory, count: Int) -> some View {
        HStack(spacing: 6) {
            Button {
                model.changesTriageFilter = nil
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: triageIcon(for: category))
                        .font(.system(size: 10, weight: .medium))
                    Text(L10n.text(category.displayTitle))
                        .font(.system(size: 11, weight: .medium))
                    Text(verbatim: "\(count)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .opacity(0.8)
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .padding(.leading, 1)
                }
                .foregroundStyle(LoffoPalette.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(LoffoPalette.selection, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .loffoCursor(.pointingHand)
            .help(L10n.text("Show All"))
            .accessibilityLabel(L10n.text("Show All"))
            Spacer()
        }
        .padding(.horizontal, LoffoMetrics.changesListInset + 8)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    private func triageIcon(for category: ChangeTriageCategory) -> String {
        switch category {
        case .config: "slider.horizontal.3"
        case .core: "chevron.left.forwardslash.chevron.right"
        case .assets: "photo"
        case .docs: "doc.text"
        case .tests: "checkmark.seal"
        }
    }

    @ViewBuilder private func changesRows(in proxy: ScrollViewProxy) -> some View {
        let rows = ChangedFileRows(files: changedFilesForSidebar)
        let showsTriageBadges = availableTriageCounts.count >= 2 && effectiveTriageFilter == nil
        ForEach(rows, id: \.id) { entry in
            let file = entry.file
            let badge =
                showsTriageBadges ? ChangeTriageCategory.classify(path: file.path).shortBadge : nil
            ChangedFileSidebarRow(
                id: entry.id, path: file.path, rootURL: model.root,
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
                    keepChangeRowVisible(at: index, id: next, proxy: proxy)
                },
                changeKind: file.changeKind,
                triageBadge: badge,
                isSelected: selectedFilePath?.utf8.elementsEqual(file.path.utf8) == true,
                isReviewed: model.isReviewed(file.path),
                focusChanged: { focusedChangeIndex = entry.index }
            ) {
                openFile(file.path)
            }
            .onDrag {
                model.editorDrag.begin(.file(EditorDestination(path: file.path, kind: .changes)))
            }
            .onChange(of: requestedChangeFocus == entry.id, initial: true) {
                if requestedChangeFocus == entry.id {
                    focusedChange = entry.id
                    requestedChangeFocus = nil
                }
            }
        }
    }

    private func keepChangeRowVisible(
        at index: Int, id: FileTreePathID, proxy: ScrollViewProxy
    ) {
        guard let scrollView = fileTreeScrollView else {
            proxy.scrollTo(id)
            return
        }
        let bounds = scrollView.contentView.bounds
        guard bounds.height > 0 else {
            proxy.scrollTo(id)
            return
        }
        let rowHeight = LoffoMetrics.changesRow
        let rowTop = 4 + CGFloat(index) * rowHeight
        guard
            let boundary = FileTreeNode.scrollBoundary(
                rowTop: rowTop, rowHeight: rowHeight, visibleTop: bounds.minY,
                visibleHeight: bounds.height
            )
        else { return }
        switch boundary {
        case .top: proxy.scrollTo(id, anchor: .top)
        case .bottom: proxy.scrollTo(id, anchor: .bottom)
        }
    }

    private func isFileRowVisible(_ id: FileTreePathID) -> Bool {
        guard let scrollView = fileTreeScrollView,
            scrollView.contentView.bounds.height > 0,
            let rows = filter.isEmpty ? visibleFileRows : currentSidebarMatches?.treeRows,
            let index = rows.firstIndex(where: { $0.id == id })
        else { return false }
        let rowTop = 8 + CGFloat(index) * LoffoMetrics.row
        let bounds = scrollView.contentView.bounds
        return FileTreeNode.scrollBoundary(
            rowTop: rowTop, rowHeight: LoffoMetrics.row, visibleTop: bounds.minY,
            visibleHeight: bounds.height) == nil
    }

    private func isChangeRowVisible(_ id: FileTreePathID) -> Bool {
        guard let scrollView = fileTreeScrollView,
            scrollView.contentView.bounds.height > 0
        else { return false }
        let files = changedFilesForSidebar
        guard let index = files.firstIndex(where: { FileTreePathID(value: $0.path[...]) == id }) else {
            return false
        }
        let rowTop = 4 + CGFloat(index) * LoffoMetrics.changesRow
        let bounds = scrollView.contentView.bounds
        return FileTreeNode.scrollBoundary(
            rowTop: rowTop, rowHeight: LoffoMetrics.changesRow, visibleTop: bounds.minY,
            visibleHeight: bounds.height) == nil
    }

    private func isStagingRowVisible(_ id: Data) -> Bool {
        guard let scrollView = fileTreeScrollView,
            scrollView.contentView.bounds.height > 0,
            let index = model.staging.rows.filePositions[id]
        else { return false }
        let rowTop = 4 + CGFloat(index) * LoffoMetrics.changesRow
        let bounds = scrollView.contentView.bounds
        return FileTreeNode.scrollBoundary(
            rowTop: rowTop, rowHeight: LoffoMetrics.changesRow, visibleTop: bounds.minY,
            visibleHeight: bounds.height) == nil
    }

    @ViewBuilder private func stagingRows(in proxy: ScrollViewProxy) -> some View {
        let rows = model.staging.rows
        ForEach(rows.files) { row in
            let selected = model.stagingRowForOpening(path: row.id)
            ChangedFileSidebarRow(
                id: row.id, accessibilityName: row.accessibilityName,
                path: row.path, rootURL: model.root,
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

    private func treeRow(
        _ row: FileTreeRow, rows: [FileTreeRow], proxy: ScrollViewProxy,
        changeKind: FileChangeKind?
    ) -> some View {
        let node = row.node
        let path = node.path
        let isDirectory = node.isDirectory
        let isSelected = selectedFilePath.map { row.id.value.utf8.elementsEqual($0.utf8) } ?? false
        let indentation = CGFloat(min(row.depth, 5)) * 18
        let background: Color = {
            if isSelected { return LoffoPalette.neutralSelection }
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
        let accessibilityStateKey: String
        if isDirectory {
            accessibilityStateKey = row.isExpanded ? "Expanded" : "Collapsed"
        } else {
            accessibilityStateKey = isSelected ? "Selected" : "Not selected"
        }
        let button = Button(action: activateRow) {
            HStack(spacing: 7) {
                if isDirectory {
                    Image(systemName: !row.isExpanded ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(LoffoPalette.secondary.opacity(0.8))
                        .frame(width: 8)
                } else {
                    Color.clear.frame(width: 8, height: 1)
                }
                Image(systemName: isDirectory ? "folder" : "doc.text")
                    .font(.system(size: 11.5, weight: .regular)).frame(width: 14)
                    .foregroundStyle(
                        isSelected ? LoffoPalette.text.opacity(0.8) : LoffoPalette.secondary)
                Text(node.name).padding(.leading, isDirectory ? 2 : 0)
                    .font(LoffoTypography.body).fontWeight(isDirectory ? .medium : .regular)
                    .foregroundStyle(LoffoPalette.text)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let changeKind {
                    Circle()
                        .fill(treeChangeDotColor(for: changeKind))
                        .frame(width: 5.5, height: 5.5)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, indentation + 3).padding(.trailing, 8)
            .frame(height: LoffoMetrics.row)
            .background {
                HStack(spacing: 0) {
                    Color.clear.frame(width: indentation + 4)
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(background)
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
        .buttonStyle(.plain).loffoCursor(.pointingHand).modifier(PathTooltip(text: path))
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
        .accessibilityValue(L10n.text(accessibilityStateKey))
        return Group {
            if isDirectory {
                button.contextMenu {
                    ExternalFileActionsMenu(
                        rootURL: model.root, relativePath: path, isDirectory: true)
                }
            } else {
                button
                    .contextMenu {
                        ExternalFileActionsMenu(rootURL: model.root, relativePath: path)
                    }
                    .onDrag { model.editorDrag.begin(.file(EditorDestination(path: path, kind: .source))) }
            }
        }
    }

    private func treeChangeDotColor(for kind: FileChangeKind) -> Color {
        switch kind {
        case .untracked, .added: LoffoPalette.added
        case .deleted, .conflicted: LoffoPalette.removed
        case .modified, .renamed, .indexDeleted: LoffoPalette.modified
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

    private var checkpointPinButton: some View {
        let isComparingPin = model.checkpointSession.activeCheckpoint != nil
        let hasPin = model.checkpointSession.checkpoint != nil
        let helpText: String
        if isComparingPin {
            helpText = L10n.text(
                "Exit checkpoint view (⌥Click to clear, ⌥⌘K for new round)")
        } else if hasPin {
            helpText = L10n.text("Switch to pinned checkpoint (⌥Click to clear)")
        } else {
            helpText = L10n.text("Pin working-tree checkpoint for incremental AI review (⌥⌘K)")
        }
        return LoffoIconButton(
            systemImage: hasPin ? "pin.fill" : "pin",
            label: L10n.text("Pin Working Tree Checkpoint"),
            isActive: isComparingPin,
            size: 26,
            iconSize: 12
        ) {
            model.focusesSideEditor = false
            if NSEvent.modifierFlags.contains(.option), hasPin {
                model.clearWorkingTreeCheckpoint()
            } else if isComparingPin {
                model.setCheckpointComparisonActive(false)
            } else if hasPin {
                model.setCheckpointComparisonActive(true)
            } else {
                model.pinWorkingTreeCheckpoint()
            }
        }
        .disabled(model.checkpointSession.isCapturing)
        .help(helpText)
    }

    private var comparisonScopeMenu: some View {
        let selectedGroup = model.comparisonScope
        let activeCheckpoint = model.checkpointSession.activeCheckpoint
        let allCheckpoints = model.checkpointSession.checkpoints
        let branchBase = model.checkpointSession.availableBranchBase
        let activeBranchBase = model.checkpointSession.activeBranchBase

        var items: [ToolbarMenuItem] = [
            ToolbarMenuItem(
                "head", L10n.text("Compare files to HEAD"), icon: "arrow.triangle.branch",
                selected: selectedGroup == nil && activeCheckpoint == nil && activeBranchBase == nil,
                sectionTitle: L10n.text("View Scope"))
        ]
        if let branchBase {
            items.append(
                ToolbarMenuItem(
                    "branch-base",
                    L10n.format("Branch Base (%@) → Working Tree", branchBase.referenceName),
                    icon: "arrow.triangle.merge",
                    selected: activeBranchBase != nil))
        }
        items.append(
            ToolbarMenuItem(
                "staged", L10n.text("HEAD → Index"), icon: "tray",
                selected: selectedGroup == .staged))
        items.append(
            ToolbarMenuItem(
                "unstaged", L10n.text("Index → Working Tree"), icon: "doc",
                selected: selectedGroup != nil && selectedGroup != .staged))

        for cp in allCheckpoints.reversed() {
            let label =
                allCheckpoints.count > 1
                ? L10n.format("Checkpoint #%ld (%@) → Working Tree", cp.roundNumber, cp.timeLabel)
                : L10n.format("Checkpoint (%@) → Working Tree", cp.timeLabel)
            items.append(
                ToolbarMenuItem(
                    "checkpoint:\(cp.id.uuidString)",
                    label,
                    icon: "pin.fill",
                    selected: activeCheckpoint?.id == cp.id))
        }

        var addedActionsHeader = false
        let actionsHeader = L10n.text("Review Actions")
        if !allCheckpoints.isEmpty {
            items.append(
                ToolbarMenuItem(
                    "repin", L10n.text("Pin New Checkpoint Round"), icon: "plus.circle",
                    shortcut: "⌥⌘K", sectionTitle: actionsHeader))
            items.append(
                ToolbarMenuItem(
                    "clear-pin", L10n.text("Clear Working Tree Checkpoint"), icon: "pin.slash"))
            addedActionsHeader = true
        } else if model.checkpointSession.isAvailable {
            items.append(
                ToolbarMenuItem(
                    "repin", L10n.text("Pin Working Tree Checkpoint"), icon: "pin",
                    shortcut: "⌥⌘K", sectionTitle: actionsHeader))
            addedActionsHeader = true
        }
        if !model.staging.active && model.reviewedChangesCount < model.changedFiles.count,
            onCopyUnreviewedForAI != nil
        {
            items.append(
                ToolbarMenuItem(
                    "copy-unreviewed", L10n.text("Copy Unreviewed Diffs for AI"),
                    icon: "doc.on.doc",
                    shortcut: "⌥⇧⌘C",
                    sectionTitle: addedActionsHeader ? nil : actionsHeader))
        }
        let triggerTitle: String
        let fullScopeTooltip: String
        if let compactCustom = model.checkpointSession.compactSidebarScopeTitle,
            let fullCustom = model.checkpointSession.scopeDisplayLabel
        {
            triggerTitle = compactCustom
            fullScopeTooltip = fullCustom
        } else if selectedGroup == .staged {
            triggerTitle = L10n.text("Staged")
            fullScopeTooltip = L10n.text("HEAD → Index")
        } else if selectedGroup == nil {
            triggerTitle = L10n.text("Uncommitted")
            fullScopeTooltip = L10n.text("Compare files to HEAD")
        } else {
            triggerTitle = L10n.text("Unstaged")
            fullScopeTooltip = L10n.text("Index → Working Tree")
        }
        return LoffoToolbarMenu(
            L10n.text("Compare revisions"),
            title: triggerTitle,
            borderless: true,
            items: items
        ) { id in
            // The comparison menu controls the live review. A second group's tab keeps its version.
            model.focusesSideEditor = false
            if id.hasPrefix("checkpoint:"),
                let rawUUID = UUID(uuidString: String(id.dropFirst("checkpoint:".count)))
            {
                model.selectWorkingTreeCheckpoint(id: rawUUID)
                return
            }
            switch id {
            case "head":
                model.setComparisonScope(nil)
            case "branch-base":
                model.setBranchBaseComparisonActive(true)
            case "staged":
                model.setComparisonScope(.staged)
            case "unstaged":
                model.setComparisonScope(.unstaged)
            case "repin":
                model.pinWorkingTreeCheckpoint()
            case "clear-pin":
                model.clearWorkingTreeCheckpoint()
            case "copy-unreviewed":
                onCopyUnreviewedForAI?()
            default:
                break
            }
        }
        .help(fullScopeTooltip)
    }
}

/// A selection change invalidates the two affected rows. A new projection invalidates every
/// action that captured keyboard neighbours, including after expansion or filtering.
private struct TreeRowControl<Content: View>: View, Equatable {
    let revision: UUID?
    let path: FileTreePathID
    let selected: Bool
    let focused: Bool
    let changeKind: FileChangeKind?
    let languageCode: String
    let content: () -> Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.revision == rhs.revision && lhs.path == rhs.path
            && lhs.selected == rhs.selected && lhs.focused == rhs.focused
            && lhs.changeKind == rhs.changeKind
            && lhs.languageCode == rhs.languageCode
    }

    var body: some View { content() }
}
