import Foundation
import Testing

@testable import LoffoFeatures

@MainActor @Test func selectedRefreshSessionCoalescesPendingWorkBehindOneWorker() async {
    let session = WorkspaceSelectedRefreshSession()
    var runCount = 0
    var activeRuns = 0
    var maximumConcurrentRuns = 0
    let generation = UUID()
    let validation = UUID()
    session.enqueue(immediate: true)

    session.startIfNeeded(
        immediate: true,
        isEnabled: { true },
        isVisible: { true },
        generation: { generation },
        validation: { validation },
        setWorking: { _ in },
        cancelActiveRead: {},
        run: {
            runCount += 1
            activeRuns += 1
            maximumConcurrentRuns = max(maximumConcurrentRuns, activeRuns)
            if runCount == 1 {
                session.enqueue(immediate: false)
                session.enqueue(immediate: true)
            }
            await Task.yield()
            activeRuns -= 1
        })

    while session.isRunning { await Task.yield() }

    #expect(runCount == 2)
    #expect(maximumConcurrentRuns == 1)
    #expect(!session.isPending)
}

@MainActor @Test func selectedRefreshSessionPreservesInvalidatedExplicitRequest() async {
    let session = WorkspaceSelectedRefreshSession()
    var generation = UUID()
    let validation = UUID()
    var runCount = 0
    session.enqueue(immediate: true)

    session.startIfNeeded(
        immediate: true,
        isEnabled: { true },
        isVisible: { false },
        generation: { generation },
        validation: { validation },
        setWorking: { _ in },
        cancelActiveRead: {},
        run: {
            runCount += 1
            if runCount == 1 { generation = UUID() }
            await Task.yield()
        })

    while session.isRunning { await Task.yield() }

    #expect(runCount == 2)
    #expect(!session.isPending)
}

@MainActor @Test func selectedRefreshSessionLeavesBackgroundWorkQueuedUntilVisible() async {
    let session = WorkspaceSelectedRefreshSession()
    var visible = false
    var runCount = 0
    let generation = UUID()
    let validation = UUID()
    session.enqueue(immediate: false)

    let start = {
        session.startIfNeeded(
            immediate: true,
            isEnabled: { true },
            isVisible: { visible },
            generation: { generation },
            validation: { validation },
            setWorking: { _ in },
            cancelActiveRead: {},
            run: { runCount += 1 })
    }
    start()
    #expect(!session.isRunning)
    #expect(session.isPending)

    visible = true
    start()
    while session.isRunning { await Task.yield() }

    #expect(runCount == 1)
    #expect(!session.isPending)
}
