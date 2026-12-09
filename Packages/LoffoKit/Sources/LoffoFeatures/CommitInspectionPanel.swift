import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct CommitInspectionPanel: View {
    let model: WorkspaceModel
    let commit: FileCommit
    let close: () -> Void
    @State private var parent: String?
    @State private var details: CommitInspection?
    @State private var failure: String?
    @State private var file: CommitFileChange?

    init(model: WorkspaceModel, commit: FileCommit, close: @escaping () -> Void) {
        self.model = model
        self.commit = commit
        self.close = close
        _parent = State(initialValue: commit.parents.first)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if file != nil {
                    Button {
                        file = nil
                    } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .accessibilityLabel(L10n.text("Back to commit details"))
                }
                Text(file?.path ?? commit.subject).font(LoffoTypography.section).lineLimit(1)
                Spacer()
                if commit.parents.count > 1 {
                    LoffoToolbarMenu(
                        L10n.text("Compare with parent"), title: parent.map { String($0.prefix(10)) },
                        icon: "arrow.triangle.branch",
                        items: commit.parents.map { id in
                            ToolbarMenuItem(id, id, icon: "arrow.triangle.branch", selected: id == parent)
                        }
                    ) { parent = $0 }.fixedSize().help(L10n.text("Compare with parent"))
                }
                Button(action: close) { Image(systemName: "xmark") }
                    .accessibilityLabel(L10n.text("Close commit details"))
            }.buttonStyle(.plain).padding(.horizontal, 12).frame(height: 32)
            Divider()
            if let file {
                CommitPatchPanel(model: model, commit: commit, parent: parent, file: file)
                    .id(file.id)
            } else if let failure {
                Text(failure).padding(12)
            } else if let details {
                HStack(alignment: .top, spacing: 0) {
                    LoffoScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            metadata("Commit", commit.id)
                            ForEach(commit.parents, id: \.self) { metadata("Parent", $0) }
                            metadata("Author", details.author)
                            metadata("Committer", details.committer)
                            if let date = commit.committedAt {
                                metadata("Date", date.formatted(date: .complete, time: .standard))
                            }
                            Text(verbatim: details.message).padding(.top, 6)
                        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                    Divider()
                    LoffoScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if details.files.isEmpty {
                                Text(L10n.text("No files changed")).padding(10)
                            }
                            ForEach(details.files) { change in
                                Button {
                                    file = change
                                } label: {
                                    HStack {
                                        Image(systemName: "doc")
                                        Text(verbatim: change.path).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        if let added = change.added, let removed = change.removed {
                                            Text("+\(added)").foregroundStyle(LoffoPalette.added)
                                            Text("−\(removed)").foregroundStyle(LoffoPalette.removed)
                                        } else {
                                            Text(L10n.text("Binary"))
                                        }
                                    }.padding(.horizontal, 10).frame(height: 25).contentShape(Rectangle())
                                }.buttonStyle(.plain).help(change.path)
                            }
                        }
                    }
                }
            } else {
                ProgressView().controlSize(.small).padding(12)
            }
            Spacer(minLength: 0)
        }.font(LoffoTypography.metadata)
            .task(id: parent) {
                file = nil
                details = nil
                failure = nil
                do {
                    let result = try await model.withCommitInspector {
                        try await $0.inspectCommit(in: $1, commit: commit, parent: parent)
                    }
                    try Task.checkCancellation()
                    details = result
                } catch {
                    if !Task.isCancelled { failure = error.localizedDescription }
                }
            }
    }

    private func metadata(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(L10n.text(title)).foregroundStyle(LoffoPalette.secondary)
            Text(verbatim: value)
        }
    }
}

private struct CommitPatchPanel: View {
    let model: WorkspaceModel
    let commit: FileCommit
    let parent: String?
    let file: CommitFileChange
    @State private var presentation: CodePresentation?
    @State private var failure: String?

    var body: some View {
        Group {
            if let presentation {
                CodeEditor(
                    presentation: presentation, accessibilityName: file.path,
                    processingAdmission: model.processingAdmission,
                    editorContentIndexCache: model.editorContentIndexCache)
            } else if let failure {
                Text(failure).padding(12)
            } else {
                ProgressView().controlSize(.small).padding(12)
            }
        }.task {
            do {
                let value = try await model.historicalPatch(commit, parent: parent, path: file.path)
                try Task.checkCancellation()
                presentation = value
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
