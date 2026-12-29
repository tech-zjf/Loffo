import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI
import UniformTypeIdentifiers

extension WorkspaceView {
    func folderRecovery(error: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(LoffoPalette.secondary)
            Text(L10n.text("Folder unavailable"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(LoffoPalette.text)
            Text(error)
                .font(LoffoTypography.body)
                .foregroundStyle(LoffoPalette.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                LoffoActionButton(L10n.text("Try Again"), tone: .secondary) { model.reload() }
                LoffoActionButton(L10n.text("Open Folder…"), tone: .primary, action: chooseFolder)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var displayedRecentEntries: [RecentProjectEntry] {
        guard let store = model.recentProjects else {
            return followsAppAppearance ? recentProjectsStore.entries : []
        }
        return store.entries
    }

    var welcome: some View {
        VStack(spacing: 22) {
            VStack(spacing: 12) {
                Text(L10n.text("A clear view of your code."))
                    .font(LoffoTypography.welcomeTitle)
                Text(
                    L10n.text(
                        "Open or drop a local project folder to read files and review live Git changes.")
                )
                .font(LoffoTypography.body)
                .foregroundStyle(LoffoPalette.secondary)
                .multilineTextAlignment(.center)
                LoffoActionButton(L10n.text("Open Folder…"), tone: .primary, action: chooseFolder)
                    .padding(.top, 4)
                Text(L10n.text("Local. Read only. No account required."))
                    .font(LoffoTypography.metadata)
                    .foregroundStyle(LoffoPalette.secondary.opacity(0.85))
            }

            if !displayedRecentEntries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.text("Recent Projects"))
                            .font(LoffoTypography.section)
                            .foregroundStyle(LoffoPalette.secondary)
                        Spacer()
                        Button(L10n.text("Clear")) {
                            (model.recentProjects ?? recentProjectsStore).clear()
                        }
                        .buttonStyle(.plain)
                        .font(LoffoTypography.metadata)
                        .foregroundStyle(LoffoPalette.secondary)
                        .loffoCursor(.pointingHand)
                    }
                    .padding(.horizontal, 4)

                    LoffoScrollView {
                        VStack(spacing: 4) {
                            ForEach(displayedRecentEntries.prefix(8)) { entry in
                                recentProjectRow(entry)
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
                .frame(width: 440)
                .padding(.top, 4)
            }

            welcomeShortcutGuide
                .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if isWelcomeDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(LoffoPalette.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .padding(18)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isWelcomeDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
    }

    private var welcomeShortcutGuide: some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 9) {
            GridRow {
                welcomeShortcutItem(keys: "⌘P", label: L10n.text("Quick Open (path:line)"))
                welcomeShortcutItem(keys: "⇧⌘P", label: L10n.text("Command Palette"))
            }
            GridRow {
                welcomeShortcutItem(keys: "⌃⌘W", label: L10n.text("Switch Git Worktree"))
                welcomeShortcutItem(keys: "⌥⌘K", label: L10n.text("Pin AI Checkpoint"))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .background(
            LoffoPalette.sidebarSurface,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(LoffoPalette.border.opacity(0.7), lineWidth: 0.65)
        }
    }

    private func welcomeShortcutItem(keys: String, label: String) -> some View {
        HStack(spacing: 7) {
            LoffoKeycapBadge(keys)
            Text(label)
                .font(LoffoTypography.metadata)
                .foregroundStyle(LoffoPalette.secondary)
                .lineLimit(1)
        }
    }

    private func recentProjectRow(_ entry: RecentProjectEntry) -> some View {
        let hovered = hoveredRecentPath == entry.standardizedPath
        return HStack(spacing: 10) {
            Button {
                if NSEvent.modifierFlags.contains(.option) {
                    windowTracker.openOrFocus(
                        PendingWindowRequest(projectURL: entry.url), preferNewWindow: true)
                } else {
                    openProjectURL(entry.url)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(hovered ? LoffoPalette.accent : LoffoPalette.secondary)
                        .frame(width: 20)
                    Text(verbatim: entry.displayName)
                        .font(LoffoTypography.listEmphasis)
                        .foregroundStyle(LoffoPalette.text)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(verbatim: entry.abbreviatedPath)
                        .font(LoffoTypography.metadata)
                        .foregroundStyle(LoffoPalette.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .loffoCursor(.pointingHand)

            if hovered {
                Button {
                    (model.recentProjects ?? recentProjectsStore).remove(entry.standardizedPath)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(LoffoPalette.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .loffoCursor(.pointingHand)
                .help(L10n.text("Remove from Recent Projects"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            hovered ? LoffoPalette.neutralSelection : LoffoPalette.sidebarSurface,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(LoffoPalette.border.opacity(hovered ? 0.9 : 0.6), lineWidth: 0.65)
        }
        .onHover { isHovering in
            if isHovering {
                hoveredRecentPath = entry.standardizedPath
            } else if hoveredRecentPath == entry.standardizedPath {
                hoveredRecentPath = nil
            }
        }
        .help(entry.abbreviatedPath)
    }

    func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        guard
            let provider = providers.first(where: {
                $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            })
        else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let direct = item as? URL {
                url = direct
            } else {
                url = nil
            }
            guard let url, let target = CLIInvocationParser.parseURL(url) else { return }
            Task { @MainActor in
                await self.model.open(target.projectURL)
                if target.openInDiff { self.model.setDiff(true) }
                if let file = target.relativeFile {
                    let nav = target.line.flatMap { $0 >= 1 ? CodeNavigation.sourceLine($0) : nil }
                    self.model.select(file, initialNavigation: nav)
                }
            }
        }
        return true
    }
}
