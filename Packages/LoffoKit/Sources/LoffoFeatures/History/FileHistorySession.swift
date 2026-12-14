import Combine
import Foundation
import LoffoDomain

/// Owns the selected file's revision-scoped history request and its bounded cache interaction.
@MainActor final class FileHistorySession: ObservableObject {
    @Published private(set) var commits: [FileCommit] = []
    @Published private(set) var error: String?
    let didUpdate = PassthroughSubject<Void, Never>()

    private let workspace: any WorkspaceHistoryReading
    private let previewCache: PreviewCache
    private var worker: Task<Void, Never>?
    private(set) var request = UUID()

    init(workspace: any WorkspaceHistoryReading, previewCache: PreviewCache) {
        self.workspace = workspace
        self.previewCache = previewCache
    }

    func reset() {
        worker?.cancel()
        worker = nil
        request = UUID()
        commits = []
        error = nil
        didUpdate.send()
    }

    func load(
        in root: URL, path: String, epoch: UUID, openedWorkspace: OpenedWorkspaceRoot,
        revision: String?, cacheGeneration: PreviewCacheGeneration, allowCache: Bool,
        isCurrent: @escaping @MainActor (UUID, String) -> Bool,
        validateRoot: @escaping @MainActor (URL, UUID) async throws -> Void,
        handleFailure: @escaping @MainActor (Error, URL, UUID) -> Bool
    ) {
        worker?.cancel()
        request = UUID()
        let request = request
        let cacheKey = WorkspaceRevisionKey(workspace: openedWorkspace, revision: revision, path: path)
        let cached = allowCache ? cacheKey.flatMap { previewCache.fileHistories.value(for: $0) } : nil

        worker = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.request == request { self.worker = nil }
            }
            do {
                let snapshot: FileHistorySnapshot
                if let cached {
                    snapshot = FileHistorySnapshot(commits: cached, revision: cacheKey?.revision)
                } else {
                    snapshot = try await self.workspace.fileHistory(in: root, path: path)
                }
                guard !Task.isCancelled, self.request == request, isCurrent(epoch, path) else { return }
                try await validateRoot(root, epoch)
                guard !Task.isCancelled, self.request == request, isCurrent(epoch, path) else { return }

                if cached == nil, self.previewCache.isCurrent(cacheGeneration, workspace: openedWorkspace),
                    let key = WorkspaceRevisionKey(
                        workspace: openedWorkspace, revision: snapshot.revision, path: path)
                {
                    self.previewCache.fileHistories.insert(
                        snapshot.commits, for: key, estimatedBytes: Self.estimatedBytes(snapshot.commits))
                }
                self.commits = snapshot.commits
                self.error = nil
                self.didUpdate.send()
            } catch is CancellationError {
                return
            } catch {
                guard self.request == request, isCurrent(epoch, path) else { return }
                guard !handleFailure(error, root, epoch) else { return }
                self.error = error.localizedDescription
                self.didUpdate.send()
            }
        }
    }

    private static func estimatedBytes(_ commits: [FileCommit]) -> Int {
        commits.reduce(0) {
            $0 + $1.subject.utf8.count + $1.id.utf8.count + $1.author.utf8.count
                + ($1.repositoryPath?.utf8.count ?? 0) + $1.parents.reduce(0) { $0 + $1.utf8.count } + 128
        }
    }
}
