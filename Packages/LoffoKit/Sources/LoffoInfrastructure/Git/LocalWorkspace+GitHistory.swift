import Foundation
import LoffoDomain

extension LocalWorkspace {
    public func history(in root: URL, path: String) async throws -> [FileCommit] {
        try await fileHistory(in: root, path: path).commits
    }

    public func fileHistory(in root: URL, path: String) async throws -> FileHistorySnapshot {
        guard let git else { return FileHistorySnapshot(commits: [], revision: nil) }
        let revision = try await Self.headRevision(git, in: root)
        if revision.hasPrefix("unborn:") { return FileHistorySnapshot(commits: [], revision: revision) }
        _ = try WorkspaceRelativePath.components(of: path)
        let repositoryPath = try await git.repositoryPath(at: root, path: path)
        let result = try await git.runForSingleFile(
            [
                "log", "-30", "--no-show-signature", "--format=%H%x00%ct%x00%s%x00%an%x00%P%x00", revision,
            ],
            path: repositoryPath, at: root, limit: 128 * 1024)
        guard result.status == 0 else { throw WorkspaceFailure.unavailable("File history is unavailable.") }
        guard try await Self.headRevision(git, in: root) == revision else {
            throw WorkspaceFailure.unavailable("HEAD changed during the scan. Reload to retry.")
        }
        let commits = try Self.parseLog(result.data, path: repositoryPath)
        return FileHistorySnapshot(commits: commits, revision: revision)
    }

    static func parseLog(_ data: Data, path: String? = nil) throws -> [FileCommit] {
        let fields = data.split(separator: 0, omittingEmptySubsequences: false).map {
            String(decoding: $0, as: UTF8.self)
        }
        var commits: [FileCommit] = []
        var index = 0
        while index < fields.count {
            try Task.checkCancellation()
            let id = fields[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if id.isEmpty && index == fields.count - 1 { break }
            guard index + 4 < fields.count, let seconds = TimeInterval(fields[index + 1]), seconds.isFinite,
                id.count == 40 || id.count == 64, id.allSatisfy(\.isHexDigit)
            else { throw WorkspaceFailure.unavailable("Git returned an invalid history record.") }
            commits.append(
                FileCommit(
                    id: id, subject: fields[index + 2],
                    committedAt: Date(timeIntervalSince1970: seconds), author: fields[index + 3],
                    parents: fields[index + 4].split(separator: " ").map(String.init), repositoryPath: path))
            index += 5
        }
        return commits
    }

    public func repositoryHistory(
        in root: URL, revision expectedRevision: String?, offset: Int, limit: Int
    ) async throws -> RepositoryHistoryPage {
        try await repositoryHistory(
            in: root, revision: expectedRevision, offset: offset, limit: limit,
            filter: RepositoryHistoryFilter())
    }

    public func repositoryHistory(
        in root: URL, revision expectedRevision: String?, offset: Int, limit: Int,
        filter: RepositoryHistoryFilter
    ) async throws -> RepositoryHistoryPage {
        guard let git else {
            return RepositoryHistoryPage(
                revision: nil, commits: [], nextOffset: offset, hasMore: false)
        }
        let pageOffset = min(max(offset, 0), RepositoryHistoryPage.maximumCommitCount)
        let pageLimit = min(max(limit, 1), 40)
        let head = try await Self.headRevision(git, in: root)
        let headCommit = head.hasPrefix("unborn:") ? nil : head
        let referenceSnapshot = try await Self.repositoryReferences(git, in: root)
        let location = try await git.run(
            ["rev-parse", "--path-format=absolute", "--git-path", "shallow"], at: root, limit: 8192)
        guard location.status == 0, location.data.last == 10,
            let path = String(data: location.data.dropLast(), encoding: .utf8), path.hasPrefix("/")
        else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
        let shallowFile = URL(fileURLWithPath: path)
        let shallow = try await git.metadataStamp(at: shallowFile)
        let pageRevision = Self.historyRevision(
            head: head, references: referenceSnapshot, filter: filter, shallow: shallow)
        if let expectedRevision, expectedRevision != pageRevision {
            throw WorkspaceFailure.unavailable(
                "Repository history changed during the scan. Reload to retry.")
        }
        let remainingBudget = RepositoryHistoryPage.maximumCommitCount - pageOffset
        guard remainingBudget > 0 else {
            return RepositoryHistoryPage(
                revision: pageRevision, commits: [], nextOffset: pageOffset, hasMore: false,
                headCommit: headCommit)
        }
        let boundedPageLimit = min(pageLimit, remainingBudget)
        let upstreamName = referenceSnapshot.references.first { $0.matches(referenceSnapshot.headReference) }?
            .upstream
        let upstream = upstreamName.flatMap { name in referenceSnapshot.references.first { $0.matches(name) }
        }
        var tracking: RepositoryTracking?
        if pageOffset == 0, let headCommit, let upstream {
            if headCommit == upstream.targetCommit {
                tracking = RepositoryTracking(name: upstream.shortName, ahead: 0, behind: 0)
            } else {
                do {
                    let counts = try await git.run(
                        [
                            "rev-list", "--left-right", "--count", headCommit + "..." + upstream.targetCommit,
                            "--",
                        ],
                        at: root, limit: 256)
                    let values = String(decoding: counts.data, as: UTF8.self).split(whereSeparator: {
                        $0.isWhitespace
                    })
                    if counts.status == 0, values.count == 2, let ahead = Int(values[0]),
                        let behind = Int(values[1])
                    {
                        tracking = RepositoryTracking(name: upstream.shortName, ahead: ahead, behind: behind)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // History remains readable when a bounded upstream comparison times out.
                    tracking = nil
                }
            }
        }
        let selectedReferences: [RepositoryReference]
        if let referenceName = filter.referenceName {
            guard let reference = referenceSnapshot.references.first(where: { $0.matches(referenceName) }),
                filter.showsRemoteBranches || reference.kind != .remoteBranch
            else {
                throw WorkspaceFailure.unavailable("The selected Git reference is no longer available.")
            }
            selectedReferences = [reference]
        } else {
            selectedReferences = referenceSnapshot.references.filter {
                filter.showsRemoteBranches || $0.kind != .remoteBranch
            }
        }
        var targets = Set(selectedReferences.map(\.targetCommit))
        if filter.referenceName == nil, let headCommit { targets.insert(headCommit) }
        var revisions = targets.sorted()
        if let direction = filter.direction {
            guard let upstream, let headCommit else {
                throw WorkspaceFailure.unavailable("The selected Git reference is no longer available.")
            }
            revisions =
                direction == .incoming
                ? [upstream.targetCommit, "^" + headCommit] : [headCommit, "^" + upstream.targetCommit]
        }
        var data = Data()
        if !revisions.isEmpty {
            let output = try await git.run(
                [
                    "log", "--max-count=\(boundedPageLimit + 1)", "--skip=\(pageOffset)",
                    "--date-order", "--format=%H%x00%ct%x00%s%x00%an%x00%P%x00",
                ] + revisions + ["--"], at: root, limit: 128 * 1024)
            guard output.status == 0 else {
                throw WorkspaceFailure.unavailable("File history is unavailable.")
            }
            data = output.data
        }
        let updatedHead = try await Self.headRevision(git, in: root)
        let updatedReferences = try await Self.repositoryReferences(git, in: root)
        guard updatedHead == head,
            Self.historyRevision(
                head: updatedHead, references: updatedReferences, filter: filter,
                shallow: try await git.metadataStamp(at: shallowFile))
                == pageRevision
        else {
            throw WorkspaceFailure.unavailable(
                "Repository history changed during the scan. Reload to retry.")
        }
        var commits = try Self.parseLog(data)
        let hasOlderCommits = commits.count > boundedPageLimit
        let isLimited =
            hasOlderCommits
            && pageOffset + boundedPageLimit >= RepositoryHistoryPage.maximumCommitCount
        let hasMore = hasOlderCommits && !isLimited
        if hasOlderCommits { commits.removeLast() }
        return RepositoryHistoryPage(
            revision: pageRevision, commits: commits, nextOffset: pageOffset + commits.count,
            hasMore: hasMore, isLimited: isLimited,
            headReference: referenceSnapshot.headReference,
            references: referenceSnapshot.references,
            referencesAreLimited: referenceSnapshot.isLimited,
            headCommit: headCommit, tracking: tracking)
    }

    private static func historyRevision(
        head: String,
        references: (headReference: String?, references: [RepositoryReference], isLimited: Bool),
        filter: RepositoryHistoryFilter, shallow: StagingSnapshot.IndexStamp?
    ) -> String {
        var hasher = Hasher()
        hasher.combine(head)
        hasher.combine(shallow)
        hasher.combine(references.headReference.map { Data($0.utf8) })
        hasher.combine(references.isLimited)
        hasher.combine(filter.direction)
        hasher.combine(filter.referenceName.map { Data($0.utf8) })
        hasher.combine(filter.showsRemoteBranches)
        for reference in references.references {
            hasher.combine(reference.id)
            hasher.combine(reference.targetCommit)
            hasher.combine(reference.kind.rawValue)
            hasher.combine(reference.upstream.map { Data($0.utf8) })
        }
        return "\(head):\(String(hasher.finalize(), radix: 16))"
    }

    private static func symbolicHeadReference(_ git: GitRunner, in root: URL) async throws -> String? {
        let output = try await git.run(["symbolic-ref", "--quiet", "HEAD"], at: root, limit: 4 * 1024)
        if output.status == 1 { return nil }
        guard output.status == 0,
            output.data.last == 10, let reference = String(data: output.data.dropLast(), encoding: .utf8),
            RepositoryReferenceKind.localBranch.contains(reference), reference.count <= 4_096
        else { throw WorkspaceFailure.unavailable("Git returned an invalid HEAD reference.") }
        return reference
    }

    private static func repositoryReferences(_ git: GitRunner, in root: URL) async throws -> (
        headReference: String?, references: [RepositoryReference], isLimited: Bool
    ) {
        let headReference = try await symbolicHeadReference(git, in: root)
        let maximum = RepositoryHistoryPage.maximumReferenceCount
        func read(_ names: [String], count: Int) async throws -> [Data] {
            let output = try await git.run(
                [
                    "for-each-ref", "--sort=refname", "--count=\(count)",
                    "--format=%(objectname)%00%(*objectname)%00%(refname)%00%(objecttype)%00%(*objecttype)%00%(upstream)",
                ]
                    + names, at: root, limit: 1024 * 1024)
            guard output.status == 0 else {
                throw WorkspaceFailure.unavailable("Git references could not be read.")
            }
            return output.data.split(separator: 10)
        }
        let lines = try await read(["refs/heads", "refs/remotes", "refs/tags"], count: maximum + 1)
        let isLimited = lines.count > maximum
        var references: [RepositoryReference] = []
        for line in lines.prefix(maximum) {
            try Task.checkCancellation()
            if let reference = try parseReference(line) { references.append(reference) }
        }
        if isLimited, let headReference {
            func resolve(_ name: String) async throws -> RepositoryReference? {
                if let retained = references.first(where: { $0.matches(name) }) { return retained }
                guard let line = try await read([name], count: 1).first,
                    let ref = try parseReference(line), ref.matches(name)
                else { return nil }
                return ref
            }
            if let current = try await resolve(headReference) {
                var pinned = [current]
                if let name = current.upstream, let upstream = try await resolve(name),
                    upstream.id != current.id
                {
                    pinned.append(upstream)
                }
                let ids = Set(pinned.map(\.id))
                // The first three labels on a commit are visible before the badge overflow.
                references =
                    pinned + references.filter { !ids.contains($0.id) }.prefix(maximum - pinned.count)
            }
        }
        let finalHead = try await symbolicHeadReference(git, in: root)
        guard finalHead.map({ Data($0.utf8) }) == headReference.map({ Data($0.utf8) }) else {
            throw WorkspaceFailure.unavailable("The current branch changed during the scan. Reload to retry.")
        }
        return (headReference, references, isLimited)
    }

    private static func parseReference(_ line: Data) throws -> RepositoryReference? {
        let fields = line.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.count == 6 else {
            throw WorkspaceFailure.unavailable("Git returned an invalid reference record.")
        }
        let object = String(decoding: fields[0], as: UTF8.self)
        let peeledObject = String(decoding: fields[1], as: UTF8.self)
        guard let name = String(data: fields[2], encoding: .utf8),
            let upstreamName = String(data: fields[5], encoding: .utf8)
        else {
            throw WorkspaceFailure.unavailable("Git returned an invalid reference record.")
        }
        let objectType = String(decoding: fields[3], as: UTF8.self)
        let peeledType = String(decoding: fields[4], as: UTF8.self)
        let target: String
        if objectType == "commit" {
            target = object
        } else if objectType == "tag" && peeledType == "commit" {
            target = peeledObject
        } else {
            return nil
        }
        guard target.count == 40 || target.count == 64, target.allSatisfy(\.isHexDigit) else {
            throw WorkspaceFailure.unavailable("Git returned an invalid reference target.")
        }
        guard let kind = RepositoryReferenceKind.allCases.first(where: { $0.contains(name) }) else {
            throw WorkspaceFailure.unavailable("Git returned an unsupported reference name.")
        }
        let upstream = upstreamName.isEmpty ? nil : upstreamName
        return RepositoryReference(name: name, targetCommit: target, kind: kind, upstream: upstream)
    }

    public func branch(in root: URL) async throws -> String {
        guard let git else { return "Local folder" }
        let result = try await git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], at: root)
        if result.status == 1 { return "Detached HEAD" }
        guard result.status == 0 else {
            throw WorkspaceFailure.unavailable("The repository branch cannot be read.")
        }
        return String(decoding: result.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

}
