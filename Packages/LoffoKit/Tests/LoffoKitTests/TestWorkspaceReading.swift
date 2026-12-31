import Foundation
import LoffoDomain

/// Synthetic workspaces opt into deterministic Git behavior only inside tests.
/// Production providers must implement branch lookup and comparison validation themselves.
protocol TestWorkspaceReading: WorkspaceReading {}

extension TestWorkspaceReading {
    /// Synthetic repositories use their fixture tree as their explicitly declared change set.
    func changes(in root: URL) async throws -> FileListing { try await files(in: root) }

    func branch(in root: URL) async throws -> String { "test" }

    func validateComparison(in root: URL, path: String) async throws {}

    func fileHistory(in root: URL, path: String) async throws -> FileHistorySnapshot {
        FileHistorySnapshot(commits: try await history(in: root, path: path), revision: nil)
    }

    func readUserSelectedData(at url: URL, maximumBytes: Int) async throws -> Data {
        throw CocoaError(.featureUnsupported)
    }

    func imagePreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> ImagePreview {
        throw ImagePreviewFailure.unsupportedFormat
    }

    func pdfPreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> PDFPreview {
        throw PDFPreviewFailure.unsupportedFormat
    }

    func repositoryHistory(
        in root: URL, revision: String?, offset: Int, limit: Int
    ) async throws -> RepositoryHistoryPage {
        throw WorkspaceFailure.unavailable("Repository history is unavailable.")
    }

    func openRoot(at url: URL) async throws -> OpenedWorkspaceRoot {
        OpenedWorkspaceRoot(url: url, identity: try await rootIdentity(at: url))
    }

    func rootIdentity(at root: URL) async throws -> WorkspaceRootIdentity? { nil }

    func read(
        in root: URL, path: String, allowMissing: Bool,
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> TextSnapshot {
        guard expectedRootIdentity == nil else {
            throw WorkspaceFailure.unavailable(
                "This workspace provider cannot verify folder identity.")
        }
        return try await read(in: root, path: path, allowMissing: allowMissing)
    }

    func invalidateRepositoryScans(in root: URL) {}

    func repositoryObservationRoots(in root: URL) async throws -> [URL] { [] }

    func repositoryObservationFiles(in root: URL) async throws -> [URL] { [] }

    func revalidateRepositoryObservationFiles(in root: URL) async throws -> [URL] {
        try await repositoryObservationFiles(in: root)
    }

    func readDeletedOrCurrent(_ url: URL) async throws -> TextSnapshot { try await read(url) }

    func read(in root: URL, path: String, allowMissing: Bool) async throws -> TextSnapshot {
        let url = root.appendingPathComponent(path)
        return try await allowMissing ? readDeletedOrCurrent(url) : read(url)
    }

    func history(in root: URL, path: String) async throws -> [FileCommit] {
        throw WorkspaceFailure.unavailable("File history is unavailable.")
    }

    func validateComparisonRevision(
        in root: URL, path: String, revision: String
    ) async throws -> Bool {
        false
    }

    func searchText(
        _ query: ProjectSearchQuery,
        in root: URL,
        paths: [String],
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> ProjectSearchResults {
        ProjectSearchResults(
            files: [], totalMatches: 0, searchedFileCount: 0, skippedFileCount: 0, isLimited: false)
    }

    func releaseSearchCache(for root: URL) async {}

    func worktrees(in root: URL) async throws -> [RepositoryWorktree] {
        []
    }

    func fileDigestIfPresent(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> WorkingTreeFileDigest? {
        nil
    }

    func blobDigestAtRevision(
        in root: URL, path: String, revision: String
    ) async throws -> WorkingTreeFileDigest? {
        nil
    }

    func baselineAtRevision(
        in root: URL, path: String, revision: String, workingText: String
    ) async throws -> ComparisonInput {
        try await baseline(in: root, path: path, workingText: workingText)
    }

    func changedPathsBetweenRevisions(
        in root: URL, from baseRevision: String, to targetRevision: String
    ) async throws -> [ProjectFile] {
        []
    }

    func resolveBranchBase(in root: URL) async throws -> BranchBaseTarget? {
        nil
    }

    func baselineImageObservation(
        in root: URL, path: String, revision: String?
    ) async throws -> (observation: ImageAssetObservation?, label: String, revision: String) {
        throw ImagePreviewFailure.unsupportedFormat
    }

    func workingImageObservation(
        in root: URL, path: String, allowMissing: Bool,
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> ImageAssetObservation? {
        throw ImagePreviewFailure.unsupportedFormat
    }
}
