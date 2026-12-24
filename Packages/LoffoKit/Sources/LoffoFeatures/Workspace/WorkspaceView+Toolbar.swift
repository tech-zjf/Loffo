import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

extension WorkspaceView {
    var readerToolbarContent: some View {
        HStack(spacing: 8) {
            if canPreviewMarkdown { markdownPreviewToggle.padding(.trailing, 4) }

            Button {
                showsHistory.toggle()
            } label: {
                Label(L10n.text("History"), systemImage: "clock.arrow.circlepath")
                    .font(LoffoTypography.control)
            }
            .buttonStyle(.plain)
            .disabled(model.focusedDocumentPath == nil)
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
            .disabled(model.focusedDocumentPath == nil)
            .accessibilityLabel(L10n.text("Outline"))
            .help(L10n.text("Outline"))
            .loffoPopover(isPresented: $showsOutline) {
                outlinePopover
            }

            fileActionsMenu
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
                .frame(width: 17, height: 14)
                .foregroundStyle(selected ? LoffoPalette.accent : LoffoPalette.text)
                .frame(width: 28, height: 28)
                .background(
                    selected ? LoffoPalette.selection.opacity(0.7) : .clear, in: .rect(cornerRadius: 6)
                )
                .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(model.focusedPane.presentation == nil)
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
        return HStack(spacing: compact ? 8 : 12) {
            if pane.isComparison || (model.showsDiff && pane.route == .workspace) {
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
                if fitsSplitDiff, pane.route != .tab { diffModeToggle(compact: compact) }
                if !model.staging.active && (model.reviewed || model.canReview) {
                    reviewButton
                }
            }
            fileActionsMenu
        }
        .padding(.leading, compact ? 8 : 12)
    }

    var reviewButton: some View {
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
        let reload =
            model.focusedPane.route == .staging
            ? L10n.text("Reload Changes") : L10n.text("Reload File and Baseline")
        var items = [
            ToolbarMenuItem("reload", reload, icon: "arrow.clockwise"),
            ToolbarMenuItem("import", L10n.text("Import Editor Theme…"), icon: "square.and.arrow.down"),
            ToolbarMenuItem("reset", L10n.text("Use Default Syntax Theme"), icon: "paintpalette"),
            ToolbarMenuItem("filter", L10n.text("Filter Files"), icon: "line.3.horizontal.decrease"),
        ]
        if model.focusedPane.route == .workspace && model.showsDiff && !model.staging.active {
            items.append(
                ToolbarMenuItem(
                    "context", L10n.text(model.expandsContext ? "Collapse Context" : "Show Full File"),
                    icon: "text.alignleft"))
        }
        return LoffoToolbarMenu(L10n.text("File actions"), icon: "ellipsis", items: items) { id in
            switch id {
            case "reload":
                let pane = model.focusedPane
                switch pane.route {
                case .staging: model.refreshFiles(immediate: true)
                case .tab where pane.destination?.isIndex == true || pane.destination?.kind == .changes:
                    model.refreshFiles(immediate: true)
                case .tab:
                    (pane.side ? model.companionPane : model.primaryPane).requestReload()
                default: model.reload()
                }
            case "import": chooseSyntaxTheme()
            case "reset": editorThemes.reset()
            case "filter": focusFilter()
            case "context": model.toggleContext()
            default: break
            }
        }
    }

    func diffModeToggle(compact: Bool) -> some View {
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

}
