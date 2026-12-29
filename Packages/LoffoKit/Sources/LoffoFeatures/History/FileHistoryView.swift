import AppKit
import LoffoDesignSystem
import LoffoDomain
import SwiftUI

struct CommitSummary: View {
    let commits: [FileCommit]
    let error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("Last commit")).font(.system(size: 13, weight: .medium))
            if let first = commits.first {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(LoffoPalette.accent)
                    Text(first.subject).help(first.subject).font(.system(size: 12)).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(first.id, forType: .string)
                    } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: String(first.id.prefix(10))).font(
                                .system(size: 10, design: .monospaced))
                            Image(systemName: "square.on.square").font(.system(size: 8))
                        }.padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.black.opacity(0.025), in: RoundedRectangle(cornerRadius: 4))
                    }.buttonStyle(.plain).loffoCursor(.pointingHand).help(L10n.text("Copy commit ID"))
                        .accessibilityLabel(L10n.text("Copy commit ID"))
                    if let date = first.committedAt {
                        Text("·")
                        CommitTime(date: date)
                    }
                }.font(.system(size: 10)).foregroundStyle(LoffoPalette.secondary).padding(.leading, 24)
            } else {
                Text(error ?? L10n.text("No local history")).foregroundStyle(LoffoPalette.secondary)
            }
        }
    }
}

extension FileCommit {
    /// Both endpoints must belong to the displayed file history, including its raw Git spelling.
    func canCompare(with base: FileCommit, in history: [FileCommit]) -> Bool {
        guard id != base.id, let path = repositoryPath,
            base.repositoryPath?.utf8.elementsEqual(path.utf8) == true
        else { return false }
        func includes(_ revision: String) -> Bool {
            history.contains { $0.id == revision && $0.repositoryPath?.utf8.elementsEqual(path.utf8) == true }
        }
        return includes(base.id) && includes(id)
    }

    /// Blame can follow a rename to an older path outside the opened subfolder.
    func patchDestination(parent: String?, fallbackPath: String?) -> EditorDestination? {
        guard let path = repositoryPath ?? fallbackPath else { return nil }
        return EditorDestination(path: path, kind: .patch(commit: id, parent: parent))
    }
}

private struct HistoryCommitMenu: View {
    let commit: FileCommit
    let open: (FileCommit, String?) -> Void

    var body: some View {
        Button(L10n.text("Copy commit ID")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(commit.id, forType: .string)
        }
        if commit.parents.count > 1 {
            ForEach(commit.parents, id: \.self) { parent in
                Button {
                    open(commit, parent)
                } label: {
                    Text(L10n.text("Compare with parent") + " " + parent.prefix(10))
                }
            }
        }
    }
}

struct FileHistoryList: View {
    @State private var comparisonBase: FileCommit?
    let commits: [FileCommit]
    let error: String?
    let open: (FileCommit, String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Label(L10n.text("File history"), systemImage: "clock")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                if commits.count == 30 {
                    Text(L10n.text("Latest 30 commits")).foregroundStyle(LoffoPalette.secondary)
                }
            }
            if let base = comparisonBase {
                CommitComparisonBanner(base: base) { comparisonBase = nil }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(commits.enumerated()), id: \.element.id) { index, commit in
                    Button {
                        inspect(commit)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(spacing: 0) {
                                Circle().fill(
                                    index == 0 ? LoffoPalette.accent : LoffoPalette.secondary.opacity(0.45)
                                )
                                .frame(width: index == 0 ? 9 : 5, height: index == 0 ? 9 : 5)
                                .frame(width: 12, height: 12)
                                Rectangle().fill(LoffoPalette.border.opacity(0.8)).frame(width: 0.5)
                                    .opacity(index < commits.count - 1 ? 1 : 0)
                            }.frame(width: 12)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: "\(commit.id.prefix(8)) — \(commit.subject)").help(
                                    commit.subject
                                ).font(
                                    .system(size: 11)
                                ).lineLimit(3)
                                HStack {
                                    if !commit.author.isEmpty { Text(verbatim: commit.author).lineLimit(1) }
                                    if let date = commit.committedAt { CommitTime(date: date) }
                                }.font(LoffoTypography.metadata).foregroundStyle(LoffoPalette.secondary)
                            }.padding(.bottom, index < commits.count - 1 ? 12 : 0)
                        }.fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .loffoCursor(.pointingHand)
                    .accessibilityIdentifier("file-history-" + commit.id)
                    .help(commit.id)
                    .contextMenu {
                        if commits.count > 1 {
                            CommitComparisonMenu(commit: commit, base: $comparisonBase) { inspect(commit) }
                            Divider()
                        }
                        HistoryCommitMenu(commit: commit, open: open)
                    }
                }
                if commits.isEmpty {
                    Text(error ?? L10n.text("No local history")).font(.system(size: 11))
                        .foregroundStyle(LoffoPalette.secondary)
                }
            }
        }
    }

    private func inspect(_ target: FileCommit) {
        defer { comparisonBase = nil }
        if let base = comparisonBase, !target.canCompare(with: base, in: commits) { return }
        open(target, comparisonBase?.id ?? target.parents.first)
    }
}

private struct CommitTime: View {
    let date: Date
    var body: some View {
        Text(
            date,
            format: .relative(presentation: .numeric, unitsStyle: .abbreviated).locale(
                Locale(identifier: "en"))
        )
        .font(.system(size: 10)).foregroundStyle(LoffoPalette.secondary)
        .help(date.formatted(date: .abbreviated, time: .standard))
        .environment(\.locale, Locale(identifier: "en"))
    }
}

struct LineHistorySelection: Hashable {
    let target: EditorDestination
    let version: UUID
    let line: Int
    // HEAD or the shallow boundary may change without the displayed text changing.
    let historyRequest: UUID
}

/// Blame is local and opt-in. A new selection, content version or dismissal cancels the work.
struct SelectedLineHistory: View {
    let line: Int
    let open: (FileCommit, String?) -> Void
    let read: @MainActor () async throws -> FileCommit?
    @State private var requested = false
    @State private var result: FileCommit?
    @State private var status: String?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                requested = true
            } label: {
                Label(L10n.format("Last change to line %ld", line), systemImage: "person.text.rectangle")
            }.buttonStyle(.plain).disabled(requested).loffoCursor(.pointingHand)
            if let result {
                Text(verbatim: result.subject).lineLimit(3).help(result.subject)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(result.id, forType: .string)
                } label: {
                    Text(verbatim: String(result.id.prefix(10)) + " · " + result.author)
                }.buttonStyle(.plain).loffoCursor(.pointingHand).help(L10n.text("Copy commit ID"))
                Button {
                    open(result, result.parents.first)
                } label: {
                    Label(L10n.text("Open commit patch"), systemImage: "doc.text.magnifyingglass")
                }
                .buttonStyle(.plain).foregroundStyle(LoffoPalette.accent).loffoCursor(.pointingHand)
                .accessibilityIdentifier("line-history-patch-" + result.id)
                .contextMenu { HistoryCommitMenu(commit: result, open: open) }
            } else if let status {
                Text(verbatim: status).foregroundStyle(LoffoPalette.secondary)
            } else if requested && !loaded {
                ProgressView().controlSize(.small)
            }
        }.font(LoffoTypography.control)
            .task(id: requested) {
                guard requested else { return }
                status = nil
                do {
                    let value = try await read()
                    try Task.checkCancellation()
                    result = value
                    loaded = true
                    if value == nil { status = L10n.text("Uncommitted line") }
                } catch {
                    guard !Task.isCancelled else { return }
                    status = error.localizedDescription
                    requested = false
                }
            }
    }
}
