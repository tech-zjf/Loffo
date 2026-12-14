import Combine
import Foundation
import LoffoDomain

/// Owns repository-log paging, graph projection and cancellation for one workspace window.
@MainActor final class RepositoryHistorySession: ObservableObject {
    @Published private(set) var commits: [FileCommit] = []
    @Published private(set) var error: String?
    @Published private(set) var isLoading = false
    @Published private(set) var hasMore = false
    @Published private(set) var isLimited = false
    @Published private(set) var graphLayout = CommitGraphLayout()
    @Published private(set) var headReference: String?
    @Published private(set) var headCommit: String?
    @Published private(set) var references: [RepositoryReference] = []
    @Published private(set) var referencesAreLimited = false
    private(set) var tracking: RepositoryTracking?
    @Published private(set) var filter = RepositoryHistoryFilter()

    func setFilter(_ value: RepositoryHistoryFilter) {
        guard filter != value else { return }
        filter = value
        reset()
    }

    private let workspace: any WorkspaceHistoryReading
    private let projectionWork: ProjectionWork
    let didUpdate = PassthroughSubject<Void, Never>()
    private var worker: Task<Void, Never>?
    private var request = UUID()
    private(set) var snapshotID = UUID()
    private var revision: String?
    private var offset = 0

    init(workspace: any WorkspaceHistoryReading, projectionWork: ProjectionWork) {
        self.workspace = workspace
        self.projectionWork = projectionWork
    }

    func suspend() {
        worker?.cancel()
        worker = nil
        request = UUID()
        isLoading = false
        didUpdate.send()
    }

    func reset() {
        suspend()
        clearPage()
        didUpdate.send()
    }

    private func clearPage() {
        snapshotID = UUID()
        commits = []
        graphLayout = CommitGraphLayout()
        headReference = nil
        headCommit = nil
        tracking = nil
        references = []
        referencesAreLimited = false
        error = nil
        hasMore = false
        isLimited = false
        revision = nil
        offset = 0
    }

    func load(
        in root: URL, epoch: UUID, reset: Bool, revalidate: Bool = false,
        isCurrent: @escaping @MainActor (UUID) -> Bool,
        isPresented: @escaping @MainActor () -> Bool,
        validateRoot: @escaping @MainActor (URL, UUID) async throws -> Void,
        handleFailure: @escaping @MainActor (Error, URL, UUID) -> Bool
    ) {
        guard isPresented(), isCurrent(epoch) else { return }
        if !reset && (isLoading || !hasMore) { return }
        if reset && !revalidate { self.reset() }

        let request = UUID()
        self.request = request
        let requestedFilter = filter
        let expectedRevision = reset ? nil : revision
        let requestedOffset = reset ? 0 : offset
        isLoading = true
        didUpdate.send()
        worker = Task { [weak self] in
            guard let self else { return }
            defer {
                if isCurrent(epoch), self.request == request {
                    self.isLoading = false
                    self.worker = nil
                    self.didUpdate.send()
                }
            }
            do {
                let page = try await self.workspace.repositoryHistory(
                    in: root, revision: expectedRevision, offset: requestedOffset, limit: 30,
                    filter: requestedFilter)
                guard isCurrent(epoch), self.request == request, isPresented() else { return }
                guard expectedRevision == nil || expectedRevision == page.revision else {
                    throw WorkspaceFailure.unavailable(
                        "Repository history changed during the scan. Reload to retry.")
                }
                try await validateRoot(root, epoch)
                guard !Task.isCancelled, isCurrent(epoch), self.request == request, isPresented() else {
                    return
                }

                if revalidate, let revision = self.revision, revision == page.revision {
                    // Upstream counting may have timed out on the previous read of the same refs.
                    self.tracking = page.tracking
                    self.error = nil
                    return
                }
                let prior = reset ? CommitGraphLayout() : self.graphLayout
                let graph = try await self.projectionWork.run(bytes: 512 * 1024) {
                    var layout = prior
                    if reset, requestedFilter == RepositoryHistoryFilter() {
                        let upstreamName = page.references.first { $0.matches(page.headReference) }?.upstream
                        let upstream = page.references.first { $0.matches(upstreamName) }
                        layout = CommitGraphLayout(head: page.headCommit, upstream: upstream?.targetCommit)
                    }
                    try layout.append(page.commits)
                    return layout
                }
                guard !Task.isCancelled, isCurrent(epoch), self.request == request, isPresented() else {
                    return
                }

                if revalidate { self.snapshotID = UUID() }
                self.graphLayout = graph
                if reset {
                    self.commits = page.commits
                } else {
                    self.commits.append(contentsOf: page.commits)
                }
                self.revision = page.revision
                if reset {
                    self.headReference = page.headReference
                    self.headCommit = page.headCommit
                    self.tracking = page.tracking
                    self.references = page.references
                    self.referencesAreLimited = page.referencesAreLimited
                }
                self.offset = page.nextOffset
                self.hasMore = page.hasMore
                self.isLimited = page.isLimited
                self.error = nil
                self.didUpdate.send()
            } catch is CancellationError {
                return
            } catch {
                guard isCurrent(epoch), self.request == request else { return }
                if !handleFailure(error, root, epoch) {
                    // A failed continuation has not consumed the cursor. Keep its revision, offset
                    // and hasMore together. The footer replaces the sentinel with an explicit retry.
                    if reset { self.clearPage() }
                    self.error = error.localizedDescription
                    self.didUpdate.send()
                }
            }
        }
    }
}
