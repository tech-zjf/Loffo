import AppKit
import LoffoDesignSystem
import SwiftUI

package struct ToolbarMenuItem: Identifiable, Equatable {
    package let id: String
    let title: String
    let icon: String
    let selected: Bool

    package init(_ id: String, _ title: String, icon: String, selected: Bool = false) {
        self.id = id
        self.title = title
        self.icon = icon
        self.selected = selected
    }
}

/// Workspace toolbar commands and single-choice lists share the outline/history panel surface.
package struct LoffoToolbarMenu: View {
    let name: String
    let title: String?
    let icon: String?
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
        items: [ToolbarMenuItem], choose: @escaping (String) -> Void
    ) {
        self.name = name
        self.title = title
        self.icon = icon
        self.items = items
        self.choose = choose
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
                if let icon { Image(systemName: icon).accessibilityHidden(true) }
                if let title {
                    Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .medium)).foregroundStyle(LoffoPalette.secondary)
                }
            }
            .font(LoffoTypography.listRow)
            .foregroundStyle(open && title == nil ? LoffoPalette.accent : LoffoPalette.text)
            .padding(.horizontal, title == nil ? 5 : 8).frame(minHeight: 24)
            .background(
                open ? LoffoPalette.selection : (hovered ? LoffoPalette.sidebarKeyboardFocus : .clear),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay {
                if title != nil {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(LoffoPalette.border, lineWidth: 0.75)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .onChange(of: items) {
            guard open else { return }
            panelWidth = fittedWidth
            if !items.contains(where: { $0.id == active }) {
                active = items.first(where: \.selected)?.id ?? items.first?.id
            }
        }
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(Text(verbatim: title ?? ""))
        .loffoPopover(isPresented: $open, accessibilityTitle: name, cornerRadius: 9, keyDown: handleKey) {
            content
        }
    }

    private var fittedWidth: CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]
        var width: CGFloat = 148
        for item in items {
            let textWidth = (item.title as NSString).size(withAttributes: attributes).width
            width = max(width, ceil(textWidth) + 72)
            if width >= 360 { return 360 }
        }
        return width
    }

    private var content: some View {
        ScrollViewReader { proxy in
            LoffoScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        Button {
                            select(item.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.icon).frame(width: 14)
                                    .foregroundStyle(
                                        item.selected ? LoffoPalette.accent : LoffoPalette.secondary)
                                Text(verbatim: item.title).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 2)
                                if item.selected {
                                    Image(systemName: "checkmark").foregroundStyle(LoffoPalette.accent)
                                }
                            }
                            .font(LoffoTypography.listRow).foregroundStyle(LoffoPalette.text)
                            .padding(.horizontal, 8).frame(height: 27)
                            .background(rowColor(item), in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).id(item.id)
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
            .frame(width: panelWidth, height: min(334, CGFloat(items.count) * 27 + 10))
            .onAppear { if let active { proxy.scrollTo(active) } }
            .onChange(of: active) { if let active { proxy.scrollTo(active) } }
        }
    }

    private func rowColor(_ item: ToolbarMenuItem) -> Color {
        if item.selected { return LoffoPalette.selection }
        return (rowUnderPointer ?? active) == item.id ? LoffoPalette.sidebarKeyboardFocus : .clear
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
