import Foundation
import LoffoDomain
import LoffoProcessing
import Testing

@testable import LoffoFeatures

private actor WorkspaceComparisonReaderStub: WorkspaceComparisonReading {
    private(set) var baselineReadCount = 0
    private(set) var revisionValidationCount = 0

    func validateComparison(in root: URL, path: String) async throws {}

    func validateComparisonRevision(in root: URL, path: String, revision: String) async throws -> Bool {
        revisionValidationCount += 1
        return true
    }

    func baseline(in root: URL, path: String, workingText: String) async throws -> ComparisonInput {
        baselineReadCount += 1
        return ComparisonInput(before: "baseline", after: workingText, label: "HEAD", revision: "head-a")
    }
}

private actor CancellationAwareComparisonDiff: TestDiffComputing {
    private(set) var hasStarted = false

    func compare(before: String, after: String) async throws -> DiffResult {
        hasStarted = true
        try await Task.sleep(for: .seconds(30))
        return DiffResult(lines: [], isCoarse: false)
    }
}

@MainActor private func makeWorkspaceComparisonSession(
    reader: any WorkspaceComparisonReading = WorkspaceComparisonReaderStub(),
    diff: any DiffComputing = CancellationAwareComparisonDiff(),
    previews: PreviewCache = PreviewCache()
) -> WorkspaceComparisonSession {
    let admission = WorkAdmission()
    return WorkspaceComparisonSession(
        reader: reader, diff: diff, previews: previews,
        baselineAdmission: WorkAdmission(maximumJobs: 2, maximumBytes: 32 * 1_024 * 1_024),
        projectionWork: ProjectionWork(admission: admission), retainedBytes: RetainedByteLedger())
}

@Test @MainActor func workspaceComparisonSessionCancelsDiffWorkerWhenInvalidated() async throws {
    let diff = CancellationAwareComparisonDiff()
    let session = makeWorkspaceComparisonSession(diff: diff)
    let admission = WorkAdmission(maximumJobs: 1, maximumBytes: BaselineLease.reservedBytes)
    let lease = BaselineLease(permit: try await admission.acquire(bytes: BaselineLease.reservedBytes))
    let task = Task {
        try await session.compare(before: "before", after: "after", retaining: lease) { true }
    }

    for _ in 0..<100 {
        if await diff.hasStarted { break }
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(await diff.hasStarted)
    session.invalidate()

    do {
        _ = try await task.value
        Issue.record("Invalidating a comparison session must cancel its Diff worker")
    } catch is CancellationError {
    } catch {
        Issue.record("Expected cancellation, received \(error)")
    }
}

@MainActor private func comparisonFixtureWorkspace() -> OpenedWorkspaceRoot {
    OpenedWorkspaceRoot(
        url: URL(fileURLWithPath: "/workspace"),
        identity: WorkspaceRootIdentity(device: 1, inode: 1))
}

@Test @MainActor func workspaceComparisonSessionInvalidatesConfirmationAndKeepsBaselineUntilCleared() {
    let session = makeWorkspaceComparisonSession()
    let generation = UUID()
    session.selectBaseline(revision: "head-a")
    session.confirm(generation: generation)
    #expect(session.confirmedGeneration == generation)

    let validation = session.validation
    session.invalidate()

    #expect(session.validation != validation)
    #expect(session.confirmedGeneration == nil)
    #expect(session.baseline?.revision == "head-a")

    session.clearBaseline()
    #expect(session.baseline == nil)
}

@Test @MainActor func workspaceComparisonSessionLoadsAndReusesOnlyValidatedBaselines() async throws {
    let reader = WorkspaceComparisonReaderStub()
    let previews = PreviewCache()
    let workspace = comparisonFixtureWorkspace()
    previews.acquire(workspace: workspace)
    let cacheGeneration = try #require(previews.generation(for: workspace))
    let session = makeWorkspaceComparisonSession(reader: reader, previews: previews)

    let first = try await session.loadBaseline(
        root: workspace.url, path: "Sources/App.swift", workingText: "working",
        changesRevision: nil, openedWorkspace: workspace, cacheGeneration: cacheGeneration,
        isCurrent: { true })
    #expect(first.snapshot.text == "baseline")
    #expect(first.snapshot.revision == "head-a")
    #expect(previews.baselines.cachedBytes > 0)

    let second = try await session.loadBaseline(
        root: workspace.url, path: "Sources/App.swift", workingText: "working",
        changesRevision: "head-a", openedWorkspace: workspace, cacheGeneration: cacheGeneration,
        isCurrent: { true })
    let baselineReads = await reader.baselineReadCount
    let revisionChecks = await reader.revisionValidationCount
    #expect(second.snapshot.text == "baseline")
    #expect(baselineReads == 1)
    #expect(revisionChecks == 1)
}

@Test @MainActor func workspaceComparisonSessionRejectsBaselineAfterRequestBecomesStale() async {
    let reader = WorkspaceComparisonReaderStub()
    let previews = PreviewCache()
    let workspace = comparisonFixtureWorkspace()
    previews.acquire(workspace: workspace)
    guard let cacheGeneration = previews.generation(for: workspace) else {
        Issue.record("An acquired workspace must have a preview-cache generation")
        return
    }
    let session = makeWorkspaceComparisonSession(reader: reader, previews: previews)
    var validationChecks = 0

    do {
        _ = try await session.loadBaseline(
            root: workspace.url, path: "Sources/App.swift", workingText: "working",
            changesRevision: nil, openedWorkspace: workspace, cacheGeneration: cacheGeneration,
            isCurrent: {
                validationChecks += 1
                return validationChecks < 3
            })
        Issue.record("A stale comparison must not return a baseline")
    } catch is CancellationError {
    } catch {
        Issue.record("Expected stale comparison cancellation, got \(error)")
    }

    let baselineReads = await reader.baselineReadCount
    #expect(validationChecks == 3)
    #expect(baselineReads == 1)
    #expect(previews.baselines.cachedBytes == 0)
}
