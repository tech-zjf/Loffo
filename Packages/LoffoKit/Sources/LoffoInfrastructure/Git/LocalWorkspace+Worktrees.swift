import Darwin
import Foundation
import LoffoDocument
import LoffoDomain

extension LocalWorkspace: WorkspaceWorktreeReading {
    private static let maximumActivityProbedWorktrees = 12
    private static let maximumStatSampledDirtyPaths = 48

    public func worktrees(in root: URL) async throws -> [RepositoryWorktree] {
        guard let git else { return [] }
        let output = try await git.run(
            ["worktree", "list", "--porcelain", "-z"],
            at: root,
            limit: 256 * 1024)
        guard output.status == 0 else { return [] }
        let rawEntries = try Self.parsePorcelainWorktrees(output.data)
        let baseWorktrees = try await io.run {
            var resolved: [RepositoryWorktree] = []
            resolved.reserveCapacity(rawEntries.count)
            for (index, item) in rawEntries.enumerated() {
                try Task.checkCancellation()
                let url = URL(fileURLWithPath: item.path)
                let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
                var dirStat = Darwin.stat()
                let directoryExists =
                    Darwin.lstat(canonical, &dirStat) == 0 && (dirStat.st_mode & S_IFMT) == S_IFDIR
                // Exclude stale/prunable linked worktrees whose directories no longer exist on disk
                // (e.g. cleaned /tmp worktrees) so users are never routed to an unavailable folder.
                if index > 0 && !item.isBare && (item.isPrunable || !directoryExists) {
                    continue
                }
                resolved.append(
                    RepositoryWorktree(
                        url: url,
                        standardizedPath: canonical,
                        headCommit: item.head,
                        branch: item.branch,
                        isBare: item.isBare,
                        isDetached: item.isDetached,
                        isLocked: item.isLocked,
                        isPrunable: item.isPrunable,
                        isMain: index == 0))
            }
            return resolved
        }
        try Task.checkCancellation()
        return await enrichWithLiveActivity(baseWorktrees, git: git)
    }

    /// Probes dirty counts and latest file modification timestamps using `--no-optional-locks`
    /// (via `GitRunner.baseArguments`), ensuring zero `.git/index.lock` contention with concurrent Agents.
    private func enrichWithLiveActivity(
        _ items: [RepositoryWorktree], git: GitRunner
    ) async -> [RepositoryWorktree] {
        guard !items.isEmpty else { return [] }
        let probeCandidates = items.enumerated().prefix(Self.maximumActivityProbedWorktrees)
            .filter { !$0.element.isBare && !$0.element.isPrunable }
        guard !probeCandidates.isEmpty else { return items }

        let io = self.io
        var summaries: [Int: WorktreeActivitySummary] = [:]
        await withTaskGroup(of: (Int, WorktreeActivitySummary?).self) { group in
            for (idx, wt) in probeCandidates {
                group.addTask {
                    guard !Task.isCancelled else { return (idx, nil) }
                    let summary = await Self.probeSingleWorktreeActivity(wt, git: git, io: io)
                    return (idx, summary)
                }
            }
            for await (idx, summary) in group {
                if let summary { summaries[idx] = summary }
            }
        }

        return items.enumerated().map { idx, wt in
            guard let summary = summaries[idx] else { return wt }
            return wt.withActivity(summary)
        }
    }

    private nonisolated static func probeSingleWorktreeActivity(
        _ wt: RepositoryWorktree, git: GitRunner, io: BoundedIO
    ) async -> WorktreeActivitySummary? {
        var dirStat = Darwin.stat()
        guard Darwin.lstat(wt.standardizedPath, &dirStat) == 0,
            (dirStat.st_mode & S_IFMT) == S_IFDIR
        else { return nil }

        guard
            let statusOut = try? await git.run(
                ["status", "--porcelain=v1", "-z", "-uall"],
                at: wt.url,
                limit: 512 * 1024),
            statusOut.status == 0
        else { return nil }

        let parsed = parsePorcelainStatus(statusOut.data)
        guard parsed.changedCount > 0 else {
            return WorktreeActivitySummary(
                changedFileCount: 0, untrackedFileCount: 0, latestModificationAt: nil)
        }

        let latestDate: Date? = try? await io.run {
            var newestSeconds: Double?
            for relPath in parsed.sampledPaths {
                let full = wt.standardizedPath + "/" + relPath
                var st = Darwin.stat()
                if Darwin.lstat(full, &st) == 0 {
                    let ts = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000
                    newestSeconds = max(newestSeconds ?? ts, ts)
                }
            }
            if newestSeconds == nil {
                var gitSt = Darwin.stat()
                if Darwin.lstat(wt.standardizedPath + "/.git", &gitSt) == 0 {
                    newestSeconds =
                        Double(gitSt.st_mtimespec.tv_sec)
                        + Double(gitSt.st_mtimespec.tv_nsec) / 1_000_000_000
                }
            }
            return newestSeconds.map(Date.init(timeIntervalSince1970:))
        }

        return WorktreeActivitySummary(
            changedFileCount: parsed.changedCount,
            untrackedFileCount: parsed.untrackedCount,
            latestModificationAt: latestDate)
    }

    static func parsePorcelainStatus(
        _ data: Data
    ) -> (changedCount: Int, untrackedCount: Int, sampledPaths: [String]) {
        guard !data.isEmpty else { return (0, 0, []) }
        let records = data.split(separator: 0, omittingEmptySubsequences: false)
        var idx = 0
        var changed = 0
        var untracked = 0
        var sampled: [String] = []
        while idx < records.count {
            let rec = records[idx]
            idx += 1
            guard rec.count >= 4 else { continue }
            let start = rec.startIndex
            let x = rec[start]
            let y = rec[rec.index(after: start)]
            let space = rec[rec.index(start, offsetBy: 2)]
            guard space == 0x20 else { continue }
            let pathSlice = rec[rec.index(start, offsetBy: 3)...]
            changed += 1
            if x == 0x3F && y == 0x3F {  // "??"
                untracked += 1
            }
            // In porcelain v1 -z, rename/copy (`R` or `C` in X or Y) emits an extra NUL-terminated origin path.
            if x == 0x52 || x == 0x43 || y == 0x52 || y == 0x43 {
                if idx < records.count { idx += 1 }
            }
            if sampled.count < maximumStatSampledDirtyPaths,
                let path = String(data: pathSlice, encoding: .utf8), !path.isEmpty
            {
                sampled.append(path)
            }
        }
        return (changed, untracked, sampled)
    }

    struct RawWorktreeRecord: Sendable, Equatable {
        var path: String
        var head: String?
        var branch: String?
        var isBare = false
        var isDetached = false
        var isLocked = false
        var isPrunable = false
    }

    static func parsePorcelainWorktrees(_ data: Data) throws -> [RawWorktreeRecord] {
        guard !data.isEmpty else { return [] }
        let tokens = data.split(separator: 0, omittingEmptySubsequences: false)
        var records: [RawWorktreeRecord] = []
        var current: RawWorktreeRecord?

        for raw in tokens {
            try Task.checkCancellation()
            if raw.isEmpty {
                if let finished = current {
                    records.append(finished)
                    current = nil
                }
                continue
            }
            guard let line = String(data: raw, encoding: .utf8) else { continue }
            if line.hasPrefix("worktree ") {
                if let finished = current { records.append(finished) }
                let path = String(line.dropFirst("worktree ".count))
                if path.hasPrefix("/") {
                    current = RawWorktreeRecord(path: path)
                } else {
                    current = nil
                }
            } else if current != nil {
                if line.hasPrefix("HEAD ") {
                    let sha = String(line.dropFirst("HEAD ".count))
                    if sha.count == 40 || sha.count == 64, sha.allSatisfy(\.isHexDigit) {
                        current?.head = sha
                    }
                } else if line.hasPrefix("branch ") {
                    let fullRef = String(line.dropFirst("branch ".count))
                    if fullRef.hasPrefix("refs/heads/") {
                        current?.branch = String(fullRef.dropFirst("refs/heads/".count))
                    } else {
                        current?.branch = fullRef
                    }
                } else if line == "bare" {
                    current?.isBare = true
                } else if line == "detached" {
                    current?.isDetached = true
                } else if line == "locked" || line.hasPrefix("locked ") {
                    current?.isLocked = true
                } else if line == "prunable" || line.hasPrefix("prunable ") {
                    current?.isPrunable = true
                }
            }
        }
        if let finished = current {
            records.append(finished)
        }
        return records
    }
}
