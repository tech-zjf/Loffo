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

    init(model: WorkspaceModel, commit: FileCommit, close: @escaping () -> Void) {
        self.model = model
        self.commit = commit
        self.close = close
        _parent = State(initialValue: model.inspectedParent ?? commit.parents.first)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: close) { Label(L10n.text("Git Graph"), systemImage: "chevron.backward") }
                Text(commit.subject).font(LoffoTypography.section).lineLimit(1)
                Spacer()
                if commit.parents.count > 1 {
                    LoffoToolbarMenu(
                        L10n.text("Compare with parent"), title: parent.map { String($0.prefix(10)) },
                        icon: "arrow.triangle.branch",
                        items: commit.parents.map { id in
                            ToolbarMenuItem(id, id, icon: "arrow.triangle.branch", selected: id == parent)
                        }
                    ) {
                        parent = $0
                        model.inspectedParent = $0
                    }.fixedSize().help(L10n.text("Compare with parent"))
                }
                Button(action: close) { Image(systemName: "xmark") }
                    .accessibilityLabel(L10n.text("Close commit details"))
            }.buttonStyle(.plain).padding(.horizontal, 12).frame(height: 32)
            Divider()
            if let failure {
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
                                let destination = EditorDestination(
                                    path: change.path, kind: .patch(commit: commit.id, parent: parent))
                                Button {
                                    model.openEditor(
                                        destination, toSide: model.hasSideGroup ? !model.graphOnSide : false)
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
                                    .accessibilityLabel(Text(verbatim: change.path))
                                    .accessibilityIdentifier("commit-file-" + change.path)
                                    .onDrag { model.editorDrag.begin(.file(destination)) }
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

struct ComparisonTabPanel: View {
    let model: WorkspaceModel
    let item: EditorTabs.Item
    var revision: UUID? = nil
    @State private var presentation: CodePresentation?
    @State private var failure: String?

    var body: some View {
        Group {
            if let presentation {
                CodeEditor(
                    presentation: presentation, accessibilityName: item.id.path,
                    syntaxTheme: model.editorThemes.theme, processingAdmission: model.processingAdmission,
                    editorContentIndexCache: model.editorContentIndexCache, readingSession: item.bookmark)
            } else if let failure {
                Text(failure).padding(12)
            } else {
                ProgressView().controlSize(.small).padding(12)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: revision) {
                do {
                    let value: CodePresentation
                    if case .patch(let revision, let parent) = item.id.kind {
                        let commit = FileCommit(id: revision, subject: "", parents: parent.map { [$0] } ?? [])
                        value = try await model.historicalPatch(commit, parent: parent, path: item.id.path)
                    } else {
                        value = try await model.tabComparison(item.id)
                    }
                    try Task.checkCancellation()
                    failure = nil
                    presentation = value
                } catch {
                    if !Task.isCancelled {
                        presentation = nil
                        failure = error.localizedDescription
                    }
                }
            }
    }
}
