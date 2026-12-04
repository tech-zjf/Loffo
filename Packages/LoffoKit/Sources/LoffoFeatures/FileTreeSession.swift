import Foundation
import LoffoDomain

/// Owns the latest immutable file-tree projection for one workspace window.
/// Refresh scheduling and root identity remain with WorkspaceModel.
@MainActor final class FileTreeSession {
    private(set) var snapshot: FileTreeSnapshot?
    private(set) var revision = UUID()

    var listing: FileListing? { snapshot?.listing }

    var completeListing: FileListing? {
        guard let snapshot, snapshot.completePaths != nil else { return nil }
        return snapshot.listing
    }

    @discardableResult
    func publish(_ snapshot: FileTreeSnapshot) -> Bool {
        let treeChanged = self.snapshot?.treeID != snapshot.treeID
        self.snapshot = snapshot
        if treeChanged { revision = UUID() }
        return treeChanged
    }

    func clear() {
        snapshot = nil
        revision = UUID()
    }
}
