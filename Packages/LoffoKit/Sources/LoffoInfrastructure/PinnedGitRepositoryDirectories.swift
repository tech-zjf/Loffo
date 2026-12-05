import Foundation
import LoffoDomain

/// Holds the captured worktree, private git directory and shared git directory for one operation.
struct PinnedGitRepositoryDirectories: Sendable {
    let worktree: PinnedGitDirectory
    let gitDirectory: PinnedGitDirectory
    let commonDirectory: PinnedGitDirectory

    init(
        worktree: OpenedWorkspaceRoot, gitDirectory: OpenedWorkspaceRoot,
        commonDirectory: OpenedWorkspaceRoot
    ) throws {
        guard let worktreeIdentity = worktree.identity,
            let gitDirectoryIdentity = gitDirectory.identity,
            let commonDirectoryIdentity = commonDirectory.identity
        else { throw WorkspaceFailure.workspaceRootChanged }

        self.worktree = try PinnedGitDirectory(
            at: worktree.url, expectedIdentity: worktreeIdentity)
        self.gitDirectory = try PinnedGitDirectory(
            at: gitDirectory.url, expectedIdentity: gitDirectoryIdentity)
        self.commonDirectory = try PinnedGitDirectory(
            at: commonDirectory.url, expectedIdentity: commonDirectoryIdentity)
    }

    init(
        worktree: PinnedGitDirectory, gitDirectory: PinnedGitDirectory,
        commonDirectory: PinnedGitDirectory
    ) {
        self.worktree = worktree
        self.gitDirectory = gitDirectory
        self.commonDirectory = commonDirectory
    }
}
