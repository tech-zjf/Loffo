import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct WorktreeSwitcherPopover: View {
    let worktrees: [RepositoryWorktree]
    let currentRoot: URL?
    @ObservedObject var windowTracker: OpenWindowTracker
    let isLoading: Bool
    let onRefresh: () -> Void
    let onOpenNewWindow: (RepositoryWorktree) -> Void
    let onSwitchInCurrentWindow: (RepositoryWorktree) -> Void
    let onDismiss: () -> Void

    @State private var filter = ""
    @State private var selectedIndex = 0
    @State private var hoveredID: String?
    @FocusState private var filterFocused: Bool

    private var currentCanonicalPath: String? {
        currentRoot.map(OpenWindowTracker.canonicalPath)
    }

    private var filteredWorktrees: [RepositoryWorktree] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return worktrees }
        return worktrees.filter { item in
            item.displayBranch.lowercased().contains(query)
                || item.folderName.lowercased().contains(query)
                || item.abbreviatedPath.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if worktrees.count > 4 || !filter.isEmpty {
                searchField
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
            hairline
            listBody
            if worktrees.count > 1 {
                hairline
                footerLegend
            }
        }
        .frame(width: 368)
        .onChange(of: filteredWorktrees.count) {
            selectedIndex = min(selectedIndex, max(0, filteredWorktrees.count - 1))
        }
        .task {
            if let current = currentCanonicalPath,
                let idx = filteredWorktrees.firstIndex(where: { $0.standardizedPath == current })
            {
                selectedIndex = idx
            }
            if worktrees.count > 4 {
                await Task.yield()
                filterFocused = true
            }
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(LoffoPalette.border.opacity(0.65))
            .frame(height: 0.5)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(L10n.text("Git Worktrees"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(LoffoPalette.text)
            if !worktrees.isEmpty {
                Text(verbatim: "\(worktrees.count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LoffoPalette.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(LoffoPalette.toolbarControlFill, in: Capsule())
            }
            let dirtyCount = worktrees.filter { ($0.activity?.changedFileCount ?? 0) > 0 }.count
            if dirtyCount > 0 {
                Text(L10n.format("%ld active", dirtyCount))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(LoffoPalette.added)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 1.5)
                    .background(LoffoPalette.added.opacity(0.12), in: Capsule())
            }
            Spacer()
            if isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                        .foregroundStyle(LoffoPalette.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .loffoCursor(.pointingHand)
                .help(L10n.text("Refresh worktrees"))
                .accessibilityLabel(L10n.text("Refresh worktrees"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(LoffoPalette.secondary)
            TextField(L10n.text("Filter worktrees by branch or folder"), text: $filter)
                .font(LoffoTypography.listRow)
                .textFieldStyle(.plain)
                .focused($filterFocused)
                .onKeyPress(.downArrow) {
                    stepSelection(1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    stepSelection(-1)
                    return .handled
                }
                .onKeyPress(.return, phases: .down) { press in
                    activateSelected(switchHere: press.modifiers.contains(.option))
                    return .handled
                }
                .accessibilityLabel(L10n.text("Filter worktrees by branch or folder"))
        }
        .padding(.horizontal, 10)
        .frame(height: 29)
        .background(LoffoPalette.sidebarSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(LoffoPalette.border.opacity(0.75), lineWidth: 0.75)
        }
    }

    private var listBody: some View {
        ScrollViewReader { proxy in
            LoffoScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if filteredWorktrees.isEmpty {
                        Text(
                            worktrees.isEmpty
                                ? L10n.text("No Git worktrees detected.")
                                : L10n.text("No matching worktrees.")
                        )
                        .font(LoffoTypography.metadata)
                        .foregroundStyle(LoffoPalette.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 16)
                    } else {
                        ForEach(Array(filteredWorktrees.enumerated()), id: \.element.id) { index, worktree in
                            worktreeRow(worktree, index: index)
                                .id(worktree.id)
                        }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 320)
            .onChange(of: selectedIndex) { _, idx in
                if filteredWorktrees.indices.contains(idx) {
                    proxy.scrollTo(filteredWorktrees[idx].id)
                }
            }
        }
    }

    private func worktreeRow(_ worktree: RepositoryWorktree, index: Int) -> some View {
        let isCurrent = worktree.standardizedPath == currentCanonicalPath
        let isOpenElsewhere =
            !isCurrent && windowTracker.isOpen(standardizedPath: worktree.standardizedPath)
        let isUnavailable = worktree.isBare || worktree.isPrunable
        let isHovered = hoveredID == worktree.id
        let isHighlighted = !isUnavailable && (isHovered || index == selectedIndex)
        let showShortCommit = !worktree.isDetached && worktree.shortCommit != nil
        let showMainTag =
            worktree.isMain && worktrees.count > 1 && worktree.branch != "main"

        return Button {
            let optionHeld = NSEvent.modifierFlags.contains(.option)
            trigger(worktree, switchHere: optionHeld)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                statusDot(isCurrent: isCurrent, isOpenElsewhere: isOpenElsewhere)
                    .padding(.top, 5)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: worktree.displayBranch)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(isCurrent ? LoffoPalette.accent : LoffoPalette.text)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if showMainTag {
                            metaBadge(L10n.text("main"))
                        }
                        if worktree.isLocked {
                            metaBadge(L10n.text("locked"))
                        }
                        if showShortCommit, let sha = worktree.shortCommit {
                            Text(verbatim: sha)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(LoffoPalette.secondary.opacity(0.85))
                                .fixedSize()
                        }
                        if let activity = worktree.activity {
                            activityLabel(activity)
                        }
                    }

                    Text(verbatim: worktree.abbreviatedPath)
                        .font(.system(size: 11))
                        .foregroundStyle(LoffoPalette.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    if isHovered && !isUnavailable, let term = ExternalAppLauncher.preferredTerminal() {
                        Button {
                            ExternalAppLauncher.openDirectory(worktree.url, in: term)
                        } label: {
                            Image(systemName: "terminal")
                                .font(.system(size: 10.5))
                                .foregroundStyle(LoffoPalette.secondary)
                                .frame(width: 22, height: 22)
                                .background(
                                    LoffoPalette.elevatedSurface,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(LoffoPalette.border.opacity(0.75), lineWidth: 0.6)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .loffoCursor(.pointingHand)
                        .help(L10n.format("Open in %@", term.kind.displayName))
                        .accessibilityLabel(L10n.format("Open in %@", term.kind.displayName))
                    }

                    trailingIndicator(
                        isCurrent: isCurrent,
                        isOpenElsewhere: isOpenElsewhere,
                        isHovered: isHovered)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                rowBackground(isHighlighted: isHighlighted, isCurrent: isCurrent),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isUnavailable)
        .loffoCursor(.pointingHand)
        .opacity(isUnavailable ? 0.5 : 1.0)
        .onHover { hovering in
            if hovering {
                hoveredID = worktree.id
                selectedIndex = index
            } else if hoveredID == worktree.id {
                hoveredID = nil
            }
        }
        .contextMenu {
            Button(L10n.text("Open in New Window")) {
                onOpenNewWindow(worktree)
            }
            .disabled(isCurrent || isUnavailable)
            Button(L10n.text("Switch in Current Window")) {
                onSwitchInCurrentWindow(worktree)
            }
            .disabled(isCurrent || isUnavailable)
            Divider()
            Button(L10n.text("Copy Path")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(worktree.url.path, forType: .string)
            }
            if !isUnavailable {
                ForEach(ExternalAppLauncher.installedTerminals()) { terminal in
                    Button(L10n.format("Open in %@", terminal.kind.displayName)) {
                        ExternalAppLauncher.openDirectory(worktree.url, in: terminal)
                    }
                }
                Button(L10n.text("Reveal in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([worktree.url])
                }
            }
        }
        .help(worktree.abbreviatedPath)
    }

    @ViewBuilder
    private func statusDot(isCurrent: Bool, isOpenElsewhere: Bool) -> some View {
        if isCurrent {
            Circle()
                .fill(LoffoPalette.accent)
                .frame(width: 7, height: 7)
        } else if isOpenElsewhere {
            Circle()
                .fill(LoffoPalette.added)
                .frame(width: 7, height: 7)
        } else {
            Circle()
                .strokeBorder(LoffoPalette.secondary.opacity(0.45), lineWidth: 1.2)
                .frame(width: 7, height: 7)
        }
    }

    @ViewBuilder
    private func trailingIndicator(
        isCurrent: Bool, isOpenElsewhere: Bool, isHovered: Bool
    ) -> some View {
        if isCurrent {
            Text(L10n.text("Current"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(LoffoPalette.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(LoffoPalette.accent.opacity(0.11), in: Capsule())
        } else if isOpenElsewhere {
            Text(L10n.text("Focus"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(LoffoPalette.added)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(LoffoPalette.added.opacity(0.11), in: Capsule())
        } else if isHovered {
            Image(systemName: "arrow.up.right")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(LoffoPalette.secondary)
                .frame(width: 20, height: 20)
        }
    }

    private func metaBadge(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(LoffoPalette.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(LoffoPalette.toolbarControlFill, in: RoundedRectangle(cornerRadius: 4))
    }

    @ViewBuilder
    private func activityLabel(_ activity: WorktreeActivitySummary) -> some View {
        if activity.isClean {
            Text(L10n.text("Clean"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(LoffoPalette.secondary.opacity(0.75))
                .fixedSize()
        } else {
            let writing = activity.isActivelyWriting()
            let ageSuffix = activity.relativeAgeLabel().map { " · \($0)" } ?? ""
            let label =
                writing
                ? L10n.format("Writing %ld", activity.changedFileCount) + ageSuffix
                : L10n.format("%ld changed", activity.changedFileCount) + ageSuffix
            let tone = writing ? LoffoPalette.warning : LoffoPalette.added
            HStack(spacing: 4) {
                Circle()
                    .fill(tone)
                    .frame(width: 5, height: 5)
                Text(verbatim: label)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .fixedSize()
            }
            .foregroundStyle(tone)
        }
    }

    private func rowBackground(isHighlighted: Bool, isCurrent: Bool) -> Color {
        if isHighlighted { return LoffoPalette.hoverSurface }
        if isCurrent { return LoffoPalette.neutralSelection.opacity(0.75) }
        return .clear
    }

    private var footerLegend: some View {
        HStack(spacing: 10) {
            Text(L10n.text("Click: New / Focus window"))
            Text(verbatim: "·")
            Text(L10n.text("⌥Click: Switch here"))
            Spacer()
        }
        .font(.system(size: 10.5))
        .foregroundStyle(LoffoPalette.secondary.opacity(0.85))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func stepSelection(_ delta: Int) {
        let items = filteredWorktrees
        guard !items.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + items.count) % items.count
    }

    private func activateSelected(switchHere: Bool) {
        let items = filteredWorktrees
        guard items.indices.contains(selectedIndex) else { return }
        trigger(items[selectedIndex], switchHere: switchHere)
    }

    private func trigger(_ worktree: RepositoryWorktree, switchHere: Bool) {
        guard !worktree.isBare && !worktree.isPrunable else { return }
        if worktree.standardizedPath == currentCanonicalPath {
            onDismiss()
            return
        }
        if switchHere {
            onSwitchInCurrentWindow(worktree)
        } else {
            onOpenNewWindow(worktree)
        }
    }
}
