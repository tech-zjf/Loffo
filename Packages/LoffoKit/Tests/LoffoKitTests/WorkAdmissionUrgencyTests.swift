import LoffoDomain
import LoffoProcessing
import Testing
import os

@Test func interactiveWorkMovesAheadOfQueuedBackgroundWorkWithoutStarvation() async throws {
    let budget = WorkAdmission(maximumJobs: 1, maximumBytes: 8)
    let completions = OSAllocatedUnfairLock(initialState: [Int]())
    let heldPermit = try await budget.acquire(bytes: 8)
    var pending: [Task<Void, any Error>] = []

    for (id, urgency) in [WorkAdmission.Urgency.normal, .interactive, .interactive, .interactive].enumerated()
    {
        let task = Task {
            try await budget.run(memory: .bytes(8), urgency: urgency) {
                completions.withLock { $0.append(id) }
            }
        }
        pending.append(task)
        for _ in 0..<200 where await budget.queuedJobs != pending.count {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await budget.queuedJobs == pending.count)
    }

    await heldPermit.release()
    for task in pending {
        try await task.value
    }
    #expect(completions.withLock { $0 } == [1, 2, 0, 3])
    #expect(await budget.activeJobs == 0)
    #expect(await budget.admittedBytes == 0)
}
