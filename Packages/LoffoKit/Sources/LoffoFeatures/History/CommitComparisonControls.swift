import LoffoDesignSystem
import LoffoDomain
import SwiftUI

struct CommitComparisonMenu: View {
    let commit: FileCommit
    @Binding var base: FileCommit?
    let compare: () -> Void

    var body: some View {
        if let base, base.id != commit.id {
            Button(L10n.text("Compare with selected"), action: compare)
        }
        if base?.id == commit.id {
            Button(L10n.text("Cancel comparison")) { base = nil }
        } else {
            Button(L10n.text("Select for comparison")) { base = commit }
        }
    }
}

struct CommitComparisonBanner: View {
    let base: FileCommit
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.left.arrow.right").foregroundStyle(LoffoPalette.accent)
            Text(verbatim: String(base.id.prefix(8))).monospaced().help(base.id)
            Text(L10n.text("Select a commit to compare")).lineLimit(1)
            Spacer(minLength: 0)
            Button(action: cancel) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Cancel comparison")).help(L10n.text("Cancel comparison"))
        }
        .padding(.horizontal, 12).frame(height: 28)
        .font(LoffoTypography.metadata)
        .background(LoffoPalette.selection)
    }
}
