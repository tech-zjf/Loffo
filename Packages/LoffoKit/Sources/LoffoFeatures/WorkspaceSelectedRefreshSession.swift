import Foundation

/// Owns one window's selected-document refresh queue and worker lifecycle.
/// The workspace model supplies current-state checks and the operation to perform.
@MainActor final class WorkspaceSelectedRefreshSession {
    private var queue = WorkspaceRefreshQueue()
    private var worker: Task<Void, Never>?
    private var workerID = UUID()
    private var retiringWorkerID: UUID?

    var isPending: Bool { queue.isPending }
    var hasExplicitRequest: Bool { queue.hasExplicitRequest }
    var isRunning: Bool { worker != nil }

    func enqueue(immediate: Bool) {
        queue.enqueue(immediate: immediate)
    }

    func clearPending() {
        queue.clear()
    }

    func startIfNeeded(
        immediate: Bool,
        isEnabled: @escaping @MainActor () -> Bool,
        isVisible: @escaping @MainActor () -> Bool,
        generation: @escaping @MainActor () -> UUID,
        validation: @escaping @MainActor () -> UUID,
        setWorking: @escaping @MainActor (Bool) -> Void,
        cancelActiveRead: @escaping @MainActor () -> Void,
        run: @escaping @MainActor () async -> Void
    ) {
        guard isEnabled(), queue.isPending,
            isVisible() || queue.hasExplicitRequest, worker == nil
        else { return }
        let id = UUID()
        workerID = id
        setWorking(true)
        worker = Task { [weak self] in
            guard let self else { return }
            if !immediate { try? await Task.sleep(for: .milliseconds(40)) }
            while self.queue.isPending
                && (isVisible() || self.queue.hasExplicitRequest)
                && isEnabled() && !Task.isCancelled
            {
                let explicitRequest = self.queue.take() ?? false
                let generationAtStart = generation()
                let validationAtStart = validation()
                await run()
                self.queue.preserveExplicitRequestIfInvalidated(
                    explicitRequest,
                    generationChanged: generation() != generationAtStart,
                    validationChanged: validation() != validationAtStart,
                    isCancelled: Task.isCancelled)
            }
            if self.workerID == id, self.worker != nil {
                setWorking(false)
                self.worker = nil
            } else if self.retiringWorkerID == id {
                self.retiringWorkerID = nil
                if self.queue.isPending, self.worker?.isCancelled == true {
                    self.supersede(cancelActiveRead: cancelActiveRead)
                }
            }
            if self.worker == nil && self.queue.isPending && isEnabled()
                && (isVisible() || self.queue.hasExplicitRequest)
            {
                self.startIfNeeded(
                    immediate: self.queue.hasExplicitRequest,
                    isEnabled: isEnabled,
                    isVisible: isVisible,
                    generation: generation,
                    validation: validation,
                    setWorking: setWorking,
                    cancelActiveRead: cancelActiveRead,
                    run: run)
            }
        }
    }

    func supersede(cancelActiveRead: @MainActor () -> Void) {
        cancelActiveRead()
        guard let worker else { return }
        worker.cancel()
        guard retiringWorkerID == nil else { return }
        retiringWorkerID = workerID
        self.worker = nil
    }
}
