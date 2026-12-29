import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct CommandPaletteItem: Identifiable {
    let id: String
    let title: String
    let keywords: String
    let icon: String
    let shortcut: String?
    let isEnabled: Bool
    let action: @MainActor () -> Void

    func matches(_ rawQuery: String) -> Int? {
        let needle = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return 100 }
        let titleLower = title.lowercased()
        let keyLower = keywords.lowercased()

        if titleLower == needle { return 1_000 }
        if titleLower.hasPrefix(needle) { return 800 - min(200, titleLower.count) }
        if let range = titleLower.range(of: needle) {
            let offset = titleLower.distance(from: titleLower.startIndex, to: range.lowerBound)
            return 600 - min(200, offset * 4)
        }
        if keyLower.contains(needle) {
            return 350
        }
        let tokens = needle.split(whereSeparator: \.isWhitespace)
        if tokens.count > 1,
            tokens.allSatisfy({ titleLower.contains($0) || keyLower.contains($0) })
        {
            return 300
        }
        if Self.isSubsequence(needle, of: titleLower) {
            return 180
        }
        return nil
    }

    private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        var hIdx = haystack.startIndex
        for ch in needle {
            guard let found = haystack[hIdx...].firstIndex(of: ch) else { return false }
            hIdx = haystack.index(after: found)
        }
        return true
    }
}

/// Native Command Palette (`⇧⌘P` or `>` inside Quick Open) sharing Quick Open's visual geometry.
struct CommandPalettePanel: View {
    private static let rowHeight: CGFloat = 30
    private static let rowSpacing: CGFloat = 2

    let items: [CommandPaletteItem]
    var initialQuery: String = ""
    let onSwitchToQuickOpen: (() -> Void)?
    let onDismiss: () -> Void

    @State private var input = ""
    @State private var selectedIndex = 0
    @State private var hoveredID: String?
    @State private var scrollView: NSScrollView?
    @FocusState private var focused: Bool

    private var strippedQuery: String {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix(">") {
            return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }

    private var filteredItems: [CommandPaletteItem] {
        let q = strippedQuery
        let available = items.filter(\.isEnabled)
        guard !q.isEmpty else { return available }
        return
            available
            .compactMap { item -> (CommandPaletteItem, Int)? in
                guard let score = item.matches(q) else { return nil }
                return (item, score)
            }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.title < rhs.0.title
            }
            .map(\.0)
    }

    var body: some View {
        LoffoModalCard(width: 560, onDismiss: onDismiss) {
            VStack(spacing: 0) {
                searchField.padding(10)
                LoffoPalette.border.frame(height: 0.5)
                resultsList
                LoffoPalette.border.frame(height: 0.5)
                footerHelp
            }
        }
        .onChange(of: input) { previous, next in
            if let onSwitchToQuickOpen,
                previous.trimmingCharacters(in: .whitespaces) == ">",
                next.trimmingCharacters(in: .whitespaces).isEmpty
            {
                onSwitchToQuickOpen()
                return
            }
            selectedIndex = 0
            hoveredID = nil
        }
        .onChange(of: filteredItems.count) {
            selectedIndex = min(selectedIndex, max(0, filteredItems.count - 1))
        }
        .task {
            if onSwitchToQuickOpen != nil {
                input = initialQuery.isEmpty ? "> " : "> \(initialQuery)"
            } else {
                input = initialQuery
            }
            await Task.yield()
            focused = true
        }
        .accessibilityLabel(L10n.text("Command Palette"))
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "command")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LoffoPalette.accent)
            TextField(L10n.text("Type a command…"), text: $input)
                .font(LoffoTypography.body)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(runSelected)
                .onKeyPress(.downArrow) {
                    stepSelection(1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    stepSelection(-1)
                    return .handled
                }
                .accessibilityLabel(L10n.text("Type a command…"))
            LoffoKeycapBadge("Esc")
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(LoffoPalette.canvas, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(LoffoPalette.border, lineWidth: 1)
        }
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            LoffoScrollView(onScrollView: { scrollView = $0 }) {
                LazyVStack(spacing: Self.rowSpacing) {
                    if filteredItems.isEmpty {
                        Text(L10n.text("No matching commands"))
                            .font(LoffoTypography.metadata)
                            .foregroundStyle(LoffoPalette.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 14)
                    } else {
                        ForEach(Array(filteredItems.enumerated()), id: \.element.id) { idx, item in
                            commandRow(item, index: idx)
                                .id(item.id)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 332)
            .onChange(of: selectedIndex) { _, idx in
                keepRowVisible(at: idx, in: proxy)
            }
        }
    }

    private func keepRowVisible(at index: Int, in proxy: ScrollViewProxy) {
        guard filteredItems.indices.contains(index) else { return }
        let id = filteredItems[index].id
        guard let scrollView else {
            proxy.scrollTo(id)
            return
        }
        let stride = Self.rowHeight + Self.rowSpacing
        let rowTop = 6 + CGFloat(index) * stride
        let bounds = scrollView.contentView.bounds
        guard
            let boundary = FileTreeNode.scrollBoundary(
                rowTop: rowTop,
                rowHeight: Self.rowHeight,
                visibleTop: bounds.minY,
                visibleHeight: bounds.height)
        else { return }
        switch boundary {
        case .top: proxy.scrollTo(id, anchor: .top)
        case .bottom: proxy.scrollTo(id, anchor: .bottom)
        }
    }

    private func rowBackground(selected: Bool, hovered: Bool) -> Color {
        if selected { return LoffoPalette.neutralSelection }
        if hovered { return LoffoPalette.hoverSurface }
        return .clear
    }

    private func commandRow(_ item: CommandPaletteItem, index: Int) -> some View {
        let selected = index == selectedIndex
        let hovered = hoveredID == item.id
        return Button {
            execute(item)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(selected ? LoffoPalette.accent : LoffoPalette.secondary)
                    .frame(width: 18)
                Text(verbatim: item.title)
                    .font(LoffoTypography.listRow)
                    .foregroundStyle(LoffoPalette.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let shortcut = item.shortcut, !shortcut.isEmpty {
                    LoffoKeycapBadge(shortcut)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.rowHeight)
            .background(
                rowBackground(selected: selected, hovered: hovered),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .onHover { isHovering in
            if isHovering {
                hoveredID = item.id
            } else if hoveredID == item.id {
                hoveredID = nil
            }
        }
    }

    private var footerHelp: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                LoffoKeycapBadge("↑↓")
                Text(L10n.text("Select"))
            }
            HStack(spacing: 4) {
                LoffoKeycapBadge("↩")
                Text(L10n.text("Run"))
            }
            Spacer()
            if onSwitchToQuickOpen != nil {
                Text(L10n.text("Backspace > for files"))
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(LoffoPalette.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private func stepSelection(_ delta: Int) {
        let list = filteredItems
        guard !list.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + list.count) % list.count
    }

    private func runSelected() {
        let list = filteredItems
        guard list.indices.contains(selectedIndex) else { return }
        execute(list[selectedIndex])
    }

    private func execute(_ item: CommandPaletteItem) {
        onDismiss()
        item.action()
    }
}
