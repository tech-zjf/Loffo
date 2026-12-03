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
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func install(_ continuation: CheckedContinuation<T, any Error>) -> Bool {
            let shouldEnqueue = state.withLock { state in
                guard !state.isCancelled else { return false }
                state.continuation = continuation
                return true
            }
            if !shouldEnqueue { continuation.resume(throwing: CancellationError()) }
            return shouldEnqueue
        }

        func cancel() {
            let continuation = state.withLock { state in
                state.isCancelled = true
                let continuation = state.continuation
                state.continuation = nil
                return continuation
            }
            continuation?.resume(throwing: CancellationError())
        }

        func shouldExecute() -> Bool {
            state.withLock { !$0.isCancelled }
        }

        func complete(_ result: Result<T, any Error>) {
            let continuation: CheckedContinuation<T, any Error>? = state.withLock { state in
                guard !state.isCancelled else { return nil }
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
        _ operation: @escaping @Sendable (@Sendable () -> Bool) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        try await admission.acquire(bytes: 0)
        do {
            try Task.checkCancellation()
        } catch {
            await admission.release(bytes: 0)
            throw error
        }
        let state = OperationState<T>()
        let value: T = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard state.install(continuation) else {
                    Task { await admission.release(bytes: 0) }
                    return
                }
                queue.addOperation {
                    defer { Task { await self.admission.release(bytes: 0) } }
                    guard state.shouldExecute() else { return }
                    do { state.complete(.success(try operation { !state.shouldExecute() })) } catch {
                        state.complete(.failure(error))
                    }
                }
            }
        } onCancel: {
            state.cancel()
        }
        try Task.checkCancellation()
        return value
    }
}
