import LoffoDesignSystem
import LoffoDomain
import SwiftUI

struct ChangedFileSidebarRow: View {
    let path: String
    let parent: String?
    let changeKind: FileChangeKind?
    let isSelected: Bool
    let isReviewed: Bool
    let action: () -> Void

    private var accessibilityValue: String {
        let selection = L10n.text(isSelected ? "Selected" : "Not selected")
        let change = L10n.text(changeKind?.accessibilityLabel ?? "Modified")
        let review = isReviewed ? ", " + L10n.text("Reviewed") : ""
        return "\(selection), \(change)\(review)"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "doc").font(.system(size: 11))
                ChangedFileTitle(path: path, parent: parent)
                if isReviewed {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(LoffoPalette.secondary)
                }
                Spacer(minLength: 4)
                changeMarker
            }
            .padding(.horizontal, 8)
            .frame(height: LoffoMetrics.changesRow)
            .background(
                isSelected ? LoffoPalette.selection : .clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(DelayedPathTooltip(text: path))
        .accessibilityLabel(path)
        .accessibilityValue(accessibilityValue)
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
