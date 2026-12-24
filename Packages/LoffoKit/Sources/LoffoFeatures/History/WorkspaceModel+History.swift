import Foundation
import LoffoDomain

extension WorkspaceModel {
    func lineHistory(for target: EditorDestination, line: Int, snapshot: SnapshotText) async throws
        -> FileCommit?
    {
        guard let root, let reader = workspace as? any LineHistoryReading else {
            throw WorkspaceFailure.gitUnavailable
        }
        let epoch = projectEpoch
        try await validateWorkspaceRootIdentity(root, epoch: epoch)
        try Task.checkCancellation()
        let result = try await reader.lineHistory(in: root, path: target.path, line: line, content: snapshot)
        try await validateWorkspaceRootIdentity(root, epoch: epoch)
        try Task.checkCancellation()
        guard epoch == projectEpoch, focusedPane.destination == target,
            focusedPane.presentation?.readingContentID == snapshot.id
        else { throw CancellationError() }
        return result
    }

    public func setFileHistoryPresented(_ presented: Bool) {
        guard isFileHistoryPresented != presented else { return }
        isFileHistoryPresented = presented
        resetFileHistory()
        if presented, let root, let path = focusedDocumentPath { refreshHistory(in: root, path: path) }
    }

    func resetFileHistory() {
        fileHistorySession.reset()
    }

    func refreshHistory(in root: URL, path: String, allowCache: Bool = true) {
        guard let previewWorkspace, let cacheGeneration = previews.generation(for: previewWorkspace)
        else { return }
        let epoch = projectEpoch
        let canUseCache = allowCache && monitoringAvailable && !historyRefreshRequested
        fileHistorySession.load(
            in: root, path: path, epoch: epoch, openedWorkspace: previewWorkspace,
            revision: changesRevision, cacheGeneration: cacheGeneration, allowCache: canUseCache,
            isCurrent: { [weak self] epoch, path in
                self?.projectEpoch == epoch
                    && self?.focusedDocumentPath?.utf8.elementsEqual(path.utf8) == true
            },
            validateRoot: { [weak self] root, epoch in
                guard let self else { throw CancellationError() }
                try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
            },
            handleFailure: { [weak self] error, root, epoch in
                guard let self, self.projectEpoch == epoch else { return true }
                if let failure = error as? WorkspaceFailure,
                    case .workspaceRootTemporarilyUnavailable = failure
                {
                    self.noteWorkspaceRootTemporarilyUnavailable()
                }
                if Self.isWorkspaceRootReplacement(error) {
                    self.invalidateWorkspaceAfterRootReplacement(root)
                    return true
                }
                return false
            })
    }

    public func loadMoreRepositoryHistory() {
        loadRepositoryHistory(reset: false)
    }

    func setRepositoryHistoryFilter(_ filter: RepositoryHistoryFilter) {
        inspectedGraphCommit = nil
        repositoryHistorySession.setFilter(filter)
        loadRepositoryHistory(reset: true)
    }

    func resetRepositoryHistory() {
        repositoryHistorySession.reset()
    }

    func loadRepositoryHistory(reset: Bool, revalidate: Bool = false) {
        guard isGitLogPresented, let root else { return }
        let epoch = projectEpoch
        repositoryHistorySession.load(
            in: root, epoch: epoch, reset: reset, revalidate: revalidate,
            isCurrent: { [weak self] epoch in self?.projectEpoch == epoch },
            isPresented: { [weak self] in self?.isGitLogPresented == true },
            validateRoot: { [weak self] root, epoch in
                guard let self else { throw CancellationError() }
                try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
            },
            handleFailure: { [weak self] error, root, epoch in
                guard let self, self.projectEpoch == epoch else { return true }
                if let failure = error as? WorkspaceFailure,
                    case .workspaceRootTemporarilyUnavailable = failure
                {
                    self.noteWorkspaceRootTemporarilyUnavailable()
                }
                if Self.isWorkspaceRootReplacement(error) {
                    self.invalidateWorkspaceAfterRootReplacement(root)
                    return true
                }
                return false
            })
    }

    var focusedDocumentPath: String? { focusedPane.path }

    var displayedDocumentPath: String? {
        staging.active ? staging.selection.flatMap { staging.rows.byID[$0]?.path } : selected
    }

    #if DEBUG
        public var captureError: String? {
            staging.active ? staging.error ?? staging.splitError : error
        }

        public func openInSideGroupForCapture(path: String) {
            openEditor(EditorDestination(path: path, kind: .source), toSide: true)
        }

        public func placeGraphToSideForCapture() {
            placeGraph(toSide: true)
        }

        public func stagingCapture(scope: String, path: String) -> CodePresentation? {
            staging.refresh(explicit: true)
            guard let group = StagingGroup(rawValue: scope), staging.active,
                let row = staging.rows.sections[group]?.first(where: { $0.path == path })
            else { return nil }
            if staging.selection != row.id {
                staging.select(row.id)
                return nil
            }
            return staging.presentation
        }
    #endif

}
