import Darwin
import Foundation
import LoffoDocument
import LoffoDomain

public struct CommandOutput: Sendable {
    public let status: Int32
    public let data: Data
    public let error: String
}

/// Small, bounded plumbing commands only. Both output streams are drained concurrently.
/// Work runs on a dedicated two-operation queue, never on the UI/cooperative executor.
public final class GitRunner: Sendable {
    private let selection: ExecutableSelection
    private let environmentOverride: [String: String]?
    private let timeoutNanoseconds: UInt64
    private let work = BoundedIO(concurrency: 2)
    private static let baseArguments = [
        "--no-lazy-fetch", "--no-pager", "--no-optional-locks", "-c",
        "core.fsmonitor=false", "-c", "color.ui=false",
    ]

    // Application composition uses candidates. A pinned runner keeps process-level tests able to
    // exercise an individual command without inserting a separate probe ahead of it.
    public convenience init(executable: URL) {
        self.init(executable: executable, environment: nil)
    }
    init(
        executable: URL, environment: [String: String]?,
        timeoutNanoseconds: UInt64 = IsolatedGitProcess.defaultTimeoutNanoseconds
    ) {
        selection = ExecutableSelection(executable: executable)
        environmentOverride = environment
        self.timeoutNanoseconds = timeoutNanoseconds
    }

    init(
        candidates: [URL], environment: [String: String]? = nil,
        probeTimeoutNanoseconds: UInt64 = 750_000_000
    ) {
        selection = ExecutableSelection(
            candidates: candidates, probeTimeoutNanoseconds: probeTimeoutNanoseconds)
        environmentOverride = environment
        timeoutNanoseconds = IsolatedGitProcess.defaultTimeoutNanoseconds
    }

    public func run(_ arguments: [String], at root: URL, limit: Int = 4 * 1024 * 1024) async throws
        -> CommandOutput
    {
        try await execute(["--literal-pathspecs"] + arguments, at: root, limit: limit)
    }

    /// Literal inclusion alone would also match descendants on the directory side of a type change.
    func singleFilePatch(_ comparison: [String], path: String, at root: URL) async throws -> CommandOutput {
        try await execute(
            comparison + [
                "-p", "--unified=3", "--", ":(top,literal)" + path, ":(top,exclude,literal)" + path + "/",
            ],
            at: root, limit: 256 * 1024)
    }

    /// Supplies a bounded request to read-only Git plumbing such as `cat-file --batch-command`.
    func run(_ arguments: [String], at root: URL, limit: Int, input: GitProcessInput) async throws
        -> CommandOutput
    {
        try await execute(["--literal-pathspecs"] + arguments, at: root, limit: limit, input: input)
    }

    func metadataStamp(at url: URL) async throws -> StagingSnapshot.IndexStamp? {
        try await work.run { try Self.fileStamp(at: url, resolvingSymbolicLinks: true) }
    }

    private static func fileStamp(at url: URL, resolvingSymbolicLinks: Bool) throws
        -> StagingSnapshot.IndexStamp?
    {
        var info = stat()
        let result = resolvingSymbolicLinks ? stat(url.path, &info) : lstat(url.path, &info)
        guard result == 0 else {
            if errno == ENOENT { return nil }
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        return StagingSnapshot.IndexStamp(
            identity: WorkspaceRootIdentity(device: UInt64(info.st_dev), inode: info.st_ino),
            bytes: info.st_size,
            modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanos: info.st_mtimespec.tv_nsec,
            changedSeconds: info.st_ctimespec.tv_sec, changedNanos: info.st_ctimespec.tv_nsec)
    }

    /// Runs an index-only mutation from a pinned git directory. The callback is invoked only after
    /// this Git process is verified as the writer of `index.lock`; it must revalidate the confirmed
    /// preimage and return the complete NUL-terminated `--index-info` record.
    func updatePinnedIndex(
        in repository: PinnedGitRepositoryDirectories,
        expectedIndexStamp: StagingSnapshot.IndexStamp?,
        onFirstWrite: @escaping @Sendable () -> Void = {},
        recordAfterLock: @escaping @Sendable (pid_t, URL) throws -> Data
    ) async throws -> CommandOutput {
        try Task.checkCancellation()
        let environment = processEnvironment.merging([
            "GIT_DIR": ".",
            "GIT_COMMON_DIR": repository.commonDirectory.aliasURL.path,
            "GIT_INDEX_FILE": repository.gitDirectory.aliasURL.appendingPathComponent("index").path,
        ]) { _, value in value }
        let executable = try await resolvedExecutable(environment: environment)
        let timeoutNanoseconds = timeoutNanoseconds
        return try await work.runFinishingCancellable { isCancelled in
            _ = repository.worktree.identity
            let gitDirectory = repository.gitDirectory
            let indexURL = gitDirectory.aliasURL.appendingPathComponent("index")
            guard try Self.fileStamp(at: indexURL, resolvingSymbolicLinks: false) == expectedIndexStamp else {
                throw WorkspaceFailure.stagingChanged
            }
            let lockURL = gitDirectory.aliasURL.appendingPathComponent("index.lock")
            let input = GitProcessInput(
                waitingForLockAt: lockURL, onFirstWrite: onFirstWrite
            ) { processID, lockedPath in
                guard GitIndexLockOwnership.inspect(processID: processID, lockURL: lockedPath) == .owned
                else {
                    throw WorkspaceFailure.unavailable("Git index lock ownership could not be verified.")
                }
                guard try Self.fileStamp(at: indexURL, resolvingSymbolicLinks: false) == expectedIndexStamp
                else {
                    throw WorkspaceFailure.stagingChanged
                }
                return try recordAfterLock(processID, lockedPath)
            }
            return try IsolatedGitProcess.run(
                executable: executable, root: gitDirectory.aliasURL,
                arguments: Self.baseArguments + ["update-index", "-z", "--index-info"],
                environment: environment, limit: 64 * 1_024, input: input,
                timeoutNanoseconds: timeoutNanoseconds, isCancelled: isCancelled)
        }
    }

    /// Runs an index-only mutation from a pinned git directory. The callback is invoked only after
    /// this Git process is verified as the writer of `index.lock`; it must revalidate the confirmed
    /// preimage and return the complete NUL-terminated `--index-info` record.
    func updatePinnedIndex(
        in repository: PinnedGitRepositoryDirectories,
        onFirstWrite: @escaping @Sendable () -> Void = {},
        recordAfterLock: @escaping @Sendable (pid_t, URL) throws -> Data
    ) async throws -> CommandOutput {
        try Task.checkCancellation()
        let environment = processEnvironment.merging([
            "GIT_DIR": ".",
            "GIT_COMMON_DIR": repository.commonDirectory.aliasURL.path,
            "GIT_INDEX_FILE": repository.gitDirectory.aliasURL.appendingPathComponent("index").path,
        ]) { _, value in value }
        let executable = try await resolvedExecutable(environment: environment)
        let timeoutNanoseconds = timeoutNanoseconds
        return try await work.runFinishingCancellable { isCancelled in
            _ = repository.worktree.identity
            let gitDirectory = repository.gitDirectory
            let lockURL = gitDirectory.aliasURL.appendingPathComponent("index.lock")
            let input = GitProcessInput(
                waitingForLockAt: lockURL, onFirstWrite: onFirstWrite
            ) { processID, lockedPath in
                guard GitIndexLockOwnership.inspect(processID: processID, lockURL: lockedPath) == .owned
                else {
                    throw WorkspaceFailure.unavailable("Git index lock ownership could not be verified.")
                }
                return try recordAfterLock(processID, lockedPath)
            }
            return try IsolatedGitProcess.run(
                executable: executable, root: gitDirectory.aliasURL,
                arguments: Self.baseArguments + ["update-index", "-z", "--index-info"],
                environment: environment, limit: 64 * 1_024, input: input,
                timeoutNanoseconds: timeoutNanoseconds, isCancelled: isCancelled)
        }
    }

    enum ChangeScope {
        case readable, filtered

        var pathspecs: [String] {
            // Git evaluates these fixed attribute expressions in the worktree, even when comparing HEAD.
            switch self {
            case .readable: [":(attr:!filter)", ":(attr:-filter)"]
            case .filtered: [".", ":(exclude,attr:!filter)", ":(exclude,attr:-filter)"]
            }
        }
    }

    func listChanges(_ arguments: [String], in scope: ChangeScope, at root: URL) async throws
        -> CommandOutput
    {
        try await execute(arguments + ["--"] + scope.pathspecs, at: root, limit: 4 * 1024 * 1024)
    }

    private func changeContext(at root: URL, capturedCommit: String?) async throws -> GitChangeContext {
        async let paths = run(GitChangeContext.paths, at: root, limit: 64 * 1_024)
        async let settings = run(GitChangeContext.config, at: root, limit: 16 * 1_024)
        return try await GitChangeContext(paths: paths, settings: settings, capturedCommit: capturedCommit)
    }

    /// Records use repository-relative path bytes, including for an opened subdirectory.
    /// Every command in this capture uses the same private HEAD/index pair.
    func stagingListing(at root: URL, capturedCommit: String?) async throws -> StagingListing {
        let context = try await changeContext(at: root, capturedCommit: capturedCommit)
        return try await withGit(at: root, comparison: context) { run, isCancelled in
            let limit = 4 * 1_024 * 1_024
            let status = try run(
                [
                    "status", "--porcelain=v2", "-z", "--untracked-files=all", "--renames",
                    "--ignore-submodules=dirty", "--",
                ] + ChangeScope.readable.pathspecs, limit)
            let excluded = try run(
                [
                    "ls-files", "--cached", "--others", "--exclude-standard", "-z", "--",
                ] + ChangeScope.filtered.pathspecs, limit)
            guard status.status == 0, excluded.status == 0 else {
                throw WorkspaceFailure.unavailable("Changed files could not be listed.")
            }
            var hasFilteredPaths = !excluded.data.isEmpty
            if let capturedCommit, !hasFilteredPaths {
                // A staged deletion can leave a filtered path solely in the captured commit.
                let deleted = try run(
                    [
                        "diff-index", "--cached", "--quiet", "--no-ext-diff", "--no-textconv", "--no-renames",
                        capturedCommit, "--",
                    ] + ChangeScope.filtered.pathspecs, limit)
                guard deleted.status == 0 || deleted.status == 1 else {
                    throw WorkspaceFailure.unavailable("Changed files could not be listed.")
                }
                hasFilteredPaths = deleted.status == 1
            }
            let records = try GitStagingRecords.decode(
                status.data, objectIDLength: context.objectIDLength, isCancelled: isCancelled)
            return StagingListing(records: records, hasFilteredPaths: hasFilteredPaths)
        }
    }

    /// Validate just the selected row and both ends of a rename. Literal pathspecs keep punctuation
    /// in a file name from widening the query; the caller applies the selected side's attribute policy.
    func matchesStagingRecord(
        _ record: StagingRecord, paths: [String], at root: URL, capturedCommit: String?
    ) async throws -> Bool {
        let context = try await changeContext(at: root, capturedCommit: capturedCommit)
        let arguments =
            [
                "--literal-pathspecs", "status", "--porcelain=v2", "-z", "--untracked-files=all",
                "--renames", "--ignore-submodules=dirty", "--",
            ] + paths
        let result = try await execute(arguments, at: root, limit: 4 * 1_024 * 1_024, comparison: context)
        guard result.status == 0 else {
            throw WorkspaceFailure.unavailable("Changed files could not be listed.")
        }
        return try GitStagingRecords.decode(result.data, objectIDLength: context.objectIDLength).contains(
            record)
    }

    func compareWorktree(at root: URL, revision: String) async throws -> CommandOutput {
        let context = try await changeContext(at: root, capturedCommit: revision)
        let arguments =
            [
                "diff", "--raw", "--no-renames", "--no-ext-diff", "--no-textconv", "--relative",
                "--ignore-submodules=dirty", "-z", revision, "--",
            ] + ChangeScope.readable.pathspecs
        return try await execute(arguments, at: root, limit: 4 * 1_024 * 1_024, comparison: context)
    }

    private var processEnvironment: [String: String] {
        let inheritedEnvironment = environmentOverride ?? ProcessInfo.processInfo.environment
        var environment = inheritedEnvironment.filter { !$0.key.hasPrefix("GIT_") }
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_NO_REPLACE_OBJECTS"] = "1"
        environment["LC_ALL"] = "C"
        return environment
    }

    func isAvailable(recheckIfMissing: Bool = false) async throws -> Bool {
        try Task.checkCancellation()
        let executable = try await selection.resolve(
            using: work, environment: processEnvironment, recheckIfMissing: recheckIfMissing)
        try Task.checkCancellation()
        return executable != nil
    }

    private func execute(
        _ arguments: [String], at root: URL, limit: Int, comparison: GitChangeContext? = nil,
        input: GitProcessInput? = nil
    ) async throws -> CommandOutput {
        try await withGit(at: root, comparison: comparison, input: input) { run, _ in
            try run(arguments, limit)
        }
    }

    private func withGit<T: Sendable>(
        at root: URL, comparison: GitChangeContext?, input: GitProcessInput? = nil,
        operation:
            @escaping @Sendable (([String], Int) throws -> CommandOutput, @Sendable () -> Bool) throws -> T
    ) async throws -> T {
        let processEnvironment = processEnvironment
        try Task.checkCancellation()
        let executable = try await resolvedExecutable(environment: processEnvironment)
        let timeoutNanoseconds = timeoutNanoseconds
        return try await work.runCancellable { isCancelled in
            let prefix = Self.baseArguments + (comparison?.arguments ?? [])
            func launch(_ overrides: [String: String]) throws -> T {
                let environment = processEnvironment.merging(overrides) { _, value in value }
                return try operation(
                    { arguments, limit in
                        if isCancelled() { throw CancellationError() }
                        return try IsolatedGitProcess.run(
                            executable: executable, root: root, arguments: prefix + arguments,
                            environment: environment, limit: limit, input: input,
                            timeoutNanoseconds: timeoutNanoseconds,
                            isCancelled: isCancelled)
                    }, isCancelled)
            }
            if let comparison { return try comparison.withEnvironment(launch) }
            return try launch([:])
        }
    }

    private func resolvedExecutable(environment: [String: String]) async throws -> URL {
        let candidate = try await selection.resolve(using: work, environment: environment)
        try Task.checkCancellation()
        guard let candidate else { throw WorkspaceFailure.gitUnavailable }
        return candidate
    }

}

private actor ExecutableSelection {
    private enum State {
        case unresolved
        case resolving(Task<URL?, any Error>)
        case resolved(URL?)
    }
    private var state: State
    private let candidates: [URL]
    private let probeTimeoutNanoseconds: UInt64

    init(executable: URL) {
        candidates = [executable]
        probeTimeoutNanoseconds = 750_000_000
        state = .resolved(executable)
    }

    init(candidates: [URL], probeTimeoutNanoseconds: UInt64) {
        self.candidates = candidates
        self.probeTimeoutNanoseconds = probeTimeoutNanoseconds
        state = .unresolved
    }

    func resolve(using work: BoundedIO, environment: [String: String], recheckIfMissing: Bool = false)
        async throws -> URL?
    {
        if recheckIfMissing, case .resolved(nil) = state { state = .unresolved }
        switch state {
        case .resolved(let executable): return executable
        case .resolving(let task): return try await task.value
        case .unresolved:
            let probeTimeoutNanoseconds = self.probeTimeoutNanoseconds
            let pending = Task<URL?, any Error> {
                for candidate in candidates {
                    let output = try await work.run { () -> CommandOutput? in
                        guard FileManager.default.isExecutableFile(atPath: candidate.path) else { return nil }
                        return try IsolatedGitProcess.run(
                            executable: candidate, root: URL(fileURLWithPath: "/", isDirectory: true),
                            arguments: ["--no-lazy-fetch", "--version"], environment: environment,
                            limit: 1_024, timeoutNanoseconds: probeTimeoutNanoseconds,
                            isCancelled: { false })
                    }
                    if let output, output.status == 0,
                        String(decoding: output.data, as: UTF8.self).hasPrefix("git version ")
                    {
                        state = .resolved(candidate)
                        return candidate
                    }
                }
                state = .resolved(nil)
                return nil
            }
            state = .resolving(pending)
            do {
                return try await pending.value
            } catch {
                state = .unresolved
                throw error
            }
        }
    }
}
