import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

/// A window owns reading positions for its selected comparison while a fresh Git snapshot loads.
struct StagingComparisonSurface: View {
    @ObservedObject var model: WorkspaceModel
    let split: Bool
    let theme: EditorSyntaxTheme
    @State private var unified = EditorReadingSession()
    @State private var before = EditorReadingSession()
    @State private var after = EditorReadingSession()

    var body: some View {
        let session = model.staging
        if let error = session.error ?? session.splitError {
            ContentUnavailableView {
                Label(L10n.text("Comparison unavailable"), systemImage: "exclamationmark.circle")
            } description: {
                Text(error)
            } actions: {
                LoffoActionButton(L10n.text("Reload Changes"), tone: .secondary) {
                    model.refreshFiles(immediate: true)
                }
            }
        } else if let presentation = session.presentation,
            let row = session.selection.flatMap({ session.rows.byID[$0] })
        {
            if presentation.diff?.isCoarse == true { CoarseDiffNotice() }
            if split {
                if presentation.sideBySide != nil {
                    let titles = model.sideBySideColumnTitles
                    SideBySideDiffView(
                        presentation: presentation, navigation: session.navigation,
                        hunkCursor: session.cursor, accessibilityName: row.accessibilityName,
                        syntaxTheme: theme,
                        processingAdmission: model.processingAdmission,
                        editorContentIndexCache: model.editorContentIndexCache,
                        beforeTitle: titles.before,
                        afterTitle: titles.after,
                        beforeReading: before, afterReading: after)
                } else {
                    ProgressView(L10n.text("Preparing side-by-side diff…"))
                }
            } else {
                CodeEditor(
                    presentation: presentation, navigation: session.navigation,
                    accessibilityName: row.accessibilityName,
                    syntaxTheme: theme, processingAdmission: model.processingAdmission,
                    editorContentIndexCache: model.editorContentIndexCache, readingSession: unified)
            }
        } else if session.loading {
            ProgressView(L10n.text("Updating"))
        } else {
            ContentUnavailableView(
                session.preferredGroup == .staged
                    ? L10n.text("No staged changes") : L10n.text("No working tree changes"),
                systemImage: "tray")
        }
    }
}

struct CoarseDiffNotice: View {
    var body: some View {
        Label(
            L10n.text("Large change shown as a block. Exact line matching is unavailable."),
            systemImage: "exclamationmark.triangle"
        )
        .font(LoffoTypography.metadata)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8).background(LoffoPalette.selection)
    }
}
