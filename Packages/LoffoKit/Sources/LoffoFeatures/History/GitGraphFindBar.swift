import LoffoDesignSystem
import LoffoDomain
import LoffoProcessing
import SwiftUI

/// Search the already admitted graph in its display order. Matching never changes ancestry,
/// requests another page or starts an unbounded Git search.
struct GitGraphMatches: Sendable {
    private(set) var ids: [String] = []

    init(
        query: String, commits: [FileCommit], references: [RepositoryReference], head: String?
    ) throws {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        var matchingTips = Set<String>()
        if let head, "HEAD".localizedStandardContains(term) { matchingTips.insert(head) }
        for ref in references {
            try Task.checkCancellation()
            if ref.shortName.localizedStandardContains(term) { matchingTips.insert(ref.targetCommit) }
        }
        for commit in commits {
            try Task.checkCancellation()
            if matchingTips.contains(commit.id) || commit.id.localizedStandardContains(term)
                || commit.subject.localizedStandardContains(term)
                || commit.author.localizedStandardContains(term)
            {
                ids.append(commit.id)
            }
        }
    }

    func move(from id: String?, backwards: Bool) -> String? {
        guard let id, let current = ids.firstIndex(of: id) else {
            return backwards ? ids.last : ids.first
        }
        return ids[(current + (backwards ? ids.count - 1 : 1)) % ids.count]
    }
}

struct GitGraphFindBar: View {
    @ObservedObject var model: WorkspaceModel
    @Binding var query: String
    let highlighted: String?
    let reveal: (String?) -> Void
    let close: () -> Void

    private struct Request: Equatable {
        let snapshot: UUID
        let count: Int
        let query: String
    }

    @State private var result: (Request, GitGraphMatches)?
    @State private var failure: String?
    @FocusState private var focused: Bool

    var body: some View {
        let request = Request(
            snapshot: model.repositoryHistorySession.snapshotID, count: model.repositoryHistory.count,
            query: query)
        let matches = result?.0 == request ? result?.1 : nil
        HStack(spacing: 8) {
            TextField(L10n.text("Find in loaded commits"), text: $query)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { reveal(matches?.move(from: highlighted, backwards: false)) }
                .onKeyPress(.upArrow) {
                    reveal(matches?.move(from: highlighted, backwards: true))
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    reveal(matches?.move(from: highlighted, backwards: false))
                    return .handled
                }
            if let failure {
                Text(failure).lineLimit(1).help(failure)
            } else if let matches, !query.isEmpty {
                if let highlighted, let position = matches.ids.firstIndex(of: highlighted) {
                    Text("\(position + 1) / \(matches.ids.count)").monospacedDigit()
                } else if matches.ids.isEmpty {
                    Text(L10n.text("No matches"))
                }
            }
            Group {
                Button {
                    reveal(matches?.move(from: highlighted, backwards: true))
                } label: {
                    Image(systemName: "chevron.up")
                }
                .accessibilityLabel(L10n.text("Previous match")).help(L10n.text("Previous match"))
                Button {
                    reveal(matches?.move(from: highlighted, backwards: false))
                } label: {
                    Image(systemName: "chevron.down")
                }
                .accessibilityLabel(L10n.text("Next match")).help(L10n.text("Next match"))
            }.disabled(matches?.ids.isEmpty != false)
            Button(action: close) { Image(systemName: "xmark") }
                .accessibilityLabel(L10n.text("Close search")).help(L10n.text("Close search"))
        }
        .padding(.horizontal, 12).frame(height: 30)
        .buttonStyle(.plain).font(LoffoTypography.metadata)
        .background(LoffoPalette.sidebarSurface)
        .onAppear { focused = true }
        .onExitCommand(perform: close)
        .task(id: request) {
            failure = nil
            guard !request.query.isEmpty else {
                result = nil
                reveal(nil)
                return
            }
            let commits = model.repositoryHistory
            let references = model.repositoryReferences
            let showRemotes = model.repositoryHistoryFilter.showsRemoteBranches
            let head = model.repositoryHistoryHead
            do {
                let found = try await model.processingAdmission.run(memory: .estimate(256 * 1024)) {
                    try GitGraphMatches(
                        query: request.query, commits: commits,
                        references: references.filter { showRemotes || $0.kind != .remoteBranch }, head: head)
                }
                try Task.checkCancellation()
                result = (request, found)
                // Appending another page should update the count without pulling a reader back up.
                if let highlighted, found.ids.contains(highlighted) { return }
                reveal(found.ids.first)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                reveal(nil)
                failure = error.localizedDescription
            }
        }
    }
}
