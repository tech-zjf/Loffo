import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

extension WorkspaceView {
    @ViewBuilder var headerBranchControl: some View {
        if model.root != nil {
            if model.repositorySupportsChanges {
                let highlighted = isBranchHovered || showsWorktrees
                let hasMultipleWorktrees = model.worktrees.count > 1
                Button {
                    toggleWorktreePopover()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(highlighted ? LoffoPalette.text : LoffoPalette.secondary)
                        Text(L10n.text(model.branchLabel))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LoffoPalette.text.opacity(0.9))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 220, alignment: .leading)
                        if hasMultipleWorktrees {
                            Text(verbatim: "\(model.worktrees.count)")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(LoffoPalette.accent)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 0.5)
                                .background(LoffoPalette.accentSubtle, in: Capsule())
                        }
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(LoffoPalette.secondary.opacity(0.8))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        highlighted ? LoffoPalette.hoverSurface : LoffoPalette.toolbarControlFill,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                LoffoPalette.border.opacity(highlighted ? 0.95 : 0.7),
                                lineWidth: 0.7)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { isBranchHovered = $0 }
                .loffoCursor(.pointingHand)
                .help(L10n.text("Switch Git Worktree (⌃⌘W)"))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(L10n.text(model.branchLabel))
                .loffoPopover(
                    isPresented: $showsWorktrees,
                    arrowEdge: .top,
                    alignment: .leading,
                    showsArrow: false,
                    spacing: 6
                ) {
                    WorktreeSwitcherPopover(
                        worktrees: model.worktrees,
                        currentRoot: model.root,
                        windowTracker: windowTracker,
                        isLoading: model.isRefreshingWorktrees,
                        onRefresh: { model.refreshWorktrees() },
                        onOpenNewWindow: { wt in
                            showsWorktrees = false
                            windowTracker.openOrFocus(
                                PendingWindowRequest(projectURL: wt.url), preferNewWindow: true)
                        },
                        onSwitchInCurrentWindow: { wt in
                            showsWorktrees = false
                            openProjectURL(wt.url)
                        },
                        onDismiss: { showsWorktrees = false })
                }
            } else {
                Text(L10n.text(model.branchLabel))
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(LoffoPalette.secondary)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(LoffoPalette.toolbarControlFill, in: Capsule())
            }
        }
    }

    var repositoryGlobalControls: some View {
        HStack(spacing: 4) {
            if model.repositorySupportsChanges {
                gitGraphHeaderButton
            }
            reviewNotesHeaderButton
        }
    }

    private var gitGraphHeaderButton: some View {
        let active = model.isGitLogPresented
        return Button {
            model.setGitLogPresented(!active)
        } label: {
            CommitGraphIcon()
                .frame(width: 14, height: 14)
                .foregroundStyle(active ? LoffoPalette.accent : LoffoPalette.secondary)
                .frame(width: 26, height: 26)
                .background(
                    active ? LoffoPalette.accentSubtle : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .accessibilityAddTraits(active ? [.isSelected] : [])
        .accessibilityLabel(L10n.text("Git Graph"))
        .help(L10n.text("Git Graph"))
    }

    var readerToolbarContent: some View {
        HStack(spacing: 4) {
            if canPreviewMarkdown { markdownPreviewToggle }

            LoffoPillButton(
                L10n.text("History"),
                icon: "clock.arrow.circlepath",
                style: showsHistory ? .bordered : .subtle
            ) {
                showsHistory.toggle()
            }
            .disabled(model.focusedDocumentPath == nil)
            .accessibilityLabel(L10n.text("History"))
            .help(L10n.text("History"))
            .loffoPopover(isPresented: $showsHistory, alignment: .trailing, showsArrow: false, spacing: 6) {
                LoffoScrollView {
                    historyPanel.padding(18).frame(width: 300, alignment: .topLeading)
                }
                .frame(maxHeight: 520)
            }

            LoffoPillButton(
                L10n.text("Outline"),
                icon: "list.bullet.indent",
                style: showsOutline ? .bordered : .subtle
            ) {
                showsOutline.toggle()
            }
            .disabled(model.focusedDocumentPath == nil)
            .accessibilityLabel(L10n.text("Outline"))
            .help(L10n.text("Outline"))
            .loffoPopover(isPresented: $showsOutline, alignment: .trailing, showsArrow: false, spacing: 6) {
                outlinePopover
            }

            fileActionsMenu
        }
    }

    @ViewBuilder var reviewNotesHeaderButton: some View {
        if model.root != nil {
            let totalCount = model.reviewNotesSession.notes.count
            let unresolvedCount = model.reviewNotesSession.unresolvedCount
            Group {
                if unresolvedCount > 0 {
                    LoffoPillButton(
                        "",
                        icon: "text.bubble.fill",
                        badge: "\(unresolvedCount)",
                        style: .accent
                    ) {
                        showsReviewNotes.toggle()
                    }
                } else if totalCount > 0 {
                    LoffoPillButton(
                        "",
                        icon: "checkmark.bubble.fill",
                        badge: "\(totalCount)",
                        style: .positive
                    ) {
                        showsReviewNotes.toggle()
                    }
                } else {
                    LoffoIconButton(
                        systemImage: "text.bubble",
                        label: L10n.text("Review Notes (⌥⌘N)"),
                        isActive: showsReviewNotes
                    ) {
                        showsReviewNotes.toggle()
                    }
                }
            }
            .help(L10n.text("Review Notes (⌥⌘N)"))
            .accessibilityLabel(L10n.text("Review Notes"))
            .loffoPopover(isPresented: $showsReviewNotes, alignment: .trailing, showsArrow: false, spacing: 6)
            {
                ReviewNotesPopover(
                    session: model.reviewNotesSession,
                    projectName: projectDisplayName,
                    branch: model.branchLabel,
                    onJump: { note in
                        showsReviewNotes = false
                        jumpToReviewNote(note)
                    },
                    onNewNote: {
                        showsReviewNotes = false
                        beginReviewNoteForCurrentSelection()
                    })
            }
        }
    }

    var markdownPreviewToggle: some View {
        let selected = isMarkdownPreviewSelected
        let action = L10n.text(selected ? "Close Markdown preview" : "Show Markdown preview")
        return Button {
            showsOutline = false
            markdownBinding.wrappedValue.toggle()
        } label: {
            MarkdownPreviewIcon()
                .stroke(style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                .frame(width: 15, height: 12.5)
                .foregroundStyle(selected ? LoffoPalette.accent : LoffoPalette.secondary)
                .frame(width: 26, height: 26)
                .background(
                    selected ? LoffoPalette.accentSubtle : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(model.focusedPane.presentation == nil)
        .loffoCursor(.pointingHand)
        .keyboardShortcut("v", modifiers: [.command, .shift])
        .accessibilityLabel(L10n.text("Markdown preview"))
        .accessibilityAddTraits(selected ? [.isToggle, .isSelected] : [.isToggle])
        .accessibilityIdentifier("markdown-preview-toggle")
        .help(action)
    }

    func documentToolbarContent(compact: Bool) -> some View {
        let pane = model.focusedPane
        let count = pane.presentation?.hunkStarts.count ?? 0
        let cursor = pane.cursor
        return HStack(spacing: 6) {
            if pane.presentation != nil
                && (pane.isComparison || (model.showsDiff && pane.route == .workspace))
            {
                HStack(spacing: 2) {
                    LoffoIconButton(
                        systemImage: "chevron.up",
                        label: L10n.text("Previous change"),
                        size: 22,
                        iconSize: 10.5
                    ) {
                        model.navigateHunk(-1)
                    }
                    .keyboardShortcut(.upArrow, modifiers: [.option])

                    Text("\(count == 0 ? 0 : cursor + 1) / \(count)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(LoffoPalette.secondary)
                        .padding(.horizontal, 4)

                    LoffoIconButton(
                        systemImage: "chevron.down",
                        label: L10n.text("Next change"),
                        size: 22,
                        iconSize: 10.5
                    ) {
                        model.navigateHunk(1)
                    }
                    .keyboardShortcut(.downArrow, modifiers: [.option])
                }
                .fixedSize(horizontal: true, vertical: false)
                .disabled(count == 0)
                .padding(.horizontal, 3)
                .frame(height: 26)
                .background(
                    LoffoPalette.toolbarControlFill,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(LoffoPalette.border.opacity(0.7), lineWidth: 0.7)
                }

                if fitsSplitDiff, pane.route != .tab { diffModeToggle(compact: compact) }
                if !model.staging.active && (model.reviewed || model.canReview) {
                    reviewButton
                }
            }
            fileActionsMenu
        }
    }

    var reviewButton: some View {
        let isReviewed = model.reviewed
        let title = L10n.text(isReviewed ? "Reviewed" : "Mark as reviewed")
        let icon = isReviewed ? "checkmark.circle.fill" : "circle"
        let helpText =
            isReviewed
            ? L10n.text("Click to mark as unreviewed (⌥⌘R)")
            : L10n.text("Mark as reviewed (⌥⌘R)")
        return LoffoPillButton(
            title,
            icon: icon,
            style: isReviewed ? .positive : .bordered
        ) {
            model.toggleReviewed()
        }
        .keyboardShortcut("r", modifiers: [.command, .option])
        .disabled(!isReviewed && !model.canReview)
        .accessibilityLabel(title)
        .help(helpText)
    }

    var outlinePopover: some View {
        LoffoScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.text("File outline")).fontWeight(.medium)
                switch outlineState {
                case .ready(let id, .unsupported) where id == model.focusedPane.presentation?.id:
                    Text(L10n.text("Outline is unavailable for this file type."))
                        .foregroundStyle(LoffoPalette.secondary)
                case .ready(let id, .declarations(let symbols, let partial))
                where id == model.focusedPane.presentation?.id:
                    if partial {
                        Text(L10n.text("Showing a partial outline."))
                            .foregroundStyle(LoffoPalette.secondary)
                    } else if symbols.isEmpty {
                        Text(L10n.text("No recognized declarations in this file."))
                            .foregroundStyle(LoffoPalette.secondary)
                    }
                    ForEach(symbols) { symbol in
                        Button {
                            guard id == model.focusedPane.presentation?.id else { return }
                            model.navigateToLine(symbol.line)
                            showsOutline = false
                        } label: {
                            OutlineSymbolRow(name: symbol.displayText)
                        }
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                        .loffoCursor(.pointingHand)
                        .accessibilityLabel(symbol.displayText)
                    }
                case .failed(let id) where id == model.focusedPane.presentation?.id:
                    Text(L10n.text("The outline could not be prepared."))
                        .foregroundStyle(LoffoPalette.secondary)
                default:
                    if model.focusedPane.presentation == nil {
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

    var fileActionsMenu: some View {
        let pane = model.focusedPane
        let reload =
            pane.route == .staging
            ? L10n.text("Reload Changes") : L10n.text("Reload File and Baseline")
        var items: [ToolbarMenuItem] = []

        // Section 1: In-file navigation
        if pane.presentation != nil {
            items.append(
                ToolbarMenuItem(
                    "find", L10n.text("Find in File…"), icon: "magnifyingglass", shortcut: "⌘F"))
            items.append(
                ToolbarMenuItem(
                    "goto", L10n.text("Go to Line…"), icon: "arrow.turn.down.right", shortcut: "⌘G"))
        }

        // Section 2: Current diff view toggles
        let isDiffPane = pane.isComparison || (pane.route == .workspace && model.showsDiff)
        if pane.presentation != nil && isDiffPane {
            var addedDiffHeader = false
            if pane.route == .workspace && model.showsDiff && !model.staging.active {
                items.append(
                    ToolbarMenuItem(
                        "context",
                        L10n.text(model.expandsContext ? "Collapse Context" : "Show Full File"),
                        icon: "text.alignleft",
                        sectionBreakBefore: true))
                addedDiffHeader = true
            }
            items.append(
                ToolbarMenuItem(
                    "whitespace",
                    L10n.text("Ignore Whitespace"),
                    icon: "space",
                    selected: model.ignoresWhitespace,
                    sectionBreakBefore: !addedDiffHeader))
        }

        // Section 3: AI & external handoff for the focused file/workspace
        var startedHandoff = false
        if pane.presentation != nil {
            items.append(
                ToolbarMenuItem(
                    "copyAI", L10n.text("Copy for AI"), icon: "doc.on.clipboard",
                    shortcut: "⇧⌘C", sectionBreakBefore: true))
            items.append(
                ToolbarMenuItem(
                    "addNote", L10n.text("Add Review Note…"), icon: "text.bubble",
                    shortcut: "⇧⌘N"))
            startedHandoff = true
        }
        if pane.path != nil, let editor = ExternalAppLauncher.preferredEditor() {
            items.append(
                ToolbarMenuItem(
                    "openEditor",
                    L10n.format("Open in %@", editor.kind.displayName),
                    icon: "arrow.up.forward.app",
                    sectionBreakBefore: !startedHandoff))
            startedHandoff = true
        }
        if model.root != nil, let term = ExternalAppLauncher.preferredTerminal() {
            items.append(
                ToolbarMenuItem(
                    "openTerminal",
                    L10n.format("Open in %@", term.kind.displayName),
                    icon: "terminal",
                    sectionBreakBefore: !startedHandoff))
        }

        // Section 4: Reload current document / changes
        items.append(
            ToolbarMenuItem(
                "reload", reload, icon: "arrow.clockwise", sectionBreakBefore: true))

        return LoffoToolbarMenu(L10n.text("File actions"), icon: "ellipsis", items: items) { id in
            switch id {
            case "find": openFindBar()
            case "goto": openGoToLine()
            case "copyAI": copyCurrentSelectionForAI()
            case "addNote": beginReviewNoteForCurrentSelection()
            case "openEditor":
                if let root = model.root, let path = pane.path,
                    let editor = ExternalAppLauncher.preferredEditor()
                {
                    let fileURL = root.appending(path: path)
                    ExternalAppLauncher.open(
                        file: fileURL, line: activeSelection?.startLine, in: editor)
                }
            case "openTerminal":
                if let root = model.root, let term = ExternalAppLauncher.preferredTerminal() {
                    ExternalAppLauncher.openDirectory(root, in: term)
                }
            case "whitespace": setIgnoreWhitespacePreference(!model.ignoresWhitespace)
            case "reload":
                switch pane.route {
                case .staging: model.refreshFiles(immediate: true)
                case .tab where pane.destination?.isIndex == true || pane.destination?.kind == .changes:
                    model.refreshFiles(immediate: true)
                case .tab:
                    (pane.side ? model.companionPane : model.primaryPane).requestReload()
                default: model.reload()
                }
            case "context": setExpandContextPreference(!model.expandsContext)
            default: break
            }
        }
    }

    func diffModeToggle(compact: Bool) -> some View {
        let currentMode = usesSideBySideDiff ? "Side-by-side diff" : "Unified diff"
        return HStack(spacing: 2) {
            diffModeSegment(
                selected: !usesSideBySideDiff,
                icon: "text.alignleft",
                title: compact ? nil : L10n.text("Unified"),
                help: L10n.text("Unified diff")
            ) {
                usesSideBySideDiff = false
            }
            diffModeSegment(
                selected: usesSideBySideDiff,
                icon: "rectangle.split.2x1",
                title: compact ? nil : L10n.text("Split"),
                help: L10n.text("Side-by-side diff")
            ) {
                usesSideBySideDiff = true
            }
        }
        .padding(2)
        .frame(height: 26)
        .fixedSize(horizontal: true, vertical: false)
        .background(
            LoffoPalette.toolbarControlFill,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(LoffoPalette.border.opacity(0.7), lineWidth: 0.7)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.text("Toggle diff layout"))
        .accessibilityValue(L10n.text(currentMode))
    }

    private func diffModeSegment(
        selected: Bool,
        icon: String,
        title: String?,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                if let title {
                    Text(verbatim: title)
                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(selected ? LoffoPalette.text : LoffoPalette.secondary)
            .padding(.horizontal, title == nil ? 6 : 8)
            .frame(height: 22)
            .background(
                selected ? LoffoPalette.elevatedSurface : .clear,
                in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            )
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .strokeBorder(LoffoPalette.border.opacity(0.85), lineWidth: 0.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .help(help)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    @MainActor func prepareOutline() async {
        guard showsOutline, let path = model.focusedDocumentPath,
            let presentation = model.focusedPane.presentation
        else {
            outlineState = .preparing
            return
        }
        outlineState = .preparing
        do {
            let symbols =
                try await model.outlineProjectionCache?.outline(for: presentation, path: path) ?? .unsupported
            guard !Task.isCancelled, showsOutline, model.focusedPane.presentation?.id == presentation.id
            else { return }
            outlineState = .ready(presentation.id, symbols)
        } catch {
            guard !Task.isCancelled, showsOutline, model.focusedPane.presentation?.id == presentation.id
            else { return }
            outlineState = .failed(presentation.id)
        }
    }

    var lastCommit: some View {
        CommitSummary(commits: model.history, error: model.historyError)
    }

    private var fileHistoryList: some View {
        FileHistoryList(commits: model.history, error: model.historyError, open: openHistoryPatch)
            .id(model.fileHistorySession.request)
    }

    private func openHistoryPatch(_ commit: FileCommit, parent: String?) {
        guard let target = commit.patchDestination(parent: parent, fallbackPath: model.focusedDocumentPath)
        else { return }
        showsHistory = false
        model.openEditor(target, toSide: model.focusesSideEditor)
    }

    var historyPanel: some View {
        VStack(alignment: .leading, spacing: 20) {
            lastCommit
            if let target = model.focusedPane.destination, target.kind == .source,
                let snapshot = model.focusedPane.presentation?.readingSnapshot,
                let line = model.focusedPane.item?.bookmark.selectedLine(contentID: snapshot.id)
            {
                SelectedLineHistory(line: line, open: openHistoryPatch) {
                    try await model.lineHistory(for: target, line: line, snapshot: snapshot)
                }.id(
                    LineHistorySelection(
                        target: target, version: snapshot.id, line: line,
                        historyRequest: model.fileHistorySession.request))
            }
            Divider()
            fileHistoryList
        }
    }

    var commandPaletteItems: [CommandPaletteItem] {
        let pane = model.focusedPane
        let hasDoc = pane.presentation != nil && pane.route != .graph
        let hasRepo = model.repositorySupportsChanges
        let hasProject = model.root != nil
        let hasUnreviewed = model.reviewedChangesCount < model.changedFiles.count

        var list: [CommandPaletteItem] = [
            CommandPaletteItem(
                id: "open-settings",
                title: L10n.text("Settings…"),
                keywords: "settings preferences theme appearance font 设置 偏好 主题",
                icon: "gearshape",
                shortcut: "⌘,",
                isEnabled: true,
                action: { openSettings(.general) }),
            CommandPaletteItem(
                id: "open-shortcuts",
                title: L10n.text("Keyboard Shortcuts"),
                keywords: "keyboard shortcuts keymap hotkeys 快捷键",
                icon: "keyboard",
                shortcut: "⌘/",
                isEnabled: true,
                action: { openSettings(.shortcuts) }),
            CommandPaletteItem(
                id: "quick-open",
                title: L10n.text("Quick Open File…"),
                keywords: "quick open file filter path 跳转 搜索文件",
                icon: "magnifyingglass",
                shortcut: "⌘P",
                isEnabled: hasProject,
                action: { focusFilter() }),
            CommandPaletteItem(
                id: "project-search",
                title: L10n.text("Search in Project…"),
                keywords: "search in project grep regex 全仓搜索 全局搜索",
                icon: "text.magnifyingglass",
                shortcut: "⇧⌘F",
                isEnabled: hasProject,
                action: { activateProjectSearch(seedingSelection: true) }),
            CommandPaletteItem(
                id: "find-in-file",
                title: L10n.text("Find in File…"),
                keywords: "find in file 文本查找 文件内查找",
                icon: "doc.text.magnifyingglass",
                shortcut: "⌘F",
                isEnabled: hasDoc,
                action: { openFindBar() }),
            CommandPaletteItem(
                id: "go-to-line",
                title: L10n.text("Go to Line…"),
                keywords: "go to line jump 行跳转 跳转到行",
                icon: "arrow.turn.down.right",
                shortcut: "⌘G",
                isEnabled: hasDoc,
                action: { openGoToLine() }),
            CommandPaletteItem(
                id: "go-to-definition",
                title: L10n.text("Go to Definition"),
                keywords: "go to definition symbol jump 跳转到定义 查看定义",
                icon: "curlybraces.square",
                shortcut: "⌃⌘J",
                isEnabled: hasProject,
                action: { triggerGoToDefinitionFromSelection() }),
            CommandPaletteItem(
                id: "compare-branch-base",
                title: L10n.text("Compare to Branch Base"),
                keywords: "branch base merge-base main master pr pull request 分支基线 主干对比 合并基线",
                icon: "arrow.triangle.merge",
                shortcut: nil,
                isEnabled: hasRepo && model.checkpointSession.availableBranchBase != nil,
                action: { model.setBranchBaseComparisonActive(true) }),
            CommandPaletteItem(
                id: "pin-checkpoint",
                title: L10n.text("Pin Working Tree Checkpoint"),
                keywords: "pin checkpoint snapshot baseline incremental ai round 检查点 临时基线 增量",
                icon: "pin",
                shortcut: "⌥⌘K",
                isEnabled: hasRepo && model.checkpointSession.isAvailable,
                action: { model.pinWorkingTreeCheckpoint() }),
            CommandPaletteItem(
                id: "clear-checkpoint",
                title: L10n.text("Clear Working Tree Checkpoint"),
                keywords: "clear unpin checkpoint 清除检查点",
                icon: "pin.slash",
                shortcut: nil,
                isEnabled: model.checkpointSession.checkpoint != nil,
                action: { model.clearWorkingTreeCheckpoint() }),
            CommandPaletteItem(
                id: "copy-for-ai",
                title: L10n.text("Copy for AI"),
                keywords: "copy for ai snippet prompt 复制给AI",
                icon: "doc.on.clipboard",
                shortcut: "⇧⌘C",
                isEnabled: hasDoc,
                action: { copyCurrentSelectionForAI() }),
            CommandPaletteItem(
                id: "copy-unreviewed-ai",
                title: L10n.text("Copy Unreviewed Diffs for AI"),
                keywords: "copy unreviewed diffs batch ai review prompt 导出未审 批量复制",
                icon: "doc.on.doc",
                shortcut: "⌥⇧⌘C",
                isEnabled: hasRepo && hasUnreviewed,
                action: { copyUnreviewedDiffsForAI() }),
            CommandPaletteItem(
                id: "add-review-note",
                title: L10n.text("Add Review Note…"),
                keywords: "add review note comment ai feedback 添加批注 审查意见",
                icon: "text.bubble",
                shortcut: "⇧⌘N",
                isEnabled: hasDoc,
                action: { beginReviewNoteForCurrentSelection() }),
            CommandPaletteItem(
                id: "view-review-notes",
                title: L10n.text("Review Notes"),
                keywords: "view review notes queue 查看批注",
                icon: "text.bubble.fill",
                shortcut: "⌥⌘N",
                isEnabled: hasProject,
                action: { showsReviewNotes.toggle() }),
            CommandPaletteItem(
                id: "mark-reviewed",
                title: L10n.text("Mark as reviewed"),
                keywords: "mark as reviewed approve 标记已审",
                icon: "checkmark.circle",
                shortcut: "⌥⌘R",
                isEnabled: model.canReview && !model.reviewed,
                action: { model.markReviewed() }),
            CommandPaletteItem(
                id: "next-unreviewed",
                title: L10n.text("Next Unreviewed File"),
                keywords: "next unreviewed file 下一个未审",
                icon: "arrow.down.to.line.compact",
                shortcut: "⌥⌘↓",
                isEnabled: !model.changedFiles.isEmpty && hasUnreviewed,
                action: { _ = model.selectNextUnreviewedChange() }),
            CommandPaletteItem(
                id: "switch-unified-diff",
                title: L10n.text("Switch to unified diff"),
                keywords: "diff unified inline 单栏 统一对比",
                icon: "list.bullet",
                shortcut: nil,
                isEnabled: hasProject && usesSideBySideDiff,
                action: { usesSideBySideDiff = false }),
            CommandPaletteItem(
                id: "switch-split-diff",
                title: L10n.text("Switch to side-by-side diff"),
                keywords: "diff split side by side 双栏 并排对比",
                icon: "rectangle.split.2x1",
                shortcut: nil,
                isEnabled: hasProject && !usesSideBySideDiff && fitsSplitDiff,
                action: { usesSideBySideDiff = true }),
            CommandPaletteItem(
                id: "next-hunk",
                title: L10n.text("Next change"),
                keywords: "diff next change hunk 下一个变更",
                icon: "chevron.down",
                shortcut: "⌥↓",
                isEnabled: (pane.presentation?.hunkStarts.count ?? 0) > 0,
                action: { model.navigateHunk(1) }),
            CommandPaletteItem(
                id: "prev-hunk",
                title: L10n.text("Previous change"),
                keywords: "diff previous change hunk 上一个变更",
                icon: "chevron.up",
                shortcut: "⌥↑",
                isEnabled: (pane.presentation?.hunkStarts.count ?? 0) > 0,
                action: { model.navigateHunk(-1) }),
            CommandPaletteItem(
                id: "toggle-ignore-ws",
                title: L10n.text("Ignore Whitespace"),
                keywords: "diff ignore whitespace 忽略空白",
                icon: "space",
                shortcut: nil,
                isEnabled: pane.isComparison || model.showsDiff,
                action: { setIgnoreWhitespacePreference(!model.ignoresWhitespace) }),
            CommandPaletteItem(
                id: "git-worktrees",
                title: L10n.text("Switch Git Worktree…"),
                keywords: "git worktree branch parallel agent 切换工作树",
                icon: "arrow.triangle.branch",
                shortcut: "⌃⌘W",
                isEnabled: hasRepo,
                action: { toggleWorktreePopover() }),
            CommandPaletteItem(
                id: "git-graph",
                title: L10n.text("Git Graph"),
                keywords: "git graph history commits log 提交图谱 历史",
                icon: "point.3.connected.trianglepath.dotted",
                shortcut: nil,
                isEnabled: hasRepo,
                action: {
                    if !model.showsDiff { model.setDiff(true) }
                    model.setGitLogPresented(true)
                }),
            CommandPaletteItem(
                id: "toggle-markdown",
                title: L10n.text(
                    isMarkdownPreviewSelected
                        ? "Close Markdown preview" : "Show Markdown preview"),
                keywords: "markdown preview mermaid 预览",
                icon: "doc.richtext",
                shortcut: "⇧⌘V",
                isEnabled: canPreviewMarkdown && pane.presentation != nil,
                action: { markdownBinding.wrappedValue.toggle() }),
            CommandPaletteItem(
                id: "toggle-wrap",
                title: L10n.text("Soft Wrap"),
                keywords: "soft wrap line 自动换行 软换行",
                icon: "text.word.spacing",
                shortcut: "⌥Z",
                isEnabled: true,
                action: { softWrap.toggle() }),
            CommandPaletteItem(
                id: "toggle-sidebar",
                title: L10n.text("Toggle Sidebar"),
                keywords: "toggle sidebar collapse expand files 侧边栏 收起 展开",
                icon: "sidebar.left",
                shortcut: "⌘B",
                isEnabled: hasProject,
                action: { setSidebarCollapsed(!isSidebarCollapsed) }),
            CommandPaletteItem(
                id: "show-changes",
                title: L10n.text("Changes"),
                keywords: "changes git diff status 变更审阅",
                icon: "arrow.left.arrow.right",
                shortcut: nil,
                isEnabled: hasRepo,
                action: {
                    showsProjectSearch = false
                    setSidebarCollapsed(false)
                    model.setDiff(true)
                }),
            CommandPaletteItem(
                id: "appearance-dark",
                title: L10n.text("Appearance: Dark"),
                keywords: "theme appearance dark mode 暗黑模式 深色",
                icon: "moon",
                shortcut: nil,
                isEnabled: effectiveAppearancePreference != .dark,
                action: { setAppearance(.dark) }),
            CommandPaletteItem(
                id: "appearance-light",
                title: L10n.text("Appearance: Light"),
                keywords: "theme appearance light mode 浅色 亮色",
                icon: "sun.max",
                shortcut: nil,
                isEnabled: effectiveAppearancePreference != .light,
                action: { setAppearance(.light) }),
            CommandPaletteItem(
                id: "appearance-system",
                title: L10n.text("Appearance: System"),
                keywords: "theme appearance system auto 跟随系统",
                icon: "circle.lefthalf.filled",
                shortcut: nil,
                isEnabled: effectiveAppearancePreference != .system,
                action: { setAppearance(.system) }),
            CommandPaletteItem(
                id: "language-zh-hans",
                title: L10n.text("Language: Simplified Chinese"),
                keywords: "language chinese zh-hans 中文 简体中文 语言",
                icon: "globe",
                shortcut: nil,
                isEnabled: effectiveLanguagePreference != .simplifiedChinese,
                action: { setLanguage(.simplifiedChinese) }),
            CommandPaletteItem(
                id: "language-en",
                title: L10n.text("Language: English"),
                keywords: "language english en 英文 英语 语言",
                icon: "globe",
                shortcut: nil,
                isEnabled: effectiveLanguagePreference != .english,
                action: { setLanguage(.english) }),
            CommandPaletteItem(
                id: "language-system",
                title: L10n.text("Language: System"),
                keywords: "language system auto 语言 跟随系统",
                icon: "globe",
                shortcut: nil,
                isEnabled: effectiveLanguagePreference != .system,
                action: { setLanguage(.system) }),
            CommandPaletteItem(
                id: "import-theme",
                title: L10n.text("Import Editor Theme…"),
                keywords: "import theme vscode zed 导入主题 配色",
                icon: "square.and.arrow.down",
                shortcut: nil,
                isEnabled: true,
                action: { chooseSyntaxTheme() }),
            CommandPaletteItem(
                id: "open-folder",
                title: L10n.text("Open Folder…"),
                keywords: "open folder project repository 打开文件夹 项目",
                icon: "folder",
                shortcut: "⌘O",
                isEnabled: true,
                action: { chooseFolder() }),
        ]

        if let root = model.root {
            for terminal in ExternalAppLauncher.installedTerminals() {
                list.append(
                    CommandPaletteItem(
                        id: "open-terminal-\(terminal.id)",
                        title: L10n.format("Open in %@", terminal.kind.displayName),
                        keywords: "open terminal shell cli \(terminal.kind.displayName) 打开终端",
                        icon: "terminal",
                        shortcut: nil,
                        isEnabled: true,
                        action: { ExternalAppLauncher.openDirectory(root, in: terminal) }))
            }
            if let path = pane.path {
                let fileURL = root.appendingPathComponent(path)
                let line = activeSelection?.startLine
                for editor in ExternalAppLauncher.installedEditors() {
                    list.append(
                        CommandPaletteItem(
                            id: "open-editor-\(editor.id)",
                            title: L10n.format("Open in %@", editor.kind.displayName),
                            keywords: "open external editor ide \(editor.kind.displayName) 外部编辑器打开",
                            icon: "arrow.up.forward.app",
                            shortcut: nil,
                            isEnabled: true,
                            action: {
                                ExternalAppLauncher.open(file: fileURL, line: line, in: editor)
                            }))
                }
            }
        }
        return list
    }
}
