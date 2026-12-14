import Darwin
import Foundation
import LoffoDocument
import LoffoDomain

extension LocalWorkspace {
    public func files(in root: URL) async throws -> FileListing {
        try await sharedScan(root: root, kind: .files) { try await self.scanFiles(in: root) }
    }

    private func scanFiles(in root: URL) async throws -> FileListing {
        if let git {
            let isAvailable: Bool
            do {
                isAvailable = try await git.isAvailable()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return try await fallbackAfterGitProbeFailure(in: root)
            }
            if isAvailable {
                let result: CommandOutput
                do {
                    result = try await git.run(
                        ["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "."],
                        at: root)
                } catch is CancellationError { throw CancellationError() } catch {
                    return try await fallbackAfterGitListingFailure(in: root, git: git)
                }
                if result.status == 0 {
                    return GitPathListing.decode(result.data)
                }
                return try await fallbackAfterGitListingFailure(in: root, git: git)
            }
        }
        // A workspace with repository metadata cannot claim an ordinary, Git-aware listing.
        let hasPossibleRepository = try await readGitMetadataPresence(in: root) != .absent
        if hasPossibleRepository {
            return try await limitedFilesystemListing(in: root, issue: .gitUnavailable)
        }
        return try await io.runCancellable { isCancelled in
            try Self.enumerate(root, isCancelled: isCancelled)
        }
    }

    private func fallbackAfterGitProbeFailure(in root: URL) async throws -> FileListing {
        switch try await readGitMetadataPresence(in: root) {
        case .absent:
            return try await io.runCancellable { isCancelled in
                try Self.enumerate(root, isCancelled: isCancelled)
            }
        case .present, .indeterminate:
            return try await limitedFilesystemListing(in: root, issue: .gitListingFailed)
        }
    }

    private func fallbackAfterGitListingFailure(in root: URL, git: GitRunner) async throws
        -> FileListing
    {
        let fallback: GitListingFallback
        do {
            let repository = try await git.run(["rev-parse", "--is-inside-work-tree"], at: root)
            if repository.status == 0 {
                switch String(decoding: repository.data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                {
                case "true":
                    fallback = .limitedFilesystem
                case "false":
                    let metadata = try await readGitMetadataPresence(in: root)
                    fallback = metadata == .absent ? .plainFolder : .limitedFilesystem
                default:
                    fallback = .limitedFilesystem
                }
            } else {
                let metadata = try await readGitMetadataPresence(in: root)
                fallback = metadata == .absent ? .plainFolder : .limitedFilesystem
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            fallback = .limitedFilesystem
        }
        switch fallback {
        case .plainFolder:
            return try await io.runCancellable { isCancelled in
                try Self.enumerate(root, isCancelled: isCancelled)
            }
        case .limitedFilesystem:
            return try await limitedFilesystemListing(in: root, issue: .gitListingFailed)
        }
    }

    private func limitedFilesystemListing(in root: URL, issue: FileListingIssue) async throws -> FileListing {
        let listing = try await io.runCancellable { isCancelled in
            try Self.enumerate(root, isCancelled: isCancelled)
        }
        return FileListing(
            files: listing.files, isLimited: true, usesGitIgnore: false, issue: issue)
    }

    /// Ancestor metadata checks use filesystem syscalls, so keep them off the actor executor.
    private func readGitMetadataPresence(in root: URL) async throws -> GitMetadataPresence {
        try await io.run { Self.gitMetadataPresence(inAncestorsOf: root) }
    }

    private static func gitMetadataPresence(inAncestorsOf root: URL) -> GitMetadataPresence {
        let components = root.standardizedFileURL.pathComponents
        guard components.first == "/" else { return .indeterminate }
        for count in stride(from: components.count - 1, through: 0, by: -1) {
            let directory =
                count == 0
                ? "/"
                : "/"
                    + components.dropFirst().prefix(count).joined(
                        separator: "/")
            let metadataPath = directory == "/" ? "/.git" : directory + "/.git"
            var metadata = stat()
            if lstat(metadataPath, &metadata) == 0 { return .present }
            guard errno == ENOENT || errno == ENOTDIR else { return .indeterminate }
        }
        return .absent
    }

    public func baseline(in root: URL, path: String, workingText: String) async throws -> ComparisonInput {
        guard let git else {
            throw WorkspaceFailure.gitUnavailable
        }
        try await validateComparison(in: root, path: path)
        let commit = try await Self.headRevision(git, in: root)
        guard !workingText.utf8.contains(13) else {
            throw WorkspaceFailure.unsupportedComparison(
                "CRLF/CR comparison is not yet validated. Use Files to read this document.")
        }
        if commit.hasPrefix("unborn:") {
            return ComparisonInput(before: "", after: workingText, label: "Initial", revision: commit)
        }
        // ls-tree resolves an immutable blob ID without executing working-tree filters.
        let (tree, expectedPath) = try await git.treeEntry(at: root, revision: commit, path: path)
        guard tree.status == 0 else {
            throw WorkspaceFailure.unavailable("The baseline tree is not available locally.")
        }
        guard let entry = GitPathListing.nulSeparatedRecords(in: tree.data).first else {
            return ComparisonInput(
                before: "", after: workingText, label: String(commit.prefix(7)), revision: commit)
        }
        guard let tab = entry.firstIndex(of: 9), entry[(tab + 1)...].elementsEqual(expectedPath.utf8)
        else {
            throw WorkspaceFailure.unavailable("Git returned an invalid baseline tree entry.")
        }
        let metadata = String(decoding: entry[..<tab], as: UTF8.self).split(separator: " ")
        if metadata.count == 3, metadata[0] == "040000", metadata[1] == "tree" {
            // Git tracks the former directory's children. The new file has no previous blob.
            return ComparisonInput(
                before: "", after: workingText, label: String(commit.prefix(7)), revision: commit)
        }
        guard metadata.count == 3, metadata[1] == "blob", metadata[0] != "120000" else {
            throw WorkspaceFailure.binary
        }
        let object = String(metadata[2])
        let baseline = try await git.comparisonBlob(object, at: root)
        return ComparisonInput(
            baseline: baseline, after: workingText, label: String(commit.prefix(7)), revision: commit)
    }

    public func changes(in root: URL) async throws -> FileListing {
        try await sharedScan(root: root, kind: .changes) { try await self.scanChanges(in: root) }
    }

    private func scanChanges(in root: URL, inspectSubmodules: Bool = true) async throws -> FileListing {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        let commit = try await Self.headRevision(git, in: root)
        // Select only paths whose current attributes permit Git to inspect the worktree without
        // a filter. Detect omitted paths separately using metadata-only commands.
        let unborn = commit.hasPrefix("unborn:")
        async let index = git.listChanges(
            ["ls-files", "-z", "--format=%(objectmode) %(stage)%x09%(path)"], in: .readable, at: root)
        async let untrackedListing = git.listChanges(
            ["ls-files", "--others", "--exclude-standard", "-z"], in: .readable, at: root)
        async let filtered = git.listChanges(
            ["ls-files", "--cached", "--others", "--exclude-standard", "-z"], in: .filtered, at: root)
        var tracked: CommandOutput
        let missing: CommandOutput?
        if unborn {
            tracked = try await git.listChanges(["ls-files", "--stage", "-z"], in: .readable, at: root)
            missing = try await git.listChanges(["ls-files", "--deleted", "-z"], in: .readable, at: root)
        } else {
            tracked = try await git.compareWorktree(at: root, revision: commit)
            missing = nil
        }
        guard tracked.status == 0, missing?.status ?? 0 == 0 else {
            throw WorkspaceFailure.unavailable("Changed files could not be listed.")
        }
        let untracked = try await untrackedListing
        guard untracked.status == 0 else {
            throw WorkspaceFailure.unavailable("Untracked files could not be listed.")
        }
        let indexListing = try await index
        guard indexListing.status == 0 else {
            throw WorkspaceFailure.unavailable("Unmerged index entries could not be listed.")
        }
        let indexEntries = GitPathListing.indexEntries(indexListing.data)
        let excluded = try await filtered
        guard excluded.status == 0 else {
            throw WorkspaceFailure.unavailable("Changed files could not be listed.")
        }
        var excludesFilteredPaths = !excluded.data.isEmpty
        if !unborn && !excludesFilteredPaths {
            // A staged deletion may exist only in HEAD. This query never opens a worktree file.
            let deleted = try await git.listChanges(
                [
                    "diff-index", "--cached", "--quiet", "--no-ext-diff", "--no-textconv", "--no-renames",
                    commit,
                ],
                in: .filtered, at: root)
            guard deleted.status == 0 || deleted.status == 1 else {
                throw WorkspaceFailure.unavailable("Changed files could not be listed.")
            }
            excludesFilteredPaths = deleted.status == 1
        }
        var nestedIsLimited = !inspectSubmodules && !indexEntries.gitlinks.isEmpty
        if inspectSubmodules && !unborn && !indexEntries.gitlinks.isEmpty {
            let expanded = try await inspectGitlinks(indexEntries.gitlinks, in: root, tracked: tracked.data)
            tracked = CommandOutput(status: 0, data: expanded.data, error: "")
            nestedIsLimited = expanded.isLimited
        }
        let listing: FileListing
        if let missing {
            listing = GitPathListing.initial(
                cached: tracked.data, missing: missing.data, untracked: untracked.data,
                unmerged: indexEntries.unmerged)
        } else {
            listing = GitPathListing.changes(
                tracked: tracked.data, untracked: untracked.data, unmerged: indexEntries.unmerged)
        }
        let files = try await identifyIgnoredLocalCopies(in: listing.files, root: root, git: git)
        guard try await Self.headRevision(git, in: root) == commit else {
            throw WorkspaceFailure.unavailable("HEAD changed during the scan. Reload to retry.")
        }
        return FileListing(
            files: files,
            isLimited: listing.isLimited || indexEntries.isLimited || nestedIsLimited,
            usesGitIgnore: listing.usesGitIgnore,
            revision: commit, issue: excludesFilteredPaths ? .filteredPathsOmitted : nil)
    }

    /// A staged removal can leave a working copy that is now ignored. Ask about deleted paths only:
    /// walking every ignored dependency or build directory would overwhelm the ordinary change scan.
    private func identifyIgnoredLocalCopies(in files: [ProjectFile], root: URL, git: GitRunner) async throws
        -> [ProjectFile]
    {
        let deleted = files.filter { $0.changeKind == .deleted }
        guard !deleted.isEmpty else { return files }
        var copies: Set<Data> = []
        var paths = deleted[...]
        while !paths.isEmpty {
            var arguments = [
                "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z", "--",
            ]
            var bytes = 0
            while let first = paths.first, bytes < 32 * 1_024 {
                arguments.append(first.path)
                bytes += first.path.utf8.count + 1
                paths = paths.dropFirst()
            }
            let ignored = try await git.run(arguments, at: root)
            guard ignored.status == 0 else {
                throw WorkspaceFailure.unavailable("Untracked files could not be listed.")
            }
            copies.formUnion(GitPathListing.nulSeparatedRecords(in: ignored.data))
        }
        guard !copies.isEmpty else { return files }
        return files.map { file in
            guard file.changeKind == .deleted, copies.contains(Data(file.path.utf8)) else { return file }
            return ProjectFile(
                path: file.path, changeKind: .indexDeleted, hasModeChange: file.hasModeChange,
                hasUnsupportedGitType: file.hasUnsupportedGitType)
        }
    }

    private func inspectGitlinks(_ gitlinks: [String], in root: URL, tracked: Data) async throws
        -> (data: Data, isLimited: Bool)
    {
        // Git's automatic dirtiness check runs status in the child repository, where the child
        // can select its own filter and helper configuration. Scan direct children with the same
        // bounded worktree reader. A deeper or larger set is reported as incomplete.
        let maximumDirectWorktrees = 8
        var isLimited = gitlinks.count > maximumDirectWorktrees
        var tracked = tracked
        let alreadyChanged = Set(
            GitPathListing.nulSeparatedRecords(in: tracked).dropFirst().enumerated().compactMap {
                $0.offset.isMultiple(of: 2) ? Data($0.element) : nil
            })
        for path in gitlinks.prefix(maximumDirectWorktrees) where !alreadyChanged.contains(Data(path.utf8)) {
            try Task.checkCancellation()
            let child = root.appendingPathComponent(path, isDirectory: true)
            let present = try await io.run {
                child.resolvingSymlinksInPath()
                    == root.resolvingSymlinksInPath().appendingPathComponent(path, isDirectory: true)
                    && FileManager.default.fileExists(atPath: child.appendingPathComponent(".git").path)
            }
            guard present else { continue }
            do {
                let changes = try await scanChanges(in: child, inspectSubmodules: false)
                isLimited = isLimited || changes.isLimited || changes.issue != nil
                if !changes.files.isEmpty {
                    tracked.append(contentsOf: ":160000 160000 0 0 M\0".utf8)
                    tracked.append(contentsOf: path.utf8)
                    tracked.append(0)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                isLimited = true
            }
        }
        return (tracked, isLimited)
    }

    static func headRevision(_ git: GitRunner, in root: URL) async throws -> String {
        let head = try await git.run(["rev-parse", "--verify", "HEAD^{commit}"], at: root)
        if head.status != 0 {
            let symbolic = try await git.run(["symbolic-ref", "--quiet", "HEAD"], at: root)
            guard symbolic.status == 0, var reference = String(data: symbolic.data, encoding: .utf8),
                reference.last == "\n"
            else { throw WorkspaceFailure.unavailable("No readable HEAD commit.") }
            reference.removeLast()
            guard RepositoryReferenceKind.localBranch.contains(reference) else {
                throw WorkspaceFailure.unavailable("No readable HEAD commit.")
            }
            let valid = try await git.run(["check-ref-format", reference], at: root)
            guard valid.status == 0 else { throw WorkspaceFailure.unavailable("No readable HEAD commit.") }
            let ref = try await git.run(["show-ref", "--verify", "--quiet", reference], at: root)
            guard ref.status == 1 else { throw WorkspaceFailure.unavailable("No readable HEAD commit.") }
            return "unborn:" + reference
        }
        let commit = String(decoding: head.data, as: UTF8.self).trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard commit.count == 40 || commit.count == 64, commit.allSatisfy(\.isHexDigit) else {
            throw WorkspaceFailure.unavailable("Git returned an invalid revision.")
        }
        return commit
    }

    public func validateComparison(in root: URL, path: String) async throws {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        try await git.validateAttributes(at: root, path: path, source: [])
    }

    public func validateComparisonRevision(in root: URL, path: String, revision: String) async throws -> Bool
    {
        guard let git else { return false }
        try await validateComparison(in: root, path: path)
        return try await Self.headRevision(git, in: root) == revision
    }

}
