import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import LoffoProcessing
import SwiftUI

struct SideBySideDiffView: View {
    let presentation: CodePresentation
    let navigation: CodeNavigation?
    let hunkCursor: Int
    let accessibilityName: String
    let syntaxTheme: EditorSyntaxTheme
    let processingAdmission: WorkAdmission
    let editorContentIndexCache: EditorContentIndexCache
    var beforeTitle: String? = nil
    var afterTitle: String? = nil

    var onColumnDisplay: (@MainActor (CodeDiffSide, UUID, UUID?) -> Void)?
    var beforeReading: EditorReadingSession? = nil
    var afterReading: EditorReadingSession? = nil

    @State private var viewport = LinkedEditorViewport()

    private var comparison: DiffResult? { presentation.diff }
    private var projection: SideBySideProjection? { presentation.sideBySide }

    private func column(_ value: SideBySideColumn) -> CodePresentation {
        CodePresentation(
            column: value, diff: comparison,
            hunkStarts: projection?.hunkStarts ?? [],
            estimatedCacheBytes: presentation.estimatedCacheBytes / 2
                + (projection?.estimatedAdditionalCacheBytes ?? 0) / 2,
            id: presentation.id)
    }

    private var splitNavigation: CodeNavigation? {
        guard let navigation, let projection,
            let row = navigation.resolvedSideBySideRow(in: projection)
        else { return nil }
        return CodeNavigation(line: row, id: navigation.id)
    }

    var body: some View {
        Group {
            if let projection {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        heading(beforeTitle ?? L10n.text("Before"))
                        Rectangle().fill(LoffoPalette.border.opacity(0.85)).frame(width: 0.75)
                        heading(afterTitle ?? L10n.text("After"))
                    }
                    .frame(height: 26)
                    .background(LoffoPalette.sidebarSurface.opacity(0.7))
                    HStack(spacing: 0) {
                        CodeEditor(
                            presentation: column(projection.before),
                            navigation: splitNavigation,
                            accessibilityName: L10n.format("Before %@", accessibilityName),
                            syntaxTheme: syntaxTheme, diffSide: .before, viewportLink: viewport,
                            processingAdmission: processingAdmission,
                            editorContentIndexCache: editorContentIndexCache, readingSession: beforeReading,
                            onDisplayChange: displayCallback(for: .before)
                        )
                        .environment(\.loffoScrollTrackInsets, EdgeInsets())
                        Rectangle().fill(LoffoPalette.border.opacity(0.85)).frame(width: 0.75)
                        CodeEditor(
                            presentation: column(projection.after),
                            navigation: splitNavigation,
                            accessibilityName: L10n.format("After %@", accessibilityName),
                            syntaxTheme: syntaxTheme, diffSide: .after, viewportLink: viewport,
                            processingAdmission: processingAdmission,
                            editorContentIndexCache: editorContentIndexCache, readingSession: afterReading,
                            onDisplayChange: displayCallback(for: .after)
                        )
                        .transformEnvironment(\.loffoScrollTrackInsets) { $0.top = 0 }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ContentUnavailableView(
                    L10n.text("Side-by-side view unavailable"), systemImage: "rectangle.split.2x1",
                    description: Text(
                        L10n.text("The comparison could not be aligned within its work budget."))
                )
            }
        }
        .background(LoffoPalette.comparisonSurface)
    }

    private func displayCallback(for side: CodeDiffSide) -> (@MainActor (UUID, UUID?) -> Void)? {
        guard let onColumnDisplay else { return nil }
        return { owner, id in onColumnDisplay(side, owner, id) }
    }

    private func heading(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(LoffoPalette.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .overlay(alignment: .bottom) { LoffoPalette.border.opacity(0.85).frame(height: 0.5) }
    }
}
