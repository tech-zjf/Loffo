import Combine
import Foundation
import LoffoDiff
import LoffoDomain
import LoffoSyntax
import Testing
import os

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
    private var holdFileHistory = false
    private var heldFileHistory: CheckedContinuation<[FileCommit], Never>?
    private var holdRepositoryHistory = false
    private var heldRepositoryHistory: CheckedContinuation<RepositoryHistoryPage, Never>?
    private var repositoryHistoryIsLimited = false
    let paths = ["a.swift", "b.swift"]
    func failChanges() { rejectChanges = true }
    func pauseFileHistory() { holdFileHistory = true }
    func pauseRepositoryHistory() { holdRepositoryHistory = true }
    var isWaitingForFileHistory: Bool { heldFileHistory != nil }
    var isWaitingForRepositoryHistory: Bool { heldRepositoryHistory != nil }
    func releaseFileHistory() {
        heldFileHistory?.resume(returning: [
            .init(id: "stale-file", subject: "stale", committedAt: .distantPast)
        ])
        heldFileHistory = nil
    }
    func releaseRepositoryHistory() {
        heldRepositoryHistory?.resume(
            returning: .init(
                revision: "revision",
                commits: [.init(id: "stale-repository", subject: "stale", committedAt: .distantPast)],
                nextOffset: 1, hasMore: false))
        heldRepositoryHistory = nil
    }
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
        if holdFileHistory {
            return await withCheckedContinuation { heldFileHistory = $0 }
        }
        return [.init(id: "a", subject: root.lastPathComponent + "/" + path, committedAt: .distantPast)]
    }
    func repositoryHistory(in root: URL, revision: String?, offset: Int, limit: Int) async throws
        -> RepositoryHistoryPage
    {
        if holdRepositoryHistory {
            return await withCheckedContinuation { heldRepositoryHistory = $0 }
        }
        return .init(
            revision: "revision", commits: [.init(id: "a", subject: "graph", committedAt: .distantPast)],
            nextOffset: 1, hasMore: false, isLimited: repositoryHistoryIsLimited)
    }
    func limitRepositoryHistory() { repositoryHistoryIsLimited = true }
    func read(_ url: URL) async throws -> TextSnapshot {
        .init(url: url, version: 1, text: "new\n")
    }
    func baseline(in root: URL, path: String, workingText: String) async throws -> ComparisonInput {
        .init(before: "old\n", after: workingText, label: "HEAD", revision: "revision")
    }
}

@Test func historyProvidersRejectReferenceFiltersWhenTheyDoNotImplementThem() async throws {
    let workspace = SessionWorkspace()
    await #expect(throws: WorkspaceFailure.self) {
        try await workspace.repositoryHistory(
            in: URL(fileURLWithPath: "/project"), revision: nil, offset: 0, limit: 30,
            filter: RepositoryHistoryFilter(referenceName: "refs/heads/feature"))
    }
}

@MainActor private final class WorkspaceSessionReferences {
    weak var fileHistory: FileHistorySession?
    weak var repositoryHistory: RepositoryHistorySession?
    weak var repositoryChanges: RepositoryChangesSession?

    init(_ model: WorkspaceModel) {
        fileHistory = model.fileHistorySession
        repositoryHistory = model.repositoryHistorySession
        repositoryChanges = model.repositoryChangesSession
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

@MainActor private final class DelayedWorkspaceEvents: TestFileObserving {
    private var pending: CheckedContinuation<any ObservationLease, Never>?
    private var statusChange: (@MainActor @Sendable () -> Void)?
    private(set) var lateLease: SessionLease?
    var isWaitingForLease: Bool { pending != nil }

    func observe(_ url: URL, onChange: @escaping @MainActor @Sendable () -> Void) -> any ObservationLease {
        SessionLease()
    }

    func observeWorkspaceChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void
    ) async -> any ObservationLease {
        await observeWorkspaceChanges(url, onChange: onChange, onStatusChange: {})
    }

    func observeWorkspaceChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) async -> any ObservationLease {
        statusChange = onStatusChange
        return await withCheckedContinuation { pending = $0 }
    }

    func resolveWorkspaceLease() {
        let lease = SessionLease()
        lateLease = lease
        pending?.resume(returning: lease)
        pending = nil
    }

    func emitStatusChange() { statusChange?() }
}

@MainActor private final class DelayedSelectedFileEvents: TestFileObserving {
    private(set) var changes: [@MainActor @Sendable (ObservedFileChange) -> Void] = []
    private(set) var statusChanges: [@MainActor @Sendable () -> Void] = []
    private(set) var leases: [SessionLease] = []

    func observe(_ url: URL, onChange: @escaping @MainActor @Sendable () -> Void) -> any ObservationLease {
        SessionLease()
    }

    func observeFileChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (ObservedFileChange) -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) -> any ObservationLease {
        let lease = SessionLease()
        leases.append(lease)
        changes.append(onChange)
        statusChanges.append(onStatusChange)
        return lease
    }

    func emitChange(at index: Int, _ change: ObservedFileChange) {
        changes[index](change)
    }

    func emitStatus(at index: Int) {
        statusChanges[index]()
    }
}

@MainActor private final class DelayedRepositoryFileEvents: TestFileObserving {
    private(set) var changes: [@MainActor @Sendable () -> Void] = []
    private(set) var statusChanges: [@MainActor @Sendable () -> Void] = []
    private(set) var leases: [SessionLease] = []

    func observe(_ url: URL, onChange: @escaping @MainActor @Sendable () -> Void) -> any ObservationLease {
        observe(url, onChange: onChange, onStatusChange: {})
    }

    func observe(
        _ url: URL, onChange: @escaping @MainActor @Sendable () -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) -> any ObservationLease {
        let lease = SessionLease()
        leases.append(lease)
        changes.append(onChange)
        statusChanges.append(onStatusChange)
        return lease
    }

    func emitChange(at index: Int) { changes[index]() }
    func emitStatus(at index: Int) { statusChanges[index]() }
}

@Test @MainActor func workspaceObservationSessionRejectsCallbacksFromReplacedRepositoryFileLease() {
    let events = DelayedRepositoryFileEvents()
    let session = WorkspaceObservationSession(observer: events)
    let path = URL(fileURLWithPath: "/repository/.git/HEAD")
    var oldChanges = 0
    var oldStatusChanges = 0
    var currentChanges = 0
    var currentStatusChanges = 0

    session.bindRepositoryFiles([path]) { _ in
        oldChanges += 1
    } onStatusChange: {
        oldStatusChanges += 1
    }
    session.bindRepositoryFiles([]) { _ in
        oldChanges += 1
    } onStatusChange: {
        oldStatusChanges += 1
    }
    session.bindRepositoryFiles([path]) { _ in
        currentChanges += 1
    } onStatusChange: {
        currentStatusChanges += 1
    }

    #expect(!events.leases[0].isActive)
    events.emitChange(at: 0)
    events.emitStatus(at: 0)
    #expect(oldChanges == 0)
    #expect(oldStatusChanges == 0)
    #expect(currentChanges == 0)
    #expect(currentStatusChanges == 0)

    events.emitChange(at: 1)
    events.emitStatus(at: 1)
    #expect(currentChanges == 1)
    #expect(currentStatusChanges == 1)

    session.cancelAll()
    events.emitChange(at: 1)
    events.emitStatus(at: 1)
    #expect(currentChanges == 1)
    #expect(currentStatusChanges == 1)
}

@Test @MainActor func workspaceObservationSessionRejectsStaleSelectedFileCallbacks() {
    let events = DelayedSelectedFileEvents()
    let session = WorkspaceObservationSession(observer: events)
    var firstFileChanges = 0
    var firstFileStatusChanges = 0
    var secondFileChanges = 0
    var secondFileStatusChanges = 0

    session.observeSelectedFile(
        URL(fileURLWithPath: "/first"),
        onChange: { _ in
            firstFileChanges += 1
        },
        onStatusChange: {
            firstFileStatusChanges += 1
        })
    session.observeSelectedFile(
        URL(fileURLWithPath: "/second"),
        onChange: { _ in
            secondFileChanges += 1
        },
        onStatusChange: {
            secondFileStatusChanges += 1
        })

    #expect(!events.leases[0].isActive)
    events.emitChange(at: 0, .contents)
    events.emitStatus(at: 0)
    #expect(firstFileChanges == 0)
    #expect(firstFileStatusChanges == 0)
    #expect(secondFileChanges == 0)
    #expect(secondFileStatusChanges == 0)

    events.emitChange(at: 1, .contents)
    events.emitStatus(at: 1)
    #expect(secondFileChanges == 1)
    #expect(secondFileStatusChanges == 1)

    session.cancelAll()
    events.emitChange(at: 1, .contents)
    events.emitStatus(at: 1)
    #expect(!events.leases[1].isActive)
    #expect(secondFileChanges == 1)
    #expect(secondFileStatusChanges == 1)
}

@Test @MainActor func workspaceObservationSessionCancelsLeaseCompletedAfterClose() async {
    let events = DelayedWorkspaceEvents()
    let session = WorkspaceObservationSession(observer: events)
    let binding = Task {
        await session.observeWorkspace(URL(fileURLWithPath: "/project")) { _ in }
    }
    for _ in 0..<20 where !events.isWaitingForLease { await Task.yield() }
    #expect(events.isWaitingForLease)

    session.cancelAll()
    events.resolveWorkspaceLease()
    await binding.value

    #expect(events.lateLease?.isActive == false)
    #expect(!session.isMonitoringAvailable)
}

@Test @MainActor func workspaceObservationSessionForwardsReadinessWithoutAcceptingStaleCallbacks() async {
    let events = DelayedWorkspaceEvents()
    let session = WorkspaceObservationSession(observer: events)
    var statusChanges = 0
    let binding = Task {
        await session.observeWorkspace(URL(fileURLWithPath: "/project")) { _ in
        } onStatusChange: {
            statusChanges += 1
        }
    }
    for _ in 0..<20 where !events.isWaitingForLease { await Task.yield() }
    #expect(events.isWaitingForLease)

    events.resolveWorkspaceLease()
    await binding.value
    events.emitStatusChange()
    #expect(statusChanges == 1)

    session.cancelAll()
    events.emitStatusChange()
    #expect(statusChanges == 1)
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

@Test @MainActor func fileHistorySessionPublishesUpdatesThroughWorkspaceModel() async throws {
    let fixture = SessionWorkspace()
    let model = WorkspaceModel(
        workspace: fixture, syntax: TreeSyntax(), diff: LineDiff(), observer: SessionEvents())
    defer { model.close() }
    await model.open(URL(fileURLWithPath: "/project", isDirectory: true))
    model.select("a.swift")
    for _ in 0..<500 where model.isUpdating || model.isRefreshingFiles {
        try await Task.sleep(for: .milliseconds(5))
    }

    let updates = OSAllocatedUnfairLock(initialState: 0)
    let observation = model.objectWillChange.sink { updates.withLock { $0 += 1 } }
    let historyUpdates = OSAllocatedUnfairLock(initialState: 0)
    let historyObservation = model.$history.sink { _ in historyUpdates.withLock { $0 += 1 } }
    model.setFileHistoryPresented(true)
    for _ in 0..<500 where model.history.isEmpty { try await Task.sleep(for: .milliseconds(5)) }

    #expect(model.history.first?.subject == "project/a.swift")
    #expect(updates.withLock { $0 } > 0)
    #expect(historyUpdates.withLock { $0 } > 1)
    withExtendedLifetime(observation) {}
    withExtendedLifetime(historyObservation) {}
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
    #expect(GitLogPanel.footerError(for: model) == nil)
}

@Test @MainActor func repositoryHistorySessionPublishesChangesThroughWorkspaceModel() async throws {
    let fixture = SessionWorkspace()
    let model = WorkspaceModel(
        workspace: fixture, syntax: TreeSyntax(), diff: LineDiff(), observer: SessionEvents())
    defer { model.close() }
    await model.open(URL(fileURLWithPath: "/project", isDirectory: true))

    let updates = OSAllocatedUnfairLock(initialState: 0)
    let observation = model.objectWillChange.sink { updates.withLock { $0 += 1 } }
    let historyUpdates = OSAllocatedUnfairLock(initialState: 0)
    let historyObservation = model.$repositoryHistory.sink { _ in historyUpdates.withLock { $0 += 1 } }
    model.setDiff(true)
    await fixture.limitRepositoryHistory()
    model.setGitLogPresented(true)
    let afterPresentation = updates.withLock { $0 }
    for _ in 0..<500 where model.repositoryHistory.isEmpty {
        try await Task.sleep(for: .milliseconds(5))
    }

    #expect(model.repositoryHistory.first?.subject == "graph")
    #expect(model.repositoryHistoryLimitReached)
    #expect(updates.withLock { $0 } > afterPresentation)
    #expect(historyUpdates.withLock { $0 } > 1)
    withExtendedLifetime(observation) {}
    withExtendedLifetime(historyObservation) {}
}

@Test @MainActor func historySessionsRejectResultsCompletedAfterTheirRequestWasReset() async throws {
    let fixture = SessionWorkspace()
    let model = WorkspaceModel(
        workspace: fixture, syntax: TreeSyntax(), diff: LineDiff(), observer: SessionEvents())
    defer { model.close() }
    await model.open(URL(fileURLWithPath: "/project", isDirectory: true))
    model.select("a.swift")
    for _ in 0..<500 where model.isUpdating || model.isRefreshingFiles {
        try await Task.sleep(for: .milliseconds(5))
    }

    await fixture.pauseFileHistory()
    model.setFileHistoryPresented(true)
    for _ in 0..<500 where !(await fixture.isWaitingForFileHistory) {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(await fixture.isWaitingForFileHistory)
    model.setFileHistoryPresented(false)
    await fixture.releaseFileHistory()
    for _ in 0..<20 where !model.history.isEmpty { await Task.yield() }
    #expect(model.history.isEmpty)
    #expect(model.historyError == nil)

    model.setDiff(true)
    for _ in 0..<500 where !model.canReviewAfterUnifiedDraw { try await Task.sleep(for: .milliseconds(5)) }
    try #require(model.canReviewAfterUnifiedDraw)
    await fixture.pauseRepositoryHistory()
    model.setGitLogPresented(true)
    for _ in 0..<500 where !(await fixture.isWaitingForRepositoryHistory) {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(await fixture.isWaitingForRepositoryHistory)
    model.setGitLogPresented(false)
    await fixture.releaseRepositoryHistory()
    for _ in 0..<20 where !model.repositoryHistory.isEmpty { await Task.yield() }
    #expect(model.repositoryHistory.isEmpty)
    #expect(model.repositoryHistoryError == nil)
    #expect(!model.isGitLogPresented)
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
        for _ in 0..<500 where !model.canReviewAfterUnifiedDraw {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(model.canReviewAfterUnifiedDraw)
        model.markReviewed()
    }
    #expect(model.isReviewed("a.swift") && model.isReviewed("b.swift"))
    events.send(root, .fileStructure([root.appendingPathComponent("a.swift")]))
    #expect(!model.isReviewed("a.swift"))
    #expect(model.isReviewed("b.swift"))
    events.send(root, .rescan)
    #expect(!model.isReviewed("b.swift"))
}

@Test @MainActor func repositoryChangesSessionOwnsSnapshotRevisionAndReviewMarks() {
    let session = RepositoryChangesSession()
    session.markReviewed(path: "kept.swift", head: "head-1", content: 42)
    session.markReviewed(path: "conflict.swift", head: "head-1", content: 1)

    let first = FileListing(
        files: [
            ProjectFile(path: "kept.swift", changeKind: .modified),
            ProjectFile(path: "conflict.swift", changeKind: .conflicted),
        ], isLimited: false, usesGitIgnore: true, revision: "head-1", issue: .filteredPathsOmitted)
    session.publish(first, filesChanged: true)
    let filesRevision = session.filesRevision

    #expect(session.revision == "head-1")
    #expect(session.listing === first)
    #expect(session.files == first.files)
    #expect(session.file(atPath: "kept.swift") == first.files[0])
    #expect(session.file(atPath: "conflict.swift") == first.files[1])
    #expect(session.file(atPath: "missing.swift") == nil)
    #expect(session.warning != nil)
    #expect(session.isReviewed("kept.swift"))
    #expect(!session.isReviewed("conflict.swift"))

    let sameFiles = FileListing(
        files: first.files, isLimited: false, usesGitIgnore: true, revision: "head-2")
    session.publish(sameFiles, filesChanged: false)
    #expect(session.revision == "head-2")
    #expect(session.listing === sameFiles)
    #expect(session.filesRevision == filesRevision)
    #expect(session.files == first.files)
    #expect(session.file(atPath: "kept.swift") == first.files[0])

    session.reconcileReview(path: "kept.swift", head: "head-2", content: 42)
    #expect(!session.isReviewed("kept.swift"))
    session.invalidateSnapshot()
    #expect(session.revision == nil)
    #expect(session.listing == nil)
    #expect(session.files.isEmpty)
    #expect(session.file(atPath: "kept.swift") == nil)
    #expect(session.warning == nil)

    let largeFiles = (0..<10_000).map { ProjectFile(path: "files/group000/file\($0).ts") }
    let largeListing = FileListing(
        files: largeFiles, isLimited: false, usesGitIgnore: true, revision: "head-3")
    session.publish(largeListing, filesChanged: true)
    #expect(session.file(atPath: "files/group000/file9999.ts") == largeFiles[9_999])
}

@Test @MainActor func repositoryChangesSessionUpdatesWorkspaceModelObservers() {
    let model = WorkspaceModel(
        workspace: SessionWorkspace(), syntax: TreeSyntax(), diff: LineDiff(), observer: SessionEvents())
    defer { model.close() }
    var updates = 0
    let observation = model.objectWillChange.sink { updates += 1 }

    model.repositoryChangesSession.setError("Changes unavailable")

    #expect(model.changesError == "Changes unavailable")
    #expect(updates > 0)
    withExtendedLifetime(observation) {}
}

@Test @MainActor func fileTreeSessionOwnsSnapshotCompletenessAndStableRevision() throws {
    let session = FileTreeSession()
    let firstListing = FileListing(
        files: [ProjectFile(path: "Sources/Reader.swift")], isLimited: false, usesGitIgnore: true)
    let first = try FileTreeSnapshot(firstListing, previous: nil, locale: "en_US")
    #expect(session.publish(first))
    let firstRevision = session.revision
    #expect(session.listing === firstListing)
    #expect(session.completeListing === firstListing)

    let refreshedListing = FileListing(
        files: [ProjectFile(path: "Sources/Reader.swift")], isLimited: false,
        usesGitIgnore: true, revision: "new-head")
    let refreshed = try FileTreeSnapshot(refreshedListing, previous: first, locale: "en_US")
    #expect(!session.publish(refreshed))
    #expect(session.revision == firstRevision)
    #expect(session.listing === refreshedListing)

    let changedListing = FileListing(
        files: [ProjectFile(path: "Sources/Reader.swift"), ProjectFile(path: "Sources/Writer.swift")],
        isLimited: false, usesGitIgnore: true)
    let changed = try FileTreeSnapshot(changedListing, previous: refreshed, locale: "en_US")
    #expect(session.publish(changed))
    #expect(session.revision != firstRevision)

    let limitedListing = FileListing(
        files: [ProjectFile(path: "partial.swift")], isLimited: true, usesGitIgnore: true)
    let limited = try FileTreeSnapshot(limitedListing, previous: changed, locale: "en_US")
    #expect(session.publish(limited))
    #expect(session.completeListing == nil)

    session.clear()
    #expect(session.snapshot == nil)
    #expect(session.listing == nil)
    #expect(session.completeListing == nil)
    #expect(session.revision != firstRevision)
}

@Test @MainActor func workspaceModelReleasesOwnedSessionsAfterClose() throws {
    var model: WorkspaceModel? = WorkspaceModel(
        workspace: SessionWorkspace(), syntax: TreeSyntax(), diff: LineDiff(), observer: SessionEvents())
    let sessions = WorkspaceSessionReferences(try #require(model))

    model?.close()
    model = nil

    #expect(sessions.fileHistory == nil)
    #expect(sessions.repositoryHistory == nil)
    #expect(sessions.repositoryChanges == nil)
}
