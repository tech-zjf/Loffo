import Foundation
import LoffoDiff
import LoffoDomain
import LoffoProcessing
import Testing

@testable import LoffoFeatures

private actor WarmPathsWorkspace: TestWorkspaceReading {
    let source: TextSnapshot
    var fileScans = 0
    var changesScans = 0
    var selectedReads = 0
    var historyCalls = 0
    var baselineCaptures = 0
    var revision = "first"
    private var shouldHoldListing: Bool
    private var listingContinuation: CheckedContinuation<Void, Never>?

    init(root: URL, holdsInitialListing: Bool = false) {
        source = TextSnapshot(
            url: root.appendingPathComponent("source.swift"), version: 1, text: "let n = 2\n")
        shouldHoldListing = holdsInitialListing
    }

    var listingIsSuspended: Bool { listingContinuation != nil }

    func releaseListing() {
        shouldHoldListing = false
        listingContinuation?.resume()
        listingContinuation = nil
    }

    func rootIdentity(at root: URL) async throws -> WorkspaceRootIdentity? {
        WorkspaceRootIdentity(device: 1, inode: 4)
    }

    func files(in root: URL) async throws -> FileListing {
        fileScans += 1
        if shouldHoldListing {
            await withCheckedContinuation { listingContinuation = $0 }
        }
        return FileListing(files: [ProjectFile(path: "source.swift")], isLimited: false, usesGitIgnore: true)
    }

    func changes(in root: URL) async throws -> FileListing {
        changesScans += 1
        return FileListing(
            files: [ProjectFile(path: "source.swift", changeKind: .modified)],
            isLimited: false, usesGitIgnore: true, revision: revision)
    }

    func replaceHead(with next: String) { revision = next }

    func fileHistory(in root: URL, path: String) async throws -> FileHistorySnapshot {
        historyCalls += 1
        return FileHistorySnapshot(commits: [FileCommit(id: revision, subject: revision)], revision: revision)
    }

    func read(_ url: URL) async throws -> TextSnapshot {
        selectedReads += 1
        return source
    }

    func read(
        in root: URL, path: String, allowMissing: Bool, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> TextSnapshot {
        try await read(root.appendingPathComponent(path))
    }

    func baseline(in root: URL, path: String, workingText: String) async throws -> ComparisonInput {
        baselineCaptures += 1
        return ComparisonInput(before: "let n = 1\n", after: workingText, label: "HEAD", revision: revision)
    }

    func validateComparisonRevision(in root: URL, path: String, revision: String) async throws -> Bool {
        revision == self.revision
    }
}

private actor CountingWarmSyntax: TestSyntaxProviding {
    private(set) var calls = 0

    func highlights(for snapshot: TextSnapshot) async -> [SyntaxSpan] {
        calls += 1
        return [SyntaxSpan(range: NSRange(location: 0, length: 3), kind: .keyword)]
    }
}

@Test func missingRepositoryHistoryCapabilityIsAnExplicitFailure() async throws {
    let workspace = WarmPathsWorkspace(root: URL(fileURLWithPath: "/tmp"))
    let root = URL(fileURLWithPath: "/tmp")
    do {
        _ = try await workspace.repositoryHistory(
            in: root, revision: nil, offset: 0, limit: 30)
        Issue.record("An unsupported history capability must not appear as an empty repository.")
    } catch let failure as WorkspaceFailure {
        guard case .unavailable(let reason) = failure else {
            Issue.record("Expected an explicit unsupported-history error, got \(failure).")
            return
        }
        #expect(reason == "Repository history is unavailable.")
    }

    do {
        _ = try await workspace.history(in: root, path: "source.swift")
        Issue.record("An unsupported file-history capability must not appear as no commits.")
    } catch let failure as WorkspaceFailure {
        guard case .unavailable(let reason) = failure else {
            Issue.record("Expected an unsupported file-history error, got \(failure).")
            return
        }
        #expect(reason == "File history is unavailable.")
    }
}

@MainActor private final class WarmPathsObserver: TestFileObserving {
    private final class Lease: TestObservationLease {
        private(set) var isActive = true
        func cancel() { isActive = false }
    }

    var onWorkspaceChange: (@MainActor @Sendable (WorkspaceChange) -> Void)?

    func observe(_ url: URL, onChange: @escaping @MainActor @Sendable () -> Void) -> any ObservationLease {
        Lease()
    }

    func observeWorkspaceChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void
    ) async -> any ObservationLease {
        onWorkspaceChange = onChange
        return Lease()
    }
}

@Test @MainActor func firstTreeIsNotRestartedByContentOnlyEventsDuringOpen() async throws {
    let folder = try TemporaryFolder()
    let root = folder.url.resolvingSymlinksInPath()
    let fixture = WarmPathsWorkspace(root: root, holdsInitialListing: true)
    let observer = WarmPathsObserver()
    let model = WorkspaceModel(
        workspace: fixture, syntax: CountingWarmSyntax(), diff: LineDiff(), observer: observer)
    defer { model.close() }

    let opening = Task { await model.open(root) }
    for _ in 0..<200 where !(await fixture.listingIsSuspended) {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await fixture.listingIsSuspended)
    for _ in 0..<20 {
        observer.onWorkspaceChange?(.fileContents([root.appendingPathComponent("source.swift")]))
    }
    await fixture.releaseListing()
    await opening.value

    #expect(model.files.map(\.path) == ["source.swift"])
    #expect(await fixture.fileScans == 1)
    for _ in 0..<200 where model.isRefreshingFiles { try await Task.sleep(for: .milliseconds(5)) }
    #expect(await fixture.changesScans == 1)
}

@Test @MainActor func monitoredQuietRevealAndVerifiedWarmReadingDoNotRepeatWork() async throws {
    let folder = try TemporaryFolder()
    let root = folder.url.resolvingSymlinksInPath()
    let fixture = WarmPathsWorkspace(root: root)
    let syntax = CountingWarmSyntax()
    let model = WorkspaceModel(
        workspace: fixture, syntax: syntax, diff: LineDiff(), observer: WarmPathsObserver())
    defer { model.close() }

    await model.open(root)
    model.select("source.swift")
    for _ in 0..<200 where model.isRefreshingFiles || model.presentation?.syntax.isEmpty != false {
        try await Task.sleep(for: .milliseconds(5))
    }
    let refined = try #require(model.presentation?.id)
    #expect(await syntax.calls == 1)
    model.setVisible(false)
    model.setVisible(true)
    #expect(!model.isRefreshingFiles)
    #expect(!model.isUpdating)

    model.select("source.swift")
    for _ in 0..<200 where model.isUpdating { try await Task.sleep(for: .milliseconds(5)) }
    #expect(model.presentation?.id == refined)
    #expect(await fixture.selectedReads == 2)
    #expect(await fixture.fileScans == 1)
    #expect(await fixture.changesScans == 1)
    #expect(await syntax.calls == 1)
}

@Test @MainActor func fileHistorySharesVerifiedRevisionAndRefreshesAfterAHiddenHeadChange() async throws {
    let folder = try TemporaryFolder()
    let root = folder.url.resolvingSymlinksInPath()
    let fixture = WarmPathsWorkspace(root: root)
    let previews = PreviewCache()
    let first = WorkspaceModel(
        workspace: fixture, syntax: CountingWarmSyntax(), diff: LineDiff(), observer: WarmPathsObserver(),
        previews: previews)
    let observer = WarmPathsObserver()
    let second = WorkspaceModel(
        workspace: fixture, syntax: CountingWarmSyntax(), diff: LineDiff(), observer: observer,
        previews: previews)
    defer {
        first.close()
        second.close()
    }

    for model in [first, second] {
        await model.open(root)
        model.select("source.swift")
        for _ in 0..<200 where model.isRefreshingFiles { try await Task.sleep(for: .milliseconds(5)) }
        model.setFileHistoryPresented(true)
        for _ in 0..<200 where model.history.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.history.first?.subject == "first")
    }
    #expect(await fixture.historyCalls == 1)

    second.setVisible(false)
    await fixture.replaceHead(with: "second")
    observer.onWorkspaceChange?(.rescan)
    #expect(await fixture.historyCalls == 1)
    second.setVisible(true)
    for _ in 0..<200 where second.history.first?.subject != "second" {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(second.history.first?.subject == "second")
    #expect(await fixture.historyCalls == 2)

    await fixture.replaceHead(with: "third")
    observer.onWorkspaceChange?(.fileContents([root.appendingPathComponent("source.swift")]))
    for _ in 0..<200 where second.history.first?.subject != "third" {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(second.history.first?.subject == "third")
    #expect(await fixture.historyCalls == 3)
}

@Test @MainActor func idleDiffWindowsShareOneBaselineWithoutHoldingProcessingSlots() async throws {
    let folder = try TemporaryFolder()
    let root = folder.url.resolvingSymlinksInPath()
    let fixture = WarmPathsWorkspace(root: root)
    let previews = PreviewCache()
    let admission = WorkAdmission(maximumJobs: 1, maximumBytes: BaselineLease.reservedBytes)
    let models = (0..<9).map { _ in
        WorkspaceModel(
            workspace: fixture, syntax: CountingWarmSyntax(), diff: LineDiff(), observer: WarmPathsObserver(),
            previews: previews, baselineAdmission: admission)
    }
    defer { for model in models { model.close() } }

    for model in models {
        await model.open(root)
        model.setDiff(true)
        for _ in 0..<200 where model.isRefreshingFiles { try await Task.sleep(for: .milliseconds(5)) }
        model.select("source.swift")
        for _ in 0..<200 where !model.canReview { try await Task.sleep(for: .milliseconds(5)) }
        try #require(model.canReview)
    }
    for _ in 0..<200 where await admission.activeJobs > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(models.allSatisfy { $0.canReview })
    #expect(await fixture.baselineCaptures == 1)
    #expect(await admission.admittedBytes == 0)
    #expect(await admission.queuedJobs == 0)
}
