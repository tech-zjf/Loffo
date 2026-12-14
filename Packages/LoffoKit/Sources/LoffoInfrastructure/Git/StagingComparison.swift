import Foundation
import LoffoDomain

extension LocalWorkspace: WorkspaceStagingReading {
    package func stagingSnapshot(in opened: OpenedWorkspaceRoot) async throws -> StagingSnapshot {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        let version = try await stagingVersion(in: opened, git: git)
        let listing = try await git.stagingListing(
            at: opened.url, capturedCommit: version.commit)
        try await validateStagingVersion(version, git: git)
        return StagingSnapshot(version: version, listing: listing)
    }

    /// Reads only the two selected versions. A staged row never opens the working file.
    package func stagingComparison(_ scope: StagingScope, record: StagingRecord, in snapshot: StagingSnapshot)
        async throws -> ComparisonInput
    {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        let version = snapshot.version
        guard snapshot.listing.records.contains(record) else { throw Self.stagingChanged }
        try await validateStagingVersion(version, git: git)
        let root = version.opened.url
        let pair = try StagingPair(scope, record: record, version: version)
        async let before = text(from: pair.left, in: version.opened, git: git)
        async let after = text(from: pair.right, in: version.opened, git: git)
        let input = try await ComparisonInput(
            baseline: before, after: after.text, label: pair.label, revision: pair.revision)
        if scope == .unstaged {
            guard let prefix = String(data: version.prefix, encoding: .utf8),
                try await git.matchesStagingRecord(
                    record, paths: pair.paths.map { prefix + $0 }, at: root, capturedCommit: version.commit)
            else { throw Self.stagingChanged }
        }
        try await validateStagingVersion(version, git: git)
        return input
    }

    fileprivate static var stagingChanged: WorkspaceFailure {
        .stagingChanged
    }

    private func text(from source: StagingPair.Source, in opened: OpenedWorkspaceRoot, git: GitRunner)
        async throws -> SnapshotText
    {
        switch source {
        case .absent:
            return SnapshotText("")
        case .blob(let object, let path, let attributes):
            guard let object else { return SnapshotText("") }
            try await git.validateAttributes(at: opened.url, path: path, source: attributes)
            return try await git.comparisonBlob(object.id, at: opened.url)
        case .disk(let path, let deleted):
            try await git.validateAttributes(at: opened.url, path: path, source: [])
            guard let working = try await documents.readIfPresent(in: opened, path: path) else {
                guard deleted else { throw Self.stagingChanged }
                return SnapshotText("")
            }
            guard !deleted else { throw Self.stagingChanged }
            try working.content.validateComparisonLineEndings()
            return working.content
        }
    }

    fileprivate static func requireTextModes(_ before: UInt32, _ after: UInt32) throws {
        let regular: Set<UInt32> = [0, 0o100644, 0o100755]
        guard regular.contains(before), regular.contains(after) else {
            throw WorkspaceFailure.unsupportedComparison(
                "Symbolic links and submodules cannot be reviewed as text files.")
        }
        if before != 0 && after != 0 && before != after {
            throw WorkspaceFailure.unsupportedComparison(
                "File mode changes are not yet supported. This change cannot be reviewed here.")
        }
    }

    fileprivate static func stagingPath(_ raw: Data, prefix: Data) throws -> String {
        guard raw.starts(with: prefix) else {
            throw WorkspaceFailure.unavailable("The file path is outside the opened folder.")
        }
        let suffix = raw.dropFirst(prefix.count)
        guard let path = String(data: suffix, encoding: .utf8), path.utf8.elementsEqual(suffix) else {
            throw WorkspaceFailure.unsupportedComparison("This Git path cannot be represented as UTF-8.")
        }
        _ = try WorkspaceRelativePath.components(of: path)
        return path
    }

    private func validateStagingVersion(_ expected: StagingSnapshot.Version, git: GitRunner) async throws {
        guard try await stagingVersion(in: expected.opened, git: git) == expected else {
            throw Self.stagingChanged
        }
    }

    private func stagingVersion(in opened: OpenedWorkspaceRoot, git: GitRunner) async throws
        -> StagingSnapshot.Version
    {
        let root = opened.url
        let generation = scanGeneration(for: root.standardizedFileURL.path)
        guard let expected = opened.identity, try await rootIdentity(at: root) == expected else {
            throw WorkspaceFailure.workspaceRootChanged
        }
        async let metadata = git.run(
            [
                "rev-parse", "--show-prefix", "--path-format=absolute", "--absolute-git-dir",
                "--git-common-dir", "--git-path", "index", "--show-toplevel",
            ],
            at: root, limit: 64 * 1024)
        async let revision = Self.headRevision(git, in: root)
        async let symbolic = git.run(["symbolic-ref", "--quiet", "HEAD"], at: root, limit: 4096)
        let (paths, head, branch) = try await (metadata, revision, symbolic)
        let fields = paths.data.split(separator: 10, omittingEmptySubsequences: false)
        guard paths.status == 0, fields.count == 6, fields[5].isEmpty,
            fields[0].isEmpty || fields[0].last == 47,
            branch.status == 0 || branch.status == 1,
            branch.status != 0 || (branch.data.starts(with: "refs/".utf8) && branch.data.last == 10)
        else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
        func url(_ field: Data) throws -> URL {
            guard field.first == 47, let path = String(data: field, encoding: .utf8),
                path.utf8.elementsEqual(field)
            else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            return URL(fileURLWithPath: path)
        }
        let gitURL = try url(fields[1])
        let commonURL = try url(fields[2])
        let indexURL = try url(fields[3])
        let top = try url(fields[4])
        let worktree =
            top.path.utf8.elementsEqual(opened.url.path.utf8) ? opened : try await openRoot(at: top)
        let directory = try await openRoot(at: gitURL)
        let common = gitURL == commonURL ? directory : try await openRoot(at: commonURL)
        let stamp = try await git.metadataStamp(at: indexURL)
        return StagingSnapshot.Version(
            opened: opened, worktree: worktree, gitDirectory: directory, commonDirectory: common,
            prefix: Data(fields[0]), revision: head,
            branch: branch.status == 0 ? Data(branch.data.dropLast()) : nil, index: stamp,
            generation: generation)
    }
}

private struct StagingPair {
    enum Source: Sendable {
        case absent
        case blob(StagingRecord.Object?, path: String, attributes: [String])
        case disk(path: String, deleted: Bool)
    }

    let left: Source
    let right: Source
    let paths: [String]
    let label: String
    let revision: String?

    init(_ scope: StagingScope, record: StagingRecord, version: StagingSnapshot.Version) throws {
        switch record {
        case .conflict:
            throw WorkspaceFailure.unsupportedComparison(
                "This file has unresolved Git conflicts. Resolve them before reviewing the change.")
        case .untracked(let raw):
            guard scope == .unstaged else { throw LocalWorkspace.stagingChanged }
            let path = try LocalWorkspace.stagingPath(raw, prefix: version.prefix)
            paths = [path]
            left = .absent
            right = .disk(path: path, deleted: false)
            label = "Index"
            revision = nil
        case .tracked(let raw, let original, let staged, let unstaged, let head, let index, let mode, _):
            let change = scope == .staged ? staged : unstaged
            guard change != .unchanged else { throw LocalWorkspace.stagingChanged }
            let path = try LocalWorkspace.stagingPath(raw, prefix: version.prefix)
            let originalPath = try original.map { try LocalWorkspace.stagingPath($0, prefix: version.prefix) }
            let oldPath = change == .renamed || change == .copied ? originalPath ?? path : path
            paths = [path] + (originalPath.map { [$0] } ?? [])
            switch scope {
            case .staged:
                try LocalWorkspace.requireTextModes(head?.mode ?? 0, index?.mode ?? 0)
                left = .blob(head, path: oldPath, attributes: ["--source=" + version.revision])
                right = .blob(index, path: path, attributes: ["--cached"])
                label = version.commit == nil ? "Initial" : "HEAD"
                revision = version.revision
            case .unstaged:
                try LocalWorkspace.requireTextModes(index?.mode ?? 0, mode)
                left = .blob(index, path: oldPath, attributes: ["--cached"])
                right = .disk(path: path, deleted: change == .deleted)
                label = "Index"
                revision = index?.id
            }
        }
    }
}
