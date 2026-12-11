import Foundation

/// Owns one window's initial workspace-open attempt and changes observed while it is opening.
@MainActor final class WorkspaceOpenSession {
    private struct Attempt {
        let epoch: UUID
        var task: Task<Void, Never>?
        var needsRescan = false
        var hasContentChanges = false
        var listingRetries = 0
    }

    private var attempt: Attempt?

    var isOpening: Bool { attempt != nil }

    func begin(epoch: UUID) {
        attempt?.task?.cancel()
        attempt = Attempt(epoch: epoch)
    }

    func install(_ task: Task<Void, Never>, for epoch: UUID) {
        guard attempt?.epoch == epoch else {
            task.cancel()
            return
        }
        attempt?.task = task
    }

    func clearTask(for epoch: UUID) {
        guard attempt?.epoch == epoch else { return }
        attempt?.task = nil
    }

    func isOpening(epoch: UUID) -> Bool { attempt?.epoch == epoch }

    func noteStructuralChange(during epoch: UUID) {
        guard attempt?.epoch == epoch else { return }
        attempt?.needsRescan = true
    }

    func noteContentChange(during epoch: UUID) {
        guard attempt?.epoch == epoch else { return }
        attempt?.hasContentChanges = true
    }

    func beginInitialListing(for epoch: UUID) {
        guard attempt?.epoch == epoch else { return }
        attempt?.needsRescan = false
    }

    func shouldRestartInitialListing(
        for epoch: UUID, after observedGeneration: UUID, currentGeneration: UUID,
        maximumRetries: Int = 2
    ) -> Bool {
        guard attempt?.epoch == epoch,
            currentGeneration != observedGeneration || attempt?.needsRescan == true
        else { return false }
        guard var current = attempt else { return false }
        guard current.listingRetries < maximumRetries else {
            current.needsRescan = true
            attempt = current
            return false
        }
        current.listingRetries += 1
        attempt = current
        return true
    }

    func needsFollowupListing(
        for epoch: UUID, capturedGeneration: UUID, currentGeneration: UUID
    ) -> Bool {
        guard let attempt, attempt.epoch == epoch else { return false }
        return attempt.needsRescan || currentGeneration != capturedGeneration
    }

    func hasContentChanges(for epoch: UUID) -> Bool {
        guard let attempt, attempt.epoch == epoch else { return false }
        return attempt.hasContentChanges
    }

    func finish(for epoch: UUID) {
        guard attempt?.epoch == epoch else { return }
        attempt = nil
    }

    func cancel() {
        attempt?.task?.cancel()
        attempt = nil
    }
}
