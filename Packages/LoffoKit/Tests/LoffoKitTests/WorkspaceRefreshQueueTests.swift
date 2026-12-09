import Testing

@testable import LoffoFeatures

@Test func workspaceRefreshQueueCoalescesRequestsAndPreservesExplicitIntent() {
    var queue = WorkspaceRefreshQueue()
    queue.enqueue(immediate: false)
    queue.enqueue(immediate: true)
    queue.enqueue(immediate: false)

    #expect(queue.isPending)
    #expect(queue.hasExplicitRequest)
    #expect(queue.take() == true)
    #expect(!queue.isPending)
    #expect(!queue.hasExplicitRequest)
}

@Test func workspaceRefreshQueueRequeuesExplicitWorkOnlyWhenItsInputsWereInvalidated() {
    var queue = WorkspaceRefreshQueue()
    queue.preserveExplicitRequestIfInvalidated(
        true, generationChanged: false, validationChanged: false, isCancelled: false)
    #expect(!queue.isPending)

    queue.preserveExplicitRequestIfInvalidated(
        true, generationChanged: false, validationChanged: true, isCancelled: false)
    #expect(queue.isPending)
    #expect(queue.hasExplicitRequest)

    queue.clear()
    queue.preserveExplicitRequestIfInvalidated(
        true, generationChanged: true, validationChanged: false, isCancelled: true)
    #expect(!queue.isPending)
}

@Test func workspaceRefreshQueueClearDropsBothPendingAndExplicitState() {
    var queue = WorkspaceRefreshQueue()
    queue.enqueue(immediate: true)

    queue.clear()

    #expect(!queue.isPending)
    #expect(!queue.hasExplicitRequest)
    #expect(queue.take() == nil)
}
