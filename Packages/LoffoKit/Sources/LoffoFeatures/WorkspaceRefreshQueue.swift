import Foundation

/// Coalesces selected-document refresh requests while preserving explicit user intent.
struct WorkspaceRefreshQueue {
    private(set) var isPending = false
    private(set) var hasExplicitRequest = false

    mutating func enqueue(immediate: Bool) {
        isPending = true
        hasExplicitRequest = hasExplicitRequest || immediate
    }

    mutating func take() -> Bool? {
        guard isPending else { return nil }
        let wasExplicit = hasExplicitRequest
        isPending = false
        hasExplicitRequest = false
        return wasExplicit
    }

    mutating func preserveExplicitRequestIfInvalidated(
        _ wasExplicit: Bool, generationChanged: Bool, validationChanged: Bool, isCancelled: Bool
    ) {
        guard wasExplicit, !isCancelled, generationChanged || validationChanged else { return }
        enqueue(immediate: true)
    }

    mutating func clear() {
        isPending = false
        hasExplicitRequest = false
    }
}
