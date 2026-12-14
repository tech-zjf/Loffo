import Foundation
import LoffoDomain

extension LocalWorkspace: CommitInspecting {
    public func inspectCommit(in root: URL, commit: FileCommit, parent: String?) async throws
        -> CommitInspection
    {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        let arguments = try await Self.commitComparison(git, in: root, commit: commit, parent: parent)
        return try await Self.inspection(git, in: root, target: commit.id, arguments: arguments)
    }

    public func compareCommits(in root: URL, from base: String, to target: String) async throws
        -> CommitInspection
    {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        guard base != target else { throw WorkspaceFailure.unavailable("Git returned an invalid revision.") }
        let arguments = try Self.comparisonArguments([base, target])
        return try await Self.inspection(git, in: root, target: target, arguments: arguments)
    }

    private static func inspection(_ git: GitRunner, in root: URL, target: String, arguments: [String])
        async throws -> CommitInspection
    {
        let meta = try await git.run(
            [
                "show", "-s", "--no-notes", "--no-show-signature", "--format=%an <%ae>%x00%cn <%ce>%x00%B",
                target, "--",
            ],
            at: root, limit: 64 * 1024)
        let fields = meta.data.split(separator: 0, omittingEmptySubsequences: false)
        guard meta.status == 0, fields.count == 3 else {
            throw WorkspaceFailure.unavailable("Commit details are unavailable.")
        }
        let stats = try await git.run(arguments + ["--numstat", "-z", "--"], at: root, limit: 256 * 1024)
        guard stats.status == 0 else {
            throw WorkspaceFailure.unavailable("The commit file list is unavailable.")
        }
        var files: [CommitFileChange] = []
        for record in stats.data.split(separator: 0) {
            try Task.checkCancellation()
            guard files.count < 2000 else {
                throw WorkspaceFailure.unavailable("The commit exceeds the 2,000-file inspection limit.")
            }
            let fields = record.split(separator: 9, maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, let path = String(data: fields[2], encoding: .utf8), !path.isEmpty else {
                throw WorkspaceFailure.unavailable("The commit file list contains an unreadable path.")
            }
            let added = Int(String(decoding: fields[0], as: UTF8.self))
            let removed = Int(String(decoding: fields[1], as: UTF8.self))
            guard
                (added != nil && removed != nil)
                    || (fields[0].elementsEqual([45]) && fields[1].elementsEqual([45]))
            else {
                throw WorkspaceFailure.unavailable("The commit file list is unavailable.")
            }
            files.append(CommitFileChange(path: path, added: added, removed: removed))
        }
        return CommitInspection(
            author: String(decoding: fields[0], as: UTF8.self),
            committer: String(decoding: fields[1], as: UTF8.self),
            message: String(decoding: fields[2], as: UTF8.self).trimmingCharacters(in: .newlines),
            files: files)
    }

    public func commitPatch(in root: URL, commit: FileCommit, parent: String?, path: String) async throws
        -> String
    {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        _ = try WorkspaceRelativePath.components(of: path)
        let arguments = try await Self.commitComparison(git, in: root, commit: commit, parent: parent)
        let output = try await git.runForSingleFile(
            arguments + ["-p", "--unified=3"], path: path, at: root, limit: 256 * 1024)
        guard output.status == 0 else {
            throw WorkspaceFailure.unavailable("The commit patch is unavailable.")
        }
        if output.data.isEmpty {
            // A revert can make two selected versions identical. A missing path or a tree
            // also produces an empty patch, so establish that this is a real file first.
            guard parent != nil else {
                throw WorkspaceFailure.unavailable("The commit patch is unavailable.")
            }
            let type = try await git.run(
                GitRunner.rawPathArguments + ["cat-file", "-t", commit.id + ":" + path], at: root, limit: 64)
            guard type.status == 0, type.data.elementsEqual("blob\n".utf8) else {
                throw WorkspaceFailure.unavailable("The commit patch is unavailable.")
            }
        }
        guard let patch = String(data: output.data, encoding: .utf8) else {
            throw WorkspaceFailure.unavailable("This patch contains text outside UTF-8.")
        }
        return patch
    }

    private static func commitComparison(
        _ git: GitRunner, in root: URL, commit: FileCommit, parent: String?
    ) async throws -> [String] {
        let validParent = parent.map { commit.parents.contains($0) } ?? commit.parents.isEmpty
        guard validParent else { throw WorkspaceFailure.unavailable("Git returned an invalid revision.") }
        let arguments = try comparisonArguments([parent, commit.id].compactMap { $0 })
        if parent == nil {
            // A shallow boundary loses its parents in log output, but the stored commit retains them.
            let object = try await git.run(["cat-file", "commit", commit.id], at: root, limit: 256 * 1024)
            guard object.status == 0, let end = object.data.range(of: Data([10, 10])) else {
                throw WorkspaceFailure.unavailable("Commit details are unavailable.")
            }
            if object.data[..<end.lowerBound].split(separator: 10).contains(where: {
                $0.starts(with: "parent ".utf8)
            }) {
                throw WorkspaceFailure.unavailable(
                    "The parent of this commit is unavailable in this history.")
            }
        }
        return arguments
    }

    private static func comparisonArguments(_ revisions: [String]) throws -> [String] {
        guard
            revisions.allSatisfy({
                ($0.utf8.count == 40 || $0.utf8.count == 64)
                    && $0.utf8.allSatisfy {
                        (48...57).contains($0) || (97...102).contains($0)
                    }
            })
        else { throw WorkspaceFailure.unavailable("Git returned an invalid revision.") }
        return [
            "diff-tree", "--root", "-r", "--no-commit-id", "--no-renames", "--no-color", "--no-ext-diff",
            "--no-textconv", "--ignore-submodules=none", "--submodule=short",
        ] + revisions
    }
}
