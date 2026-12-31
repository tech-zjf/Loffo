import AppKit
import LoffoDesignSystem
import SwiftUI

package struct ToolbarMenuItem: Identifiable, Equatable {
    package let id: String
    let title: String
    let icon: String
    let selected: Bool
    let shortcut: String?
    let sectionBreakBefore: Bool
    let sectionTitle: String?

    package init(
        _ id: String,
        _ title: String,
        icon: String,
        selected: Bool = false,
        shortcut: String? = nil,
        sectionBreakBefore: Bool = false,
        sectionTitle: String? = nil
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.selected = selected
        self.shortcut = shortcut
        self.sectionBreakBefore = sectionBreakBefore
        self.sectionTitle = sectionTitle
    }
}

/// Custom flat dropdown selector replacing native macOS NSPopUpButton pickers in Settings
/// and sidebars so every selector shares Loffo's exact surface, border, and hover language.
package struct LoffoSelectMenu: View {
    package struct Choice: Identifiable, Equatable {
        package let id: String
        package let title: String
        package let icon: String?
        package let trailingBadge: String?

        package init(
            _ id: String, _ title: String, icon: String? = nil, trailingBadge: String? = nil
        ) {
            self.id = id
            self.title = title
            self.icon = icon
            self.trailingBadge = trailingBadge
        }
    }

    let accessibilityName: String
    let selectedID: String
    let choices: [Choice]
    let width: CGFloat?
    let compact: Bool
    let onSelect: (String) -> Void

    @State private var isOpen = false
    @State private var isHovered = false
    @State private var hoveredRow: String?

    package init(
        _ accessibilityName: String,
        selectedID: String,
        choices: [Choice],
        width: CGFloat? = nil,
        compact: Bool = false,
        onSelect: @escaping (String) -> Void
    ) {
        self.accessibilityName = accessibilityName
        self.selectedID = selectedID
        self.choices = choices
        self.width = width
        self.compact = compact
        self.onSelect = onSelect
    }

    private func choiceRowBackground(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected { return LoffoPalette.neutralSelection }
        if isHovered { return LoffoPalette.hoverSurface }
        return .clear
    }

    private var selectedChoice: Choice? {
        choices.first(where: { $0.id == selectedID }) ?? choices.first
    }

    private var popoverWidth: CGFloat {
        let base = width ?? 180
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12.5)]
        var maxW = max(base, 176)
        for choice in choices {
            let titleW = (choice.title as NSString).size(withAttributes: attrs).width
            let badgeW =
                choice.trailingBadge.map {
                    ($0 as NSString).size(withAttributes: attrs).width + 16
                } ?? 0
            maxW = max(maxW, ceil(titleW + badgeW) + 64)
        }
        return min(320, maxW)
    }

    package var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            HStack(spacing: 6) {
                if let icon = selectedChoice?.icon {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: .medium))
                        .foregroundStyle(LoffoPalette.secondary)
                }
                Text(verbatim: selectedChoice?.title ?? "")
                    .font(.system(size: compact ? 11.5 : 12, weight: .medium))
                    .foregroundStyle(LoffoPalette.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let badge = selectedChoice?.trailingBadge, !badge.isEmpty {
                    Text(verbatim: badge)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(LoffoPalette.secondary)
                        .fixedSize()
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(LoffoPalette.secondary)
            }
            .padding(.horizontal, compact ? 9 : 10)
            .frame(height: compact ? 25 : 28)
            .frame(width: width)
            .background(
                isOpen || isHovered ? LoffoPalette.sidebarKeyboardFocus : LoffoPalette.sidebarSurface,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isOpen
                            ? LoffoPalette.accent.opacity(0.65)
                            : LoffoPalette.border.opacity(isHovered ? 1.0 : 0.8),
                        lineWidth: 0.75)
            }
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .loffoCursor(.pointingHand)
        .accessibilityLabel(Text(verbatim: accessibilityName))
        .accessibilityValue(Text(verbatim: selectedChoice?.title ?? ""))
        .loffoPopover(
            isPresented: $isOpen,
            alignment: .leading,
            showsArrow: false,
            spacing: 4,
            accessibilityTitle: accessibilityName,
            cornerRadius: 9
        ) {
            VStack(spacing: 1) {
                ForEach(choices) { choice in
                    let isSelected = choice.id == selectedID
                    let isRowHover = hoveredRow == choice.id
                    Button {
                        isOpen = false
                        onSelect(choice.id)
                    } label: {
                        HStack(spacing: 8) {
                            if let icon = choice.icon {
                                Image(systemName: icon)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(
                                        isSelected ? LoffoPalette.accent : LoffoPalette.secondary
                                    )
                                    .frame(width: 15)
                            }
                            Text(verbatim: choice.title)
                                .font(LoffoTypography.listRow)
                                .foregroundStyle(LoffoPalette.text)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if let badge = choice.trailingBadge, !badge.isEmpty {
                                Text(verbatim: badge)
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(LoffoPalette.secondary)
                                    .fixedSize()
                            }
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(LoffoPalette.accent)
                            }
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 27)
                        .background(
                            choiceRowBackground(isSelected: isSelected, isHovered: isRowHover),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .loffoCursor(.pointingHand)
                    .onHover { inside in
                        if inside {
                            hoveredRow = choice.id
                        } else if hoveredRow == choice.id {
                            hoveredRow = nil
                        }
                    }
                }
            }
            .padding(5)
            .frame(width: popoverWidth)
        }
    }
}

/// Workspace toolbar commands and single-choice lists share the outline/history panel surface.
package struct LoffoToolbarMenu: View {
    let name: String
    let title: String?
    let icon: String?
    let borderless: Bool
    let truncationMode: Text.TruncationMode
    let items: [ToolbarMenuItem]
    let choose: (String) -> Void
    @State private var open = false
    @State private var panelWidth: CGFloat = 148
    @State private var active: String?
    @State private var hovered = false
    @State private var rowUnderPointer: String?
    @State private var prefix = ""
    @State private var lastTypeTime: TimeInterval = 0

    package init(
        _ name: String, title: String? = nil, icon: String? = nil,
        borderless: Bool = false,
        truncationMode: Text.TruncationMode = .tail,
        items: [ToolbarMenuItem], choose: @escaping (String) -> Void
    ) {
        self.name = name
        self.title = title
        self.icon = icon
        self.borderless = borderless
        self.truncationMode = truncationMode
        self.items = items
        self.choose = choose
    }

    private var buttonBackground: Color {
        if open { return LoffoPalette.neutralSelection }
        if hovered { return LoffoPalette.hoverSurface }
        return .clear
    }

    private var buttonForeground: Color {
        if open && title == nil { return LoffoPalette.text }
        if title == nil && !hovered { return LoffoPalette.secondary }
        return LoffoPalette.text
    }

    package var body: some View {
        Button {
            if !open {
                panelWidth = fittedWidth
                active = items.first(where: \.selected)?.id ?? items.first?.id
                rowUnderPointer = nil
                prefix = ""
            }
            open.toggle()
        } label: {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: title == nil ? 12.5 : 11, weight: .medium))
                        .foregroundStyle(title == nil ? buttonForeground : LoffoPalette.secondary)
                        .accessibilityHidden(true)
                }
                if let title {
                    Text(verbatim: title)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(truncationMode)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(LoffoPalette.secondary)
                }
            }
            .foregroundStyle(buttonForeground)
            .padding(.horizontal, title == nil ? 0 : 8)
            .frame(minWidth: title == nil ? 26 : nil, minHeight: 26)
            .background(buttonBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                if title != nil && !borderless {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            LoffoPalette.border.opacity(hovered || open ? 1.0 : 0.75), lineWidth: 0.75)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .loffoCursor(.pointingHand)
        .onChange(of: items) {
            guard open else { return }
            panelWidth = fittedWidth
            if !items.contains(where: { $0.id == active }) {
                active = items.first(where: \.selected)?.id ?? items.first?.id
            }
        }
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(Text(verbatim: title ?? ""))
        .loffoPopover(
            isPresented: $open,
            alignment: title != nil ? .leading : .trailing,
            showsArrow: false,
            spacing: 4,
            accessibilityTitle: name,
            cornerRadius: 9,
            keyDown: handleKey
        ) {
            content
        }
    }

    private var fittedWidth: CGFloat {
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12.5)]
        let shortcutAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11)]
        var width: CGFloat = 188
        for item in items {
            let textWidth = (item.title as NSString).size(withAttributes: titleAttrs).width
            let shortcutWidth =
                item.shortcut.map {
                    ($0 as NSString).size(withAttributes: shortcutAttrs).width + 18
                } ?? 0
            width = max(width, ceil(textWidth + shortcutWidth) + 74)
            if width >= 380 { return 380 }
        }
        return width
    }

    private var contentHeight: CGFloat {
        let dividers = items.dropFirst().filter { $0.sectionBreakBefore || $0.sectionTitle != nil }.count
        let headers = items.filter { $0.sectionTitle != nil }.count
        return min(334, CGFloat(items.count) * 27 + CGFloat(dividers) * 9 + CGFloat(headers) * 22 + 10)
    }

    private var content: some View {
        ScrollViewReader { proxy in
            LoffoScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 && (item.sectionBreakBefore || item.sectionTitle != nil) {
                            Rectangle()
                                .fill(LoffoPalette.border.opacity(0.65))
                                .frame(height: 0.5)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        }
                        if let sectionTitle = item.sectionTitle, !sectionTitle.isEmpty {
                            Text(verbatim: sectionTitle)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(LoffoPalette.secondary.opacity(0.75))
                                .padding(.horizontal, 9)
                                .padding(.top, index == 0 ? 4 : 2)
                                .padding(.bottom, 4)
                        }
                        Button {
                            select(item.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 11.5, weight: .regular))
                                    .frame(width: 15)
                                    .foregroundStyle(
                                        item.selected ? LoffoPalette.accent : LoffoPalette.secondary)
                                Text(verbatim: item.title)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 10)
                                if let shortcut = item.shortcut, !shortcut.isEmpty {
                                    Text(verbatim: shortcut)
                                        .font(.system(size: 11, weight: .regular))
                                        .foregroundStyle(LoffoPalette.secondary.opacity(0.8))
                                        .fixedSize()
                                }
                                if item.selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(LoffoPalette.accent)
                                }
                            }
                            .font(LoffoTypography.listRow)
                            .foregroundStyle(LoffoPalette.text)
                            .padding(.horizontal, 9)
                            .frame(height: 27)
                            .background(rowColor(item), in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).id(item.id)
                        .loffoCursor(.pointingHand)
                        .onHover { inside in
                            if inside {
                                rowUnderPointer = item.id
                            } else if rowUnderPointer == item.id {
                                rowUnderPointer = nil
                            }
                        }
                        .accessibilityLabel(Text(verbatim: item.title))
                        .accessibilityAddTraits(item.selected ? .isSelected : [])
                        .help(item.title)
                    }
                }.padding(5)
            }
            .frame(width: panelWidth, height: contentHeight)
            .onAppear { if let active { proxy.scrollTo(active) } }
            .onChange(of: active) { if let active { proxy.scrollTo(active) } }
        }
    }

    private func rowColor(_ item: ToolbarMenuItem) -> Color {
        if item.selected { return LoffoPalette.neutralSelection }
        if (rowUnderPointer ?? active) == item.id { return LoffoPalette.hoverSurface }
        return .clear
    }

    private func select(_ id: String) {
        open = false
        choose(id)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard !items.isEmpty, event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        else { return false }
        let current = items.firstIndex { $0.id == active } ?? 0
        switch event.keyCode {
        case 125: active = items[min(current + 1, items.count - 1)].id
        case 126: active = items[max(current - 1, 0)].id
        case 115: active = items.first?.id
        case 119: active = items.last?.id
        case 36, 76, 49: select(items[current].id)
        default:
            guard let characters = event.characters, !characters.isEmpty,
                characters.unicodeScalars.allSatisfy({
                    CharacterSet.alphanumerics.contains($0) || "/-._".unicodeScalars.contains($0)
                })
            else { return false }
            if event.timestamp - lastTypeTime > 0.8 { prefix = "" }
            prefix += characters
            lastTypeTime = event.timestamp
            if let match = items.first(where: {
                $0.title.localizedLowercase.hasPrefix(prefix.localizedLowercase)
            }) {
                active = match.id
            }
        }
        rowUnderPointer = nil
        return true
    }
}
