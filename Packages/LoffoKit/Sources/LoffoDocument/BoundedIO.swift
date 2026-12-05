import Foundation
import LoffoDomain
import LoffoProcessing
import os

/// Blocking file work stays off both MainActor and Swift's cooperative executor.
public final class BoundedIO: Sendable {
    private final class OperationState<T: Sendable>: Sendable {
        private struct State {
            var continuation: CheckedContinuation<T, any Error>?
            var isCancelled = false
            var started = false
            let finishesStartedWork: Bool
        }

        private let state: OSAllocatedUnfairLock<State>

        init(finishesStartedWork: Bool) {
            state = OSAllocatedUnfairLock(initialState: State(finishesStartedWork: finishesStartedWork))
        }

        func install(_ continuation: CheckedContinuation<T, any Error>) -> Bool {
            let shouldEnqueue = state.withLock { state in
                guard !state.isCancelled else { return false }
                state.continuation = continuation
                return true
            }
            if !shouldEnqueue { continuation.resume(throwing: CancellationError()) }
            return shouldEnqueue
        }

        func cancel(finishingStarted: Bool) {
            let continuation: CheckedContinuation<T, any Error>? = state.withLock { state in
                if finishingStarted && state.started {
                    state.isCancelled = true
                    return nil
                }
                state.isCancelled = true
                let continuation = state.continuation
                state.continuation = nil
                return continuation
            }
            continuation?.resume(throwing: CancellationError())
        }

        func begin() -> Bool {
            state.withLock { state in
                guard !state.isCancelled else { return false }
                state.started = true
                return true
            }
        }

        func shouldExecute() -> Bool {
            state.withLock { !$0.isCancelled }
        }

        func complete(_ result: Result<T, any Error>) {
            let continuation: CheckedContinuation<T, any Error>? = state.withLock { state in
                guard !state.isCancelled || (state.finishesStartedWork && state.started) else { return nil }
                let continuation = state.continuation
                state.continuation = nil
                return continuation
            }
            continuation?.resume(with: result)
        }
    }

    private let queue: OperationQueue
    private let admission: WorkAdmission
    var operationCount: Int { queue.operationCount }
    var queuedOperationCount: Int { get async { await admission.queuedJobs } }
    public init(concurrency: Int = 2) {
        let slots = max(1, concurrency)
        queue = OperationQueue()
        queue.name = "app.loffo.file-io"
        queue.maxConcurrentOperationCount = slots
        queue.qualityOfService = .userInitiated
        admission = WorkAdmission(maximumJobs: slots, maximumBytes: 1)
    }
    public func run<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await runCancellable { _ in try operation() }
    }

    /// The operation can poll cancellation at safe iteration boundaries while it runs on the I/O queue.
    public func runCancellable<T: Sendable>(
        _ operation: @escaping @Sendable (@escaping @Sendable () -> Bool) throws -> T
    ) async throws -> T {
        try await schedule(finishingStarted: false, operation)
    }

    /// Cancellation removes queued work. Once the worker starts, return its actual result after cleanup.
    package func runFinishingStarted<T: Sendable>(
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await schedule(finishingStarted: true) { _ in try operation() }
    }

    /// Cancellation is visible to started work, but its caller waits for transaction cleanup.
    package func runFinishingCancellable<T: Sendable>(
        _ operation: @escaping @Sendable (@escaping @Sendable () -> Bool) throws -> T
    ) async throws -> T {
        try await schedule(finishingStarted: true, operation)
    }

    private func schedule<T: Sendable>(
        finishingStarted: Bool,
        _ operation: @escaping @Sendable (@escaping @Sendable () -> Bool) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let permit = try await admission.acquire(bytes: 0)
        do {
            try Task.checkCancellation()
        } catch {
            await permit.release()
            throw error
        }
        let state = OperationState<T>(finishesStartedWork: finishingStarted)
        let value: T = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard state.install(continuation) else {
                    Task { await permit.release() }
                    return
                }
                queue.addOperation {
                    defer { Task { await permit.release() } }
                    guard state.begin() else { return }
                    do { state.complete(.success(try operation { !state.shouldExecute() })) } catch {
                        state.complete(.failure(error))
                    }
                }
            }
        } onCancel: {
            state.cancel(finishingStarted: finishingStarted)
        }
        if !finishingStarted { try Task.checkCancellation() }
        return value
    }
}
