import LoffoDesignSystem
import LoffoDomain
import SwiftUI

/// Bottom-left quick preferences popover anchored to the navigation rail's settings icon.
/// Keeps instant appearance switching, global launchers, and full settings one click away
/// without cluttering the document toolbar.
struct AppQuickMenuPopover: View {
    let appearance: AppearancePreference
    let hasProject: Bool
    let hasGitRepository: Bool
    let onSelectAppearance: (AppearancePreference) -> Void
    let onOpenCommandPalette: () -> Void
    let onOpenQuickOpen: () -> Void
    let onOpenWorktrees: () -> Void
    let onOpenSettings: (WorkspaceSettingsSection) -> Void

    @State private var hoveredID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            appearanceStrip
                .padding(.horizontal, 8)
                .padding(.top, 8)
                .padding(.bottom, 6)

            hairline

            VStack(spacing: 1) {
                menuRow(
                    id: "palette",
                    icon: "command",
                    title: L10n.text("Command Palette…"),
                    shortcut: "⇧⌘P",
                    enabled: true,
                    action: onOpenCommandPalette)
                menuRow(
                    id: "quick-open",
                    icon: "magnifyingglass",
                    title: L10n.text("Quick Open File…"),
                    shortcut: "⌘P",
                    enabled: hasProject,
                    action: onOpenQuickOpen)
                if hasGitRepository {
                    menuRow(
                        id: "worktrees",
                        icon: "arrow.triangle.branch",
                        title: L10n.text("Switch Git Worktree…"),
                        shortcut: "⌃⌘W",
                        enabled: true,
                        action: onOpenWorktrees)
                }
            }
            .padding(6)

            hairline

            VStack(spacing: 1) {
                menuRow(
                    id: "settings",
                    icon: "gearshape",
                    title: L10n.text("Settings…"),
                    shortcut: "⌘,",
                    enabled: true,
                    action: { onOpenSettings(.general) })
                menuRow(
                    id: "shortcuts",
                    icon: "keyboard",
                    title: L10n.text("Keyboard Shortcuts"),
                    shortcut: "⌘/",
                    enabled: true,
                    action: { onOpenSettings(.shortcuts) })
            }
            .padding(6)
        }
        .frame(width: 244)
    }

    private var appearanceStrip: some View {
        LoffoSegmentedControl(
            selection: Binding(
                get: { appearance },
                set: { onSelectAppearance($0) }),
            options: [
                .init(.system, title: L10n.text("System"), icon: "circle.lefthalf.filled"),
                .init(.light, title: L10n.text("Light"), icon: "sun.max"),
                .init(.dark, title: L10n.text("Dark"), icon: "moon"),
            ])
    }

    private var hairline: some View {
        Rectangle()
            .fill(LoffoPalette.border.opacity(0.6))
            .frame(height: 0.5)
            .padding(.horizontal, 10)
    }

    private func menuRow(
        id: String,
        icon: String,
        title: String,
        shortcut: String?,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let hovered = hoveredID == id && enabled
        return Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(enabled ? LoffoPalette.secondary : LoffoPalette.secondary.opacity(0.4))
                    .frame(width: 15)
                Text(title)
                    .font(LoffoTypography.listRow)
                    .foregroundStyle(enabled ? LoffoPalette.text : LoffoPalette.secondary.opacity(0.5))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let shortcut {
                    Text(verbatim: shortcut)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(LoffoPalette.secondary.opacity(enabled ? 0.8 : 0.4))
                        .fixedSize()
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 29)
            .background(
                hovered ? LoffoPalette.sidebarKeyboardFocus : .clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .loffoCursor(.pointingHand)
        .onHover { inside in
            if inside {
                hoveredID = id
            } else if hoveredID == id {
                hoveredID = nil
            }
        }
    }
}
