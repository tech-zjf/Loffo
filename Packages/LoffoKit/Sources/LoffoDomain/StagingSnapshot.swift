import Foundation

package enum StagingScope: Sendable { case staged, unstaged }

/// Window intents couple this snapshot with the row's raw path and comparison scope.
package struct StagingSnapshot: Sendable {
    package struct Version: Equatable, Sendable {
        package let opened: OpenedWorkspaceRoot
        package let worktree: OpenedWorkspaceRoot
        package let gitDirectory: OpenedWorkspaceRoot
        package let commonDirectory: OpenedWorkspaceRoot
        package let prefix: Data
        package let revision: String
        package var commit: String? { revision.hasPrefix("unborn:") ? nil : revision }
        package let branch: Data?
        package let generation: UInt64
        package let index: IndexStamp?

        package init(
            opened: OpenedWorkspaceRoot, worktree: OpenedWorkspaceRoot, gitDirectory: OpenedWorkspaceRoot,
            commonDirectory: OpenedWorkspaceRoot, prefix: Data, revision: String, branch: Data?,
            index: IndexStamp?, generation: UInt64
        ) {
            self.opened = opened
            self.worktree = worktree
            self.gitDirectory = gitDirectory
            self.commonDirectory = commonDirectory
            self.prefix = prefix
            self.revision = revision
            self.branch = branch
            self.index = index
            self.generation = generation
        }
    }

    package struct IndexStamp: Equatable, Sendable {
        let identity: WorkspaceRootIdentity
        let bytes: Int64
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int

        package init(
            identity: WorkspaceRootIdentity, bytes: Int64, modifiedSeconds: Int, modifiedNanos: Int,
            changedSeconds: Int, changedNanos: Int
        ) {
            self.identity = identity
            self.bytes = bytes
            self.modifiedSeconds = modifiedSeconds
            self.modifiedNanos = modifiedNanos
            self.changedSeconds = changedSeconds
            self.changedNanos = changedNanos
        }
    }

    package let version: Version
    package let listing: StagingListing
    package init(version: Version, listing: StagingListing) {
        self.version = version
        self.listing = listing
    }
}

package protocol WorkspaceStagingReading: Sendable {
    func stagingSnapshot(in opened: OpenedWorkspaceRoot) async throws -> StagingSnapshot
    func stagingComparison(_ scope: StagingScope, record: StagingRecord, in snapshot: StagingSnapshot)
        async throws -> ComparisonInput
}
