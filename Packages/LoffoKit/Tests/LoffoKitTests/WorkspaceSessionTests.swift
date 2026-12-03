import Foundation
import LoffoDiff
import LoffoDomain
import LoffoSyntax
import Testing

@testable import LoffoFeatures
@testable import LoffoInfrastructure

@Test func stagedDeletionWithLocalCopyKeepsBothGitStates() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let path = "kept.txt"
    let file = root.appendingPathComponent(path)
    let original = "kept content\n"
    try original.write(to: file, atomically: true, encoding: .utf8)
    try fixture.run(["add", path])
    try fixture.run(["commit", "-m", "file in HEAD"])
    try fixture.run(["rm", "--cached", "--", path])
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    for contents in [original, "new content\n"] {
        try contents.write(to: file, atomically: true, encoding: .utf8)
        let changes = try await workspace.changes(in: root)
        #expect(changes.files == [ProjectFile(path: path, changeKind: .indexDeleted)])
        let baseline = try await workspace.baseline(in: root, path: path, workingText: contents)
        #expect(baseline.before == original)
        #expect(baseline.after == contents)
    }
}

@Test func stagedRemovalStillIdentifiesIgnoredLocalCopy() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let path = "keep [1].txt"
    try "saved".write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    try "*.txt\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
    try fixture.run(["add", ".gitignore"])
    try fixture.run(["add", "-f", "--", path])
    try fixture.run(["commit", "-m", "tracked text"])
    try fixture.run(["rm", "--cached", "--", path])
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let withCopy = try await workspace.changes(in: root)
    #expect(withCopy.files == [ProjectFile(path: path, changeKind: .indexDeleted)])
    try FileManager.default.removeItem(at: root.appendingPathComponent(path))
    let removed = try await workspace.changes(in: root)
    #expect(removed.files == [ProjectFile(path: path, changeKind: .deleted)])
}

@Test func nestedProjectsWatchTheirPolicyFilesAndGitMetadata() async throws {
    let fixture = try GitFixture()
    let base = fixture.folder.url.resolvingSymlinksInPath()
    let root = base.appendingPathComponent("packages/first")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let roots = try await workspace.repositoryObservationRoots(in: root)
    #expect(roots.map(\.path) == [base.appendingPathComponent(".git").path])
    let files = Set(try await workspace.repositoryObservationFiles(in: root).map(\.path))
    for folder in [base, base.appendingPathComponent("packages")] {
        #expect(files.contains(folder.appendingPathComponent(".gitattributes").path))
        #expect(files.contains(folder.appendingPathComponent(".gitignore").path))
    }
}

@Test @MainActor func previewCacheSeparatesConcurrentSessionsAtAReplacedPath() throws {
    let url = URL(fileURLWithPath: "/project")
    let old = OpenedWorkspaceRoot(url: url, identity: .init(device: 1, inode: 1))
    let replacement = OpenedWorkspaceRoot(url: url, identity: .init(device: 1, inode: 2))
    let cache = PreviewCache()
    cache.acquire(workspace: old)
    cache.acquire(workspace: replacement)
    defer {
        cache.release(workspace: old)
        cache.release(workspace: replacement)
    }
    let generation = try #require(cache.generation(for: old))
    cache.insert(
        CodePresentation(text: "old", estimatedCacheBytes: 10), workspace: old,
        path: "source.swift", comparison: false, expanded: false, version: 1, generation: generation)
    #expect(
        cache.value(workspace: replacement, path: "source.swift", comparison: false, expanded: false) == nil)
    #expect(
        cache.value(workspace: old, path: "source.swift", comparison: false, expanded: false)?.text == "old")
}

private actor SessionWorkspace: TestWorkspaceReading {
    var scans = 0
    var historyCalls = 0
    var rejectChanges = false
    let paths = ["a.swift", "b.swift"]
    func failChanges() { rejectChanges = true }
    func files(in root: URL) async throws -> FileListing {
        scans += 1
        return FileListing(files: paths.map { ProjectFile(path: $0) }, isLimited: false, usesGitIgnore: true)
    }
    func changes(in root: URL) async throws -> FileListing {
        scans += 1
        if rejectChanges { throw WorkspaceFailure.unavailable("Changes failed") }
        return FileListing(
            files: paths.map { ProjectFile(path: $0, changeKind: .modified) },
            isLimited: false, usesGitIgnore: true, revision: "revision")
    }
    func repositoryObservationRoots(in root: URL) async throws -> [URL] {
        [root.deletingLastPathComponent()]
    }
    func history(in root: URL, path: String) async throws -> [FileCommit] {
        historyCalls += 1
        return [.init(id: "a", subject: root.lastPathComponent + "/" + path, committedAt: .distantPast)]
    }
    func repositoryHistory(in root: URL, revision: String?, offset: Int, limit: Int) async throws
        -> RepositoryHistoryPage
    {
        .init(
            revision: "revision", commits: [.init(id: "a", subject: "graph", committedAt: .distantPast)],
            nextOffset: 1, hasMore: false)
    }
    func read(_ url: URL) async throws -> TextSnapshot {
        .init(url: url, version: 1, text: "new\n")
    }
    func baseline(in root: URL, path: String, workingText: String) async throws -> ComparisonInput {
        .init(before: "old\n", after: workingText, label: "HEAD", revision: "revision")
    }
}

@MainActor private final class SessionLease: TestObservationLease {
    private(set) var isActive = true
    func cancel() { isActive = false }
}
@MainActor private final class SessionEvents: TestFileObserving {
    private var listeners: [String: [@MainActor @Sendable (WorkspaceChange) -> Void]] = [:]
    func observe(_ url: URL, onChange: @escaping @MainActor @Sendable () -> Void) -> any ObservationLease {
        SessionLease()
    }
    func observeWorkspaceChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void
    ) async -> any ObservationLease {
        let lease = SessionLease()
        listeners[url.path, default: []].append { change in if lease.isActive { onChange(change) } }
        return lease
    }
    func send(_ root: URL, _ change: WorkspaceChange) {
        for notify in listeners[root.path] ?? [] { notify(change) }
    }
}

@Test @MainActor func fileHistoryLoadsOnlyOnDemandAndRevokesBeforeOpeningAnotherProject() async throws {
    let fixture = SessionWorkspace()
    let model = WorkspaceModel(
        workspace: fixture, syntax: TreeSyntax(), diff: LineDiff(), observer: SessionEvents())
    defer { model.close() }
    await model.open(URL(fileURLWithPath: "/projectA", isDirectory: true))
    model.select("a.swift")
    for _ in 0..<500 where model.isUpdating || model.isRefreshingFiles {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await fixture.historyCalls == 0)
    model.setFileHistoryPresented(true)
    for _ in 0..<500 where model.history.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(model.history.first?.subject == "projectA/a.swift")
    await model.open(URL(fileURLWithPath: "/projectB", isDirectory: true))
    #expect(model.selected == nil && model.history.isEmpty && model.historyError == nil)
}

@Test @MainActor func repositoryGraphSurvivesUnavailableWorkingTreeComparison() async throws {
    let fixture = SessionWorkspace()
    await fixture.failChanges()
    let model = WorkspaceModel(
        workspace: fixture, syntax: TreeSyntax(), diff: LineDiff(), observer: SessionEvents())
    defer { model.close() }
    await model.open(URL(fileURLWithPath: "/project", isDirectory: true))
    model.setDiff(true)
    for _ in 0..<500 where model.changesError == nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(model.changesError != nil)
    model.setGitLogPresented(true)
    for _ in 0..<500 where model.repositoryHistory.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(model.repositoryHistory.first?.subject == "graph")
    #expect(model.repositoryHistoryError == nil)
}

@Test @MainActor func siblingSaveSkipsFiveNestedProjectsButAncestorPolicyRescansEach() async throws {
    let service = SessionWorkspace()
    let events = SessionEvents()
    let root = URL(fileURLWithPath: "/worktree", isDirectory: true)
    var windows: [WorkspaceModel] = []
    defer {
        for window in windows {
            window.close()
        }
    }
    for i in 0..<5 {
        let model = WorkspaceModel(
            workspace: service, syntax: TreeSyntax(), diff: LineDiff(), observer: events)
        await model.open(root.appendingPathComponent("p" + String(i), isDirectory: true))
        windows.append(model)
    }
    for _ in 0..<500 where windows.contains(where: { $0.isRefreshingFiles }) {
        try await Task.sleep(for: .milliseconds(5))
    }
    let baseline = await service.scans
    #expect(baseline == 10)
    let sibling = root.appendingPathComponent("p6/main.swift")
    events.send(root, .fileContents([sibling]))
    events.send(root, .fileStructure([sibling]))
    #expect(windows.allSatisfy { !$0.isRefreshingFiles })
    #expect(await service.scans == baseline)
    events.send(root, .fileContents([root.appendingPathComponent(".gitattributes")]))
    for _ in 0..<500 where windows.contains(where: { $0.isRefreshingFiles }) {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await service.scans == baseline + 10)
}

@Test @MainActor func reviewingSeveralFilesInvalidatesOnlyTheChangedVersion() async throws {
    let service = SessionWorkspace()
    let events = SessionEvents()
    let root = URL(fileURLWithPath: "/worktree/pkg", isDirectory: true)
    let model = WorkspaceModel(workspace: service, syntax: TreeSyntax(), diff: LineDiff(), observer: events)
    defer { model.close() }
    await model.open(root)
    model.setDiff(true)
    for path in ["a.swift", "b.swift"] {
        model.select(path)
        for _ in 0..<500 where !model.canReview { try await Task.sleep(for: .milliseconds(5)) }
        try #require(model.canReview)
        model.markReviewed()
    }
    #expect(model.isReviewed("a.swift") && model.isReviewed("b.swift"))
    events.send(root, .fileStructure([root.appendingPathComponent("a.swift")]))
    #expect(!model.isReviewed("a.swift"))
    #expect(model.isReviewed("b.swift"))
    events.send(root, .rescan)
    #expect(!model.isReviewed("b.swift"))
}
