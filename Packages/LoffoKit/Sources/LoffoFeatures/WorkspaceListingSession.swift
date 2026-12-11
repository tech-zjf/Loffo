import Foundation
import LoffoDomain

/// Owns one window's debounced listing queue and its single refresh worker.
/// WorkspaceModel remains responsible for repository and UI publication decisions.
@MainActor final class WorkspaceListingSession {
    private var queue = FileListingRefreshQueue()
    private var worker: Task<Void, Never>?
    private var workerID = UUID()
    private(set) var generation = UUID()
    private var activeFullListing = false

    var isRunning: Bool { worker != nil }
    var hasPendingWork: Bool { queue.pending != nil }
    var pendingIsNonImmediate: Bool? { queue.pending?.immediate == false }

    func enqueue(
        immediate: Bool, initialListing: FileListing?, full: Bool, supersedeActive: Bool
    ) {
        queue.enqueue(
            immediate: immediate, initialListing: initialListing, full: full,
            activeFullListing: activeFullListing)
        if worker == nil || immediate || supersedeActive { generation = UUID() }
    }

    func invalidateGeneration() {
        generation = UUID()
    }

    func startWorker(
        isVisible: @escaping @MainActor () -> Bool,
        run: @escaping @MainActor (UUID) async -> Void,
        onFinish: @escaping @MainActor () -> Void
    ) {
        guard let pending = queue.pending, isVisible() || pending.immediate, worker == nil else { return }
        let id = UUID()
        workerID = id
        worker = Task { [weak self] in
            guard let self else { return }
            await run(id)
            guard self.workerID == id else { return }
            self.worker = nil
            self.activeFullListing = false
            onFinish()
        }
    }

    func nextRequest(
        workerID id: UUID, epochIsCurrent: @MainActor () -> Bool,
        isVisible: @MainActor () -> Bool
    ) async -> (request: ListingRefreshRequest, generation: UUID)? {
        while let queued = queue.pending, isVisible() || queued.immediate, !Task.isCancelled {
            if queued.readyAt > .now {
                do { try await Task.sleep(until: queued.readyAt) } catch { return nil }
            }
            guard !Task.isCancelled, workerID == id, epochIsCurrent(),
                let request = queue.take(whenVisible: isVisible())
            else { return nil }
            activeFullListing = request.full
            return (request, generation)
        }
        return nil
    }

    func finishRequest(workerID id: UUID) {
        if workerID == id { activeFullListing = false }
    }

    func isCurrentWorker(_ id: UUID) -> Bool { workerID == id }

    func cancel() {
        worker?.cancel()
        worker = nil
        workerID = UUID()
        generation = UUID()
        queue.clear()
        activeFullListing = false
    }
}
