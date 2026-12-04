import Foundation
import LoffoDomain
import LoffoProcessing
import Testing
import os

private final class WeakProjectionValue: Sendable {
    let id: Int

    init(id: Int) { self.id = id }
}

@Test func expiredWeakProjectionDoesNotEvictLiveLRUEntry() async throws {
    let cache = SharedProjectionCache<Int, WeakProjectionValue>(
        admission: WorkAdmission(maximumJobs: 1), maximumWeakEntries: 2)
    var first: WeakProjectionValue? = try await cache.value(for: 1, memory: .bytes(0)) {
        WeakProjectionValue(id: 1)
    }
    let second = try await cache.value(for: 2, memory: .bytes(0)) {
        WeakProjectionValue(id: 2)
    }
    #expect(first?.id == 1)
    _ = try await cache.value(for: 1, memory: .bytes(0)) {
        WeakProjectionValue(id: 10)
    }

    first = nil
    let replacement = try await cache.value(for: 1, memory: .bytes(0)) {
        WeakProjectionValue(id: 10)
    }
    let retainedSecond = try await cache.value(for: 2, memory: .bytes(0)) {
        WeakProjectionValue(id: 20)
    }

    #expect(replacement.id == 10)
    #expect(retainedSecond === second)
    #expect(await cache.buildCount == 3)
    #expect(await cache.entryCount == 2)
}

@Test func lastProjectionSubscriberLeavesBeforeWorkerExitsAndReplacementWins() async throws {
    let admission = WorkAdmission(maximumJobs: 1)
    let cache = SharedProjectionCache<Int, Int>(
        admission: admission, maximumEntries: 1, maximumBytes: 16, byteCost: { _ in 8 })
    // Model a synchronous framework call which cannot observe cancellation before it returns.
    let entered = OSAllocatedUnfairLock(initialState: false)
    let gate = DispatchSemaphore(value: 0)
    let original = Task {
        try await cache.value(for: 1, memory: .bytes(16)) {
            entered.withLock { $0 = true }
            _ = gate.wait(timeout: .now() + 5)
            return 10
        }
    }
    for _ in 0..<500 where !entered.withLock({ $0 }) {
        try await Task.sleep(for: .milliseconds(2))
    }
    try #require(entered.withLock { $0 })
    #expect(await admission.activeJobs == 1)
    original.cancel()
    await #expect(throws: CancellationError.self) { try await original.value }
    #expect(await cache.activeBuildCount == 0)
    #expect(await admission.admittedBytes == 16)
    let replacement = Task { try await cache.value(for: 1, memory: .bytes(8)) { 20 } }
    for _ in 0..<500 where await admission.queuedJobs != 1 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await admission.queuedJobs == 1)
    gate.signal()
    #expect(try await replacement.value == 20)
    #expect(try await cache.value(for: 1, memory: .bytes(8)) { 30 } == 20)
    #expect(await admission.admittedBytes == 0)
    #expect(await cache.buildCount == 2)
}

@Test func oversizedEstimateWaitsForIdleAndReservesAllWorkersUntilExit() async throws {
    let admission = WorkAdmission(maximumJobs: 2, maximumBytes: 16)
    let admissionPermit = try await admission.acquire(bytes: 0)
    let entered = OSAllocatedUnfairLock(initialState: false)
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let large = Task {
        try await admission.run(memory: .estimate(32)) {
            entered.withLock { $0 = true }
            _ = gate.wait(timeout: .now() + 5)
            return 10
        }
    }
    for _ in 0..<500 where await admission.queuedJobs != 1 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await admission.queuedJobs == 1)
    #expect(!entered.withLock { $0 })
    await admissionPermit.release()
    for _ in 0..<500 where !entered.withLock({ $0 }) {
        try await Task.sleep(for: .milliseconds(2))
    }
    try #require(entered.withLock { $0 })
    #expect(await admission.activeJobs == 1)
    #expect(await admission.admittedBytes == 16)
    let small = Task { try await admission.run(bytes: 0) { 20 } }
    large.cancel()
    for _ in 0..<500 where await admission.queuedJobs != 1 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await admission.queuedJobs == 1)
    #expect(await admission.admittedBytes == 16)
    gate.signal()
    await #expect(throws: CancellationError.self) { try await large.value }
    #expect(try await small.value == 20)
    #expect(await admission.activeJobs == 0)
    #expect(await admission.admittedBytes == 0)
}

@Test func asyncProjectionSharesBuildAcrossWaitersAndRetainsResult() async throws {
    let admission = WorkAdmission(maximumJobs: 1)
    let cache = SharedProjectionCache<Int, Int>(
        admission: admission, maximumEntries: 2, maximumBytes: 16, byteCost: { _ in 8 })
    let builds = OSAllocatedUnfairLock(initialState: 0)
    let first = Task {
        try await cache.valueAsync(for: 7) {
            builds.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(100))
            return 42
        }
    }
    for _ in 0..<500 where await cache.subscriberCount != 1 {
        try await Task.sleep(for: .milliseconds(2))
    }
    try #require(await cache.subscriberCount == 1)
    let second = Task {
        try await cache.valueAsync(for: 7) {
            builds.withLock { $0 += 1 }
            return 99
        }
    }
    for _ in 0..<500 where await cache.subscriberCount != 2 {
        try await Task.sleep(for: .milliseconds(2))
    }
    try #require(await cache.subscriberCount == 2)
    first.cancel()
    await #expect(throws: CancellationError.self) { try await first.value }
    #expect(try await second.value == 42)
    #expect(try await cache.valueAsync(for: 7) { 99 } == 42)
    #expect(builds.withLock { $0 } == 1)
    #expect(await cache.buildCount == 1)
    #expect(await cache.entryCount == 1)
}
