import LoffoDesignSystem
import LoffoDomain
import SwiftUI

/// Preserves path identity in ForEach while providing constant-time keyboard neighbors.
struct ChangedFileRows: RandomAccessCollection {
    let files: [ProjectFile]
    var startIndex: Int { files.startIndex }
    var endIndex: Int { files.endIndex }

    subscript(index: Int) -> (index: Int, file: ProjectFile, id: FileTreePathID) {
        let file = files[index]
        return (index, file, FileTreePathID(value: file.path[...]))
    }

    func matchingIndex(_ index: Int?, path: String?) -> Int? {
        guard let index, let path, indices.contains(index), files[index].path.utf8.elementsEqual(path.utf8)
        else { return nil }
        return index
    }
}

enum ChangedFileFocus {
    static func neighborIndex(current: Int, step: Int, count: Int) -> Int? {
        let next = current + step
        return (0..<count).contains(next) ? next : nil
    }
}

struct ChangedFileSidebarRow<ID: Hashable>: View {
    let id: ID
    var accessibilityName: String? = nil
    let path: String
    var rootURL: URL? = nil
    @State private var showsPath = false
    let focus: FocusState<ID?>.Binding
    let moveFocus: (Int) -> Void
    let changeKind: FileChangeKind?
    var triageBadge: String? = nil
    var statusLabel: String? = nil
    var statusDescription: String? = nil
    let isSelected: Bool
    let isReviewed: Bool
    var focusChanged: () -> Void = {}
    let action: () -> Void

    private var accessibilityValue: String {
        let selection = L10n.text(isSelected ? "Selected" : "Not selected")
        let change = L10n.text(changeKind?.accessibilityLabel ?? "Modified")
        let review = isReviewed ? ", " + L10n.text("Reviewed") : ""
        let status = statusDescription.map { ", " + $0 } ?? ""
        return "\(selection), \(change)\(status)\(review)"
    }

    var body: some View {
        Button {
            action()
            focus.wrappedValue = id
            focusChanged()
        } label: {
            ChangedFileRowVisual(
                path: path,
                changeKind: changeKind,
                triageBadge: triageBadge,
                statusLabel: statusLabel,
                statusDescription: statusDescription,
                isSelected: isSelected,
                isReviewed: isReviewed,
                isFocused: focus.wrappedValue == id,
                languageCode: LoffoLocalization.resolvedLanguageCode()
            )
            .equatable()
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .focusable(true)
        .focused(focus, equals: id)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) {
            moveFocus(-1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveFocus(1)
            return .handled
        }
        .onKeyPress(.return) {
            action()
            return .handled
        }
        .onKeyPress("i") {
            showsPath = true
            return .handled
        }
        .onKeyPress(.escape) {
            guard showsPath else { return .ignored }
            showsPath = false
            return .handled
        }
        .contextMenu {
            Button(L10n.text("Show full path")) { showsPath = true }
            Divider()
            ExternalFileActionsMenu(rootURL: rootURL, relativePath: path)
        }
        .onChange(of: showsPath) { _, showing in
            if !showing, focus.wrappedValue == nil { focus.wrappedValue = id }
        }
        .onChange(of: focus.wrappedValue == id) { _, hasFocus in
            if hasFocus {
                focusChanged()
            } else {
                showsPath = false
            }
        }
        .accessibilityAction(named: Text(L10n.text("Show full path"))) { showsPath = true }
        .modifier(PathTooltip(text: path, isPinned: $showsPath))
        .accessibilityLabel(accessibilityName ?? path)
        .accessibilityValue(accessibilityValue)
    }
}

/// Pure value-typed visual leaf for a changed-file row so unrelated workspace state ticks
/// (such as selection transitions or document loading) skip re-rendering unchanged rows
/// while keeping `FocusState` bindings outside the `.equatable()` boundary.
private struct ChangedFileRowVisual: View, Equatable {
    let path: String
    let changeKind: FileChangeKind?
    let triageBadge: String?
    let statusLabel: String?
    let statusDescription: String?
    let isSelected: Bool
    let isReviewed: Bool
    let isFocused: Bool
    let languageCode: String

    var body: some View {
        HStack(spacing: 8) {
            fileIcon
            ChangedFileTitle(path: path).frame(maxWidth: .infinity, alignment: .leading)
            if let triageBadge {
                Text(verbatim: triageBadge)
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(
                        triageBadge == "CFG" ? LoffoPalette.accent : LoffoPalette.secondary.opacity(0.85)
                    )
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        triageBadge == "CFG"
                            ? LoffoPalette.selection : LoffoPalette.toolbarControlFill,
                        in: RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    )
                    .accessibilityHidden(true)
            }
            if isReviewed { reviewMarker }
            if let statusLabel, !statusLabel.isEmpty {
                Text(statusLabel)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LoffoPalette.secondary)
                    .help(statusDescription ?? statusLabel)
                    .accessibilityHidden(true)
            }
            changeMarker
        }
        .padding(.horizontal, 8)
        .frame(height: LoffoMetrics.changesRow)
        .background(selectionBackground, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    private var fileIcon: some View {
        Image(systemName: "doc.text")
            .font(.system(size: 11))
            .foregroundStyle(
                isSelected ? LoffoPalette.text.opacity(0.75) : LoffoPalette.secondary.opacity(0.8))
    }

    private var reviewMarker: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 11))
            .foregroundStyle(LoffoPalette.added)
    }

    private var selectionBackground: Color {
        if isSelected { return LoffoPalette.neutralSelection }
        if isFocused { return LoffoPalette.sidebarKeyboardFocus }
        return .clear
    }

    private var changeMarker: some View {
        let kind = changeKind ?? .modified
        return Text(kind.marker)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(markerColor(for: kind))
            .frame(width: 14, alignment: .center)
            .help(L10n.text(kind.accessibilityLabel))
    }

    private func markerColor(for kind: FileChangeKind) -> Color {
        switch kind {
        case .untracked, .added: LoffoPalette.added
        case .deleted, .conflicted: LoffoPalette.removed
        case .modified, .renamed, .indexDeleted: LoffoPalette.modified
        }
    }
}
