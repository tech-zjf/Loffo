import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

extension WorkspaceView {
    private func monitoringStatusLabel(updating: Bool) -> String {
        if model.showsMonitoringUnavailableWarning {
            return L10n.text("File monitoring unavailable")
        }
        return updating ? L10n.text("Updating") : L10n.text("Watching files")
    }

    private var isSoftWrapPausedForFocusedPane: Bool {
        if isFocusedPaneSideBySide { return true }
        let lines = model.focusedPane.presentation?.estimatedLineCount ?? 0
        return lines > CodeEditor.softWrapMaximumLines
    }

    var statusBar: some View {
        let pane = model.focusedPane
        let currentError = pane.failure
        let updating = model.isRefreshingFiles || pane.loading
        let wrapPaused = isSoftWrapPausedForFocusedPane
        return HStack(spacing: 12) {
            HStack(spacing: 5) {
                Circle()
                    .fill(
                        currentError == nil && !model.showsMonitoringUnavailableWarning
                            ? LoffoPalette.added : LoffoPalette.warning
                    )
                    .frame(width: 5.5, height: 5.5)
                Text(monitoringStatusLabel(updating: updating))
                    .lineLimit(1)
            }

            if model.repositorySupportsChanges && (model.showsDiff || pane.isComparison) {
                statusScopeControl
            } else if let label = pane.scopeLabel {
                Label(label, systemImage: "arrow.left.arrow.right")
                    .lineLimit(1)
                    .help(label)
            }

            Spacer(minLength: 8)
                .frame(height: LoffoMetrics.statusBar)
                .background(WindowTitleBarBackground())

            if pane.route == .graph {
                Text(L10n.text("Git Graph"))
            } else {
                if model.ignoresWhitespace && (pane.isComparison || model.showsDiff) {
                    Button {
                        setIgnoreWhitespacePreference(false)
                    } label: {
                        Text(L10n.text("Ignore WS"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(LoffoPalette.text.opacity(0.85))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(LoffoPalette.toolbarControlFill, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(LoffoPalette.border.opacity(0.7), lineWidth: 0.6)
                            }
                    }
                    .buttonStyle(.plain)
                    .loffoCursor(.pointingHand)
                    .help(L10n.text("Whitespace changes are ignored. Click to show all changes."))
                }

                if softWrap {
                    Button {
                        softWrap.toggle()
                    } label: {
                        Text(wrapPaused ? L10n.text("Wrap (paused)") : L10n.text("Wrap"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(
                                wrapPaused
                                    ? LoffoPalette.secondary.opacity(0.75)
                                    : LoffoPalette.secondary
                            )
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                wrapPaused ? .clear : LoffoPalette.toolbarControlFill,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .loffoCursor(.pointingHand)
                    .help(
                        wrapPaused
                            ? L10n.text(
                                "Soft Wrap paused in split diff or files over 15,000 lines")
                            : L10n.text("Soft Wrap active (⌥Z)")
                    )
                }

                if abs(editorFontSize - Double(LoffoMetrics.codeSize)) >= 0.5 {
                    let pct = Int((editorFontSize / Double(LoffoMetrics.codeSize) * 100).rounded())
                    Button {
                        editorFontSize = Double(LoffoMetrics.codeSize)
                    } label: {
                        Text(verbatim: "\(pct)%")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(LoffoPalette.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(LoffoPalette.toolbarControlFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .loffoCursor(.pointingHand)
                    .help(L10n.text("Reset zoom to 100% (⌘0)"))
                }

                if let path = pane.path {
                    HStack(spacing: 4) {
                        Text(path).lineLimit(1).truncationMode(.middle).help(path)
                        Button {
                            copyPathFeedback.copy(path) { value in
                                NSPasteboard.general.clearContents()
                                return NSPasteboard.general.setString(value, forType: .string)
                            }
                        } label: {
                            Image(
                                systemName: copyPathFeedback.isCopied ? "checkmark" : "square.on.square"
                            )
                            .font(.system(size: 10))
                            .foregroundStyle(
                                copyPathFeedback.isCopied ? LoffoPalette.added : LoffoPalette.text
                            )
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focused($copyPathFocused)
                        .loffoCursor(.pointingHand)
                        .opacity(
                            isFileNameHovered || copyPathFeedback.isCopied || copyPathFocused ? 1 : 0
                        )
                        .allowsHitTesting(
                            isFileNameHovered || copyPathFeedback.isCopied || copyPathFocused
                        )
                        .help(L10n.text(copyPathFeedback.isCopied ? "Copied" : "Copy path"))
                        .accessibilityLabel(L10n.text(copyPathFeedback.isCopied ? "Copied" : "Copy path"))
                    }
                    .frame(maxWidth: 420, alignment: .trailing)
                    .contentShape(Rectangle())
                    .onHover { isFileNameHovered = $0 }
                    .contextMenu {
                        ExternalFileActionsMenu(
                            rootURL: model.root,
                            relativePath: path,
                            line: activeSelection?.startLine,
                            onCopyForAI: { copyCurrentSelectionForAI() })
                    }
                }

                if let fileExtension = pane.path.map({
                    URL(fileURLWithPath: $0).pathExtension.uppercased()
                }), !fileExtension.isEmpty {
                    Text(fileExtension)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LoffoPalette.secondary.opacity(0.85))
                        .lineLimit(1)
                        .help(L10n.format("File type: %@", fileExtension))
                }
                if pane.path != nil && pane.presentation != nil {
                    Text(L10n.text("UTF-8"))
                        .monospacedDigit()
                        .foregroundStyle(LoffoPalette.secondary.opacity(0.75))
                    if pane.isSource {
                        Image(systemName: "lock")
                            .font(.system(size: 9.5))
                            .foregroundStyle(LoffoPalette.secondary.opacity(0.65))
                            .help(L10n.text("Read only"))
                    }
                }
            }
        }
        .font(LoffoTypography.metadata)
        .foregroundStyle(LoffoPalette.secondary)
        .padding(.horizontal, 12)
        .frame(height: LoffoMetrics.statusBar)
        .background(LoffoPalette.canvas)
        .overlay(alignment: .top) { Rectangle().fill(LoffoPalette.border.opacity(0.85)).frame(height: 0.5) }
    }

    private var statusScopeControl: some View {
        let selectedGroup = model.comparisonScope
        let activeCheckpoint = model.checkpointSession.activeCheckpoint
        let allCheckpoints = model.checkpointSession.checkpoints
        let branchBase = model.checkpointSession.availableBranchBase
        let activeBranchBase = model.checkpointSession.activeBranchBase
        let title: String
        if let customLabel = model.checkpointSession.scopeDisplayLabel {
            title = customLabel
        } else if selectedGroup == .staged {
            title = L10n.text("HEAD → Index")
        } else if selectedGroup != nil {
            title = L10n.text("Index → Working Tree")
        } else if model.baselineLabel != "HEAD", !model.baselineLabel.isEmpty {
            title = "\(L10n.text("Compare files to HEAD")) (\(model.baselineLabel))"
        } else {
            title = L10n.text("Compare files to HEAD")
        }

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
        if !allCheckpoints.isEmpty {
            items.append(
                ToolbarMenuItem(
                    "repin", L10n.text("Pin New Checkpoint Round"), icon: "plus.circle",
                    shortcut: "⌥⌘K", sectionTitle: L10n.text("Review Actions")))
            items.append(
                ToolbarMenuItem(
                    "clear-pin", L10n.text("Clear Working Tree Checkpoint"), icon: "pin.slash"))
        } else if model.checkpointSession.isAvailable {
            items.append(
                ToolbarMenuItem(
                    "repin", L10n.text("Pin Working Tree Checkpoint"), icon: "pin",
                    shortcut: "⌥⌘K", sectionTitle: L10n.text("Review Actions")))
        }

        let scopeIcon =
            if activeCheckpoint != nil {
                "pin.fill"
            } else if activeBranchBase != nil {
                "arrow.triangle.merge"
            } else {
                "arrow.left.arrow.right"
            }

        return LoffoToolbarMenu(
            L10n.text("Compare revisions"),
            title: title,
            icon: scopeIcon,
            borderless: true,
            items: items
        ) { id in
            model.focusesSideEditor = false
            if id.hasPrefix("checkpoint:"),
                let rawUUID = UUID(uuidString: String(id.dropFirst("checkpoint:".count)))
            {
                model.selectWorkingTreeCheckpoint(id: rawUUID)
                return
            }
            switch id {
            case "head": model.setComparisonScope(nil)
            case "branch-base": model.setBranchBaseComparisonActive(true)
            case "staged": model.setComparisonScope(.staged)
            case "unstaged": model.setComparisonScope(.unstaged)
            case "repin": model.pinWorkingTreeCheckpoint()
            case "clear-pin": model.clearWorkingTreeCheckpoint()
            default: break
            }
        }
        .help(L10n.text("Compare revisions"))
    }
}
