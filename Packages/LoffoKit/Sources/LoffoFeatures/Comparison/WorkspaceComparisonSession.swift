import Foundation
import LoffoDomain
import LoffoProcessing

struct WorkspaceBaselineSelection {
    let revision: String?
}

/// Owns one window's baseline identity and comparison freshness token.
@MainActor final class WorkspaceComparisonSession {
    private let reader: any WorkspaceComparisonReading
    private let diff: any DiffComputing
    private let previews: PreviewCache
    private let baselineAdmission: WorkAdmission
    private let projectionWork: ProjectionWork
    private let retainedBytes: RetainedByteLedger
    private var diffWorker: Task<DiffResult, any Error>?
    private var diffWorkerID = UUID()
    private(set) var validation = UUID()
    private(set) var confirmedGeneration: UUID?
    private(set) var baseline: WorkspaceBaselineSelection?

    init(
        reader: any WorkspaceComparisonReading, diff: any DiffComputing, previews: PreviewCache,
        baselineAdmission: WorkAdmission, projectionWork: ProjectionWork,
        retainedBytes: RetainedByteLedger
    ) {
        self.reader = reader
        self.diff = diff
        self.previews = previews
        self.baselineAdmission = baselineAdmission
        self.projectionWork = projectionWork
        self.retainedBytes = retainedBytes
    }

    @discardableResult func invalidate() -> UUID {
        validation = UUID()
        confirmedGeneration = nil
        diffWorker?.cancel()
        return validation
    }

    func compare(
        before: String, after: String, options: DiffOptions = DiffOptions(),
        retaining baselineLease: BaselineLease,
        isCurrent: @MainActor () -> Bool
    ) async throws -> DiffResult {
        try validateCurrent(isCurrent)
        let diff = diff
        let worker = Task { [baselineLease] in
            defer { withExtendedLifetime(baselineLease) {} }
            return try await diff.compare(before: before, after: after, options: options)
        }
        let workerID = UUID()
        diffWorkerID = workerID
        diffWorker = worker
        defer {
            if diffWorkerID == workerID { diffWorker = nil }
        }
        let result = try await worker.value
        try validateCurrent(isCurrent)
        return result
    }

    func confirm(generation: UUID) {
        confirmedGeneration = generation
    }

    func selectBaseline(revision: String?) {
        baseline = WorkspaceBaselineSelection(revision: revision)
    }

    func clearBaseline() {
        baseline = nil
    }

    func loadBaseline(
        root: URL, path: String, workingText: String, changesRevision: String?,
        openedWorkspace: OpenedWorkspaceRoot, cacheGeneration: PreviewCacheGeneration,
        checkpointBaseline: (@Sendable () async throws -> ComparisonInput)? = nil,
        isCurrent: @MainActor () -> Bool
    ) async throws -> (snapshot: BaselineSnapshot, lease: BaselineLease) {
        let permit = try await baselineAdmission.acquire(bytes: BaselineLease.reservedBytes)
        let lease = BaselineLease(permit: permit)
        try validateCurrent(isCurrent)

        if let checkpointBaseline {
            let input = try await checkpointBaseline()
            try validateCurrent(isCurrent)
            let snapshot = try await BaselineSnapshot.capture(
                input, work: projectionWork, retainedBytes: retainedBytes)
            try validateCurrent(isCurrent)
            return (snapshot, lease)
        }

        let snapshot: BaselineSnapshot
        if let key = WorkspaceRevisionKey(
            workspace: openedWorkspace, revision: changesRevision, path: path),
            let cached = previews.baselines.value(for: key),
            try await reader.validateComparisonRevision(in: root, path: path, revision: key.revision)
        {
            try validateCurrent(isCurrent)
            snapshot = cached
        } else {
            try validateCurrent(isCurrent)
            let input = try await reader.baseline(in: root, path: path, workingText: workingText)
            try validateCurrent(isCurrent)
            snapshot = try await BaselineSnapshot.capture(
                input, work: projectionWork, retainedBytes: retainedBytes)
            try validateCurrent(isCurrent)
            if previews.isCurrent(cacheGeneration, workspace: openedWorkspace),
                let key = WorkspaceRevisionKey(
                    workspace: openedWorkspace, revision: snapshot.revision, path: path)
            {
                previews.baselines.insert(snapshot, for: key, estimatedBytes: snapshot.estimatedBytes)
            }
        }
        return (snapshot, lease)
    }

    private func validateCurrent(_ isCurrent: @MainActor () -> Bool) throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
    }
}
