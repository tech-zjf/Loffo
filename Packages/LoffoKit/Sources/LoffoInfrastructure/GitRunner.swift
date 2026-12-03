import Foundation
import LoffoDocument
import LoffoDomain
import os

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

    init(candidates: [URL], environment: [String: String]? = nil) {
        selection = ExecutableSelection(candidates: candidates)
        environmentOverride = environment
        timeoutNanoseconds = IsolatedGitProcess.defaultTimeoutNanoseconds
    }

    public func run(_ arguments: [String], at root: URL, limit: Int = 4 * 1024 * 1024) async throws
        -> CommandOutput
    {
        try await execute(["--literal-pathspecs"] + arguments, at: root, limit: limit)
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

    func compareWorktree(at root: URL, revision: String) async throws -> CommandOutput {
        async let paths = run(GitChangeContext.paths, at: root, limit: 64 * 1_024)
        async let settings = run(GitChangeContext.config, at: root, limit: 16 * 1_024)
        let context = try await GitChangeContext(paths: paths, settings: settings, revision: revision)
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

    func isAvailable() async throws -> Bool {
        try Task.checkCancellation()
        let executable = await selection.resolve(using: work, environment: processEnvironment)
        try Task.checkCancellation()
        return executable != nil
    }

    private func execute(
        _ arguments: [String], at root: URL, limit: Int, comparison: GitChangeContext? = nil
    ) async throws -> CommandOutput {
        let processEnvironment = processEnvironment
        try Task.checkCancellation()
        let candidate = await selection.resolve(using: work, environment: processEnvironment)
        try Task.checkCancellation()
        guard let executable = candidate else {
            throw WorkspaceFailure.unavailable("Git is unavailable for this folder.")
        }
        let timeoutNanoseconds = timeoutNanoseconds
        let cancellation = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await work.run {
                if cancellation.withLock({ $0 }) { throw CancellationError() }
                let processArguments =
                    [
                        "--no-lazy-fetch", "--no-pager", "--no-optional-locks", "-c",
                        "core.fsmonitor=false", "-c", "color.ui=false",
                    ] + (comparison?.arguments ?? []) + arguments
                let launch = { (overrides: [String: String]) in
                    try IsolatedGitProcess.run(
                        executable: executable, root: root, arguments: processArguments,
                        environment: processEnvironment.merging(overrides) { _, value in value },
                        limit: limit, timeoutNanoseconds: timeoutNanoseconds,
                        isCancelled: { cancellation.withLock { $0 } })
                }
                if let comparison { return try comparison.withEnvironment(launch) }
                return try launch([:])
            }
        } onCancel: {
            cancellation.withLock { $0 = true }
        }
    }
}

private actor ExecutableSelection {
    private enum State {
        case candidates([URL])
        case resolving(Task<URL?, Never>)
        case resolved(URL?)
    }
    private var state: State

    init(executable: URL) { state = .resolved(executable) }
    init(candidates: [URL]) { state = .candidates(candidates) }

    func resolve(using work: BoundedIO, environment: [String: String]) async -> URL? {
        let pending: Task<URL?, Never>
        switch state {
        case .resolved(let executable): return executable
        case .resolving(let task): pending = task
        case .candidates(let candidates):
            pending = Task {
                for candidate in candidates {
                    let output = try? await work.run { () -> CommandOutput? in
                        guard FileManager.default.isExecutableFile(atPath: candidate.path) else { return nil }
                        return try IsolatedGitProcess.run(
                            executable: candidate, root: URL(fileURLWithPath: "/", isDirectory: true),
                            arguments: ["--no-lazy-fetch", "--version"], environment: environment,
                            limit: 1_024, timeoutNanoseconds: 750_000_000, isCancelled: { false })
                    }
                    if let output, output.status == 0,
                        String(decoding: output.data, as: UTF8.self).hasPrefix("git version ")
                    {
                        return candidate
                    }
                }
                return nil
            }
            state = .resolving(pending)
        }
        let executable = await pending.value
        state = .resolved(executable)
        return executable
    }
}
