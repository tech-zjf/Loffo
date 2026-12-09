import Combine
import Foundation
import LoffoDomain

/// Owns the immutable Git changes snapshot and per-file review marks for one workspace window.
/// WorkspaceModel remains responsible for root validation and coordinating Diff invalidation.
@MainActor final class RepositoryChangesSession {
    private struct ReviewedVersion {
        let head: String
        let content: UInt64
        var needsValidation = false
    }

    private(set) var files: [ProjectFile] = []
    private var filesByPath: [String: ProjectFile] = [:]
    private(set) var filesRevision = UUID()
    private(set) var listing: FileListing?
    private(set) var revision: String?
    private(set) var error: String?
    private(set) var warning: String?
    let didUpdate = PassthroughSubject<Void, Never>()
    private var reviewedFiles: [String: ReviewedVersion] = [:]

    func file(atPath path: String) -> ProjectFile? { filesByPath[path] }

    func isReviewed(_ path: String) -> Bool { reviewedFiles[path]?.needsValidation == false }

    func markReviewed(path: String, head: String, content: UInt64) {
        reviewedFiles[path] = ReviewedVersion(head: head, content: content)
        didUpdate.send()
    }

    func removeReview(for path: String) {
        guard reviewedFiles.removeValue(forKey: path) != nil else { return }
        didUpdate.send()
    }

    /// A file notification invalidates the displayed badge before the new bytes are available.
    func requireReviewValidation(for path: String) {
        guard reviewedFiles[path]?.needsValidation == false else { return }
        reviewedFiles[path]?.needsValidation = true
        didUpdate.send()
    }

    func reconcileReview(path: String, head: String?, content: UInt64) {
        guard let review = reviewedFiles[path] else { return }
        guard head == review.head, content == review.content else {
            removeReview(for: path)
            return
        }
        guard review.needsValidation else { return }
        reviewedFiles[path]?.needsValidation = false
        didUpdate.send()
    }

    func invalidateReviews() {
        guard !reviewedFiles.isEmpty else { return }
        reviewedFiles.removeAll()
        didUpdate.send()
    }

    func removeReviews(except paths: Set<String>) {
        guard !reviewedFiles.isEmpty else { return }
        reviewedFiles = reviewedFiles.filter { paths.contains($0.key) }
        didUpdate.send()
    }

    func publish(_ listing: FileListing, filesChanged: Bool) {
        revision = listing.revision
        warning =
            listing.issue == .filteredPathsOmitted
            ? L10n.text("Paths with Git filters are excluded from Changes.") : nil
        self.listing = listing
        if filesChanged {
            files = listing.files
            filesByPath = listing.files.reduce(into: [:]) { index, file in
                if index[file.path] == nil { index[file.path] = file }
            }
            filesRevision = UUID()
            let reviewable = Set(
                listing.files.filter {
                    $0.changeKind != .conflicted && !$0.hasModeChange && !$0.hasUnsupportedGitType
                }.map(\.path))
            reviewedFiles = reviewedFiles.filter { reviewable.contains($0.key) }
        }
        error = nil
        didUpdate.send()
    }

    func setError(_ message: String?) {
        guard error != message else { return }
        error = message
        didUpdate.send()
    }

    func clearListing() {
        warning = nil
        listing = nil
        files = []
        filesByPath = [:]
        filesRevision = UUID()
        reviewedFiles.removeAll()
        didUpdate.send()
    }

    func invalidateSnapshot() {
        revision = nil
        clearListing()
    }

    func clear() {
        revision = nil
        error = nil
        clearListing()
    }
}
