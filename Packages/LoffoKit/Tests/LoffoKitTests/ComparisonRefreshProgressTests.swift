import Combine
import Foundation
import LoffoDiff
import LoffoDomain
import LoffoSyntax
import Testing

@testable import LoffoFeatures
@testable import LoffoInfrastructure

@Test @MainActor func capturedDiffPublishesWhileOrdinaryWritesKeepTheLatestWorkPending() async throws {
    let fixture = try await ComparisonRefreshFixture()
    defer { fixture.close() }
    try await fixture.startComparison()

    let model = fixture.model
    let diff = fixture.diff
    try await fixture.waitUntilCaptured()

    var publications: [String] = []
    let subscription = model.$presentation.sink { presentation in
        if let newText = presentation?.diff?.lines.filter({ $0.kind == .added }).map(\.text).joined() {
            publications.append(newText)
        }
    }
    defer { subscription.cancel() }
    try fixture.write("let value = 2\n")
    try fixture.observer.sendFile(.contents, for: fixture.file)
    try fixture.write(fixture.latest)
    try fixture.observer.sendFile(.contents, for: fixture.file)
    await diff.release(after: fixture.captured)

    for _ in 0..<500 where !(await diff.started(after: fixture.latest)) {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(await diff.started(after: fixture.latest))
    #expect(publications == [fixture.captured])
    let removedText = model.presentation?.diff?.lines.filter { $0.kind == .removed }.map(\.text).joined()
    #expect(removedText == fixture.base)
    #expect(model.isUpdating)
    #expect(!model.canReviewAfterUnifiedDraw)
    model.markReviewed()
    #expect(!model.reviewed)
    let scope = try #require(model.previewWorkspace)
    let revision = try await fixture.git(["rev-parse", "HEAD"])
    let cached = fixture.previews.value(
        workspace: scope, path: "sample.swift", comparison: true,
        comparisonRevision: revision, expanded: false)
    #expect(cached == nil)
    #expect(await diff.inputs.map(\.after) == [fixture.captured, fixture.latest])

    await diff.release(after: fixture.latest)
    for _ in 0..<500 where !model.canReviewAfterUnifiedDraw || publications.last != fixture.latest {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.canReviewAfterUnifiedDraw)
    #expect(publications.last == fixture.latest)
    #expect(!model.isUpdating)
    #expect(model.error == nil)
}

@Test @MainActor func repositoryValidationRejectsAnObsoleteDiffAfterARealHeadChange() async throws {
    let fixture = try await ComparisonRefreshFixture()
    defer { fixture.close() }
    try await fixture.startComparison()

    let model = fixture.model
    let diff = fixture.diff
    try await fixture.waitUntilCaptured()

    var publications: [String] = []
    let subscription = model.$presentation.sink { presentation in
        if let newText = presentation?.diff?.lines.filter({ $0.kind == .added }).map(\.text).joined() {
            publications.append(newText)
        }
    }
    defer { subscription.cancel() }
    let newBase = "let value = 7\n"
    try fixture.write(newBase)
    try await fixture.commit("updated HEAD")
    let head = try await fixture.git(["rev-parse", "HEAD"])
    try fixture.write(fixture.latest)
    try fixture.observer.sendRepositoryChange(for: fixture.root)
    // The old provider may return a complete result even if cancellation has already arrived.
    await diff.release(after: fixture.captured)

    for _ in 0..<500 where !(await diff.started(after: fixture.latest, before: newBase)) {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(await diff.started(after: fixture.latest, before: newBase))
    #expect(publications.isEmpty)
    #expect(!model.canReviewAfterUnifiedDraw)
    await diff.release(after: fixture.latest)
    for _ in 0..<500 where !model.canReviewAfterUnifiedDraw || publications.last != fixture.latest {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.canReviewAfterUnifiedDraw)
    #expect(model.baselineLabel == String(head.prefix(7)))
    #expect(!publications.contains(fixture.captured))
    #expect(publications.last == fixture.latest)
    #expect(model.presentation?.diff?.lines.filter { $0.kind == .removed }.map(\.text).joined() == newBase)
}

@Test @MainActor func repositoryValidationRejectsAnObsoleteDiffAfterAGitAttributeChange() async throws {
    let fixture = try await ComparisonRefreshFixture()
    defer { fixture.close() }
    try await fixture.startComparison()
    try await fixture.waitUntilCaptured()

    let model = fixture.model
    var publishedDiff = false
    let subscription = model.$presentation.sink { presentation in
        if presentation?.diff != nil { publishedDiff = true }
    }
    defer { subscription.cancel() }

    let head = try await fixture.git(["rev-parse", "HEAD"])
    let info = fixture.root.appendingPathComponent(".git/info", isDirectory: true)
    try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
    try "sample.swift -diff\n".write(
        to: info.appendingPathComponent("attributes"), atomically: true, encoding: .utf8)
    try fixture.observer.sendRepositoryChange(for: fixture.root)
    await fixture.diff.release(after: fixture.captured)

    for _ in 0..<500 where model.error == nil || model.isUpdating || model.isRefreshingFiles {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(try await fixture.git(["rev-parse", "HEAD"]) == head)
    #expect(!publishedDiff)
    #expect(model.presentation == nil)
    #expect(!model.canReviewAfterUnifiedDraw)
    #expect(model.error == WorkspaceFailure.binary.localizedDescription)
}

private actor ComparisonResultBarrier: TestDiffComputing {
    struct Input: Sendable {
        let before: String
        let after: String
    }

    private let worker = LineDiff()
    private var released: Set<String> = []
    private var isOpen = false
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private(set) var inputs: [Input] = []

    func compare(before: String, after: String) async throws -> DiffResult {
        let result = try await worker.compare(before: before, after: after)
        inputs.append(Input(before: before, after: after))
        if !isOpen, !released.contains(after) {
            await withCheckedContinuation { waiters[after, default: []].append($0) }
        }
        return result
    }

    func started(after: String, before: String? = nil) -> Bool {
        inputs.contains { $0.after == after && (before == nil || $0.before == before) }
    }

    func release(after: String) {
        released.insert(after)
        for waiter in waiters.removeValue(forKey: after) ?? [] { waiter.resume() }
    }

    func releaseAll() {
        isOpen = true
        for waiters in waiters.values {
            for waiter in waiters { waiter.resume() }
        }
        waiters.removeAll()
    }
}

@MainActor private final class ComparisonTestObserver: TestFileObserving {
    private var selected: [String: @MainActor @Sendable (ObservedFileChange) -> Void] = [:]
    private var repository: [String: @MainActor @Sendable (WorkspaceChange) -> Void] = [:]

    func observe(_ url: URL, onChange: @escaping @MainActor @Sendable () -> Void) -> any ObservationLease {
        ActiveLease()
    }

    func observeFileChanges(
        _ url: URL,
        onChange: @escaping @MainActor @Sendable (ObservedFileChange) -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) -> any ObservationLease {
        selected[url.path] = onChange
        return ActiveLease()
    }

    func observeWorkspaceChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void
    ) async -> any ObservationLease {
        repository[url.path] = onChange
        return ActiveLease()
    }

    func sendFile(_ change: ObservedFileChange, for url: URL) throws {
        let callback = try #require(selected[url.path])
        callback(change)
    }

    func sendRepositoryChange(for url: URL) throws {
        let callback = try #require(repository[url.path])
        callback(.rescan)
    }

    private final class ActiveLease: TestObservationLease {
        private(set) var isActive = true
        func cancel() { isActive = false }
    }
}

@MainActor private struct ComparisonRefreshFixture {
    private let folder: TemporaryFolder
    let root: URL
    let file: URL
    let base = "let value = 0\n"
    let captured = "let value = 1\n"
    let latest = "let value = 3\n"
    let model: WorkspaceModel
    let diff: ComparisonResultBarrier
    let observer: ComparisonTestObserver
    let previews: PreviewCache
    private let runner: GitRunner

    init() async throws {
        let folder = try TemporaryFolder()
        self.folder = folder
        let home = folder.url.resolvingSymlinksInPath()
        root = home.appendingPathComponent("worktree", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        file = root.appendingPathComponent("sample.swift")
        let candidates = [
            ProcessInfo.processInfo.environment["LOFFO_GIT_EXECUTABLE"],
            "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
            "/Library/Developer/CommandLineTools/usr/bin/git", "/opt/homebrew/bin/git",
        ].compactMap { $0 }
        let path = try #require(candidates.first { FileManager.default.isExecutableFile(atPath: $0) })
        let executable = URL(fileURLWithPath: path)
        let environment = ["HOME": home.path, "XDG_CONFIG_HOME": home.appendingPathComponent("config").path]
        runner = GitRunner(executable: executable, environment: environment)
        observer = ComparisonTestObserver()
        diff = ComparisonResultBarrier()
        previews = PreviewCache()
        model = WorkspaceModel(
            workspace: LocalWorkspace(gitExecutable: executable, environment: environment),
            syntax: TreeSyntax(), diff: diff, observer: observer, previews: previews)
        _ = try await git(["init", "--template="])
        try write(base)
        try await commit("initial HEAD")
        try write(captured)
    }

    func git(_ arguments: [String]) async throws -> String {
        let output = try await runner.run(arguments, at: root)
        try #require(output.status == 0, Comment(rawValue: output.error))
        return String(decoding: output.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func commit(_ message: String) async throws {
        _ = try await git(["add", "sample.swift"])
        _ = try await git([
            "-c", "user.name=Loffo Test", "-c", "user.email=test@example.invalid", "commit", "-m", message,
        ])
    }

    func write(_ text: String) throws {
        try text.write(to: file, atomically: false, encoding: .utf8)
    }

    func startComparison() async throws {
        await model.open(root)
        model.setDiff(true)
        for _ in 0..<500 where model.changesIndicator != .count(1) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.changesIndicator == .count(1))
        model.select("sample.swift")
    }

    func waitUntilCaptured() async throws {
        for _ in 0..<500 where !(await diff.started(after: captured)) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await diff.started(after: captured))
    }

    func close() {
        model.close()
        let diff = diff
        Task { await diff.releaseAll() }
    }
}
