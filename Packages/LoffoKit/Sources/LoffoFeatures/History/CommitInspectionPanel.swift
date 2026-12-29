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

    private var comparisonBase: String? {
        guard let parent, !commit.parents.contains(parent) else { return nil }
        return parent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: close) { Label(L10n.text("Git Graph"), systemImage: "chevron.backward") }
                    .loffoCursor(.pointingHand)
                Text(commit.subject).font(LoffoTypography.section).lineLimit(1)
                Spacer()
                if let comparisonBase {
                    Text(verbatim: "\(comparisonBase.prefix(8)) → \(commit.id.prefix(8))")
                        .monospaced().lineLimit(1)
                } else if commit.parents.count > 1 {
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
                    .loffoCursor(.pointingHand)
                    .accessibilityLabel(L10n.text("Close commit details"))
            }.buttonStyle(.plain).padding(.horizontal, 12).frame(height: 32)
            Divider()
            if let failure {
                Text(failure).padding(12)
            } else if let details {
                HStack(alignment: .top, spacing: 0) {
                    LoffoScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            if let comparisonBase { metadata("Compare from", comparisonBase) }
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
                                }.buttonStyle(.plain).loffoCursor(.pointingHand).help(change.path)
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
                    let result = try await model.withCommitInspector { inspector, root in
                        if let comparisonBase {
                            return try await inspector.compareCommits(
                                in: root, from: comparisonBase, to: commit.id)
                        }
                        return try await inspector.inspectCommit(in: root, commit: commit, parent: parent)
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
