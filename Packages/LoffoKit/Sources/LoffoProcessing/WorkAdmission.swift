import Foundation
import LoffoDomain

/// A unique claim on one exact shared-work reservation.
public final class WorkPermit: Sendable {
    fileprivate let id: UUID
    fileprivate let admission: WorkAdmission

    fileprivate init(id: UUID, admission: WorkAdmission) {
        self.id = id
        self.admission = admission
    }

    /// Releasing the same permit more than once is harmless; only its first release changes the budget.
    public func release() async {
        await admission.release(id: id)
    }

    deinit {
        let admission = admission
        let id = id
        Task { await admission.release(id: id) }
    }
}

/// Shared admission for bounded application work. Queue entries retain inputs, not derived output.
public actor WorkAdmission {
    package enum MemoryRequest: Sendable {
        case bytes(Int)
        case estimate(Int)
    }

    package enum Urgency: Equatable, Sendable {
        case normal, interactive
    }

    private struct Reservation {
        let bytes: Int
        var exclusive = false
    }

    private struct Waiter {
        let id: UUID
        let reservation: Reservation
        let urgency: Urgency
        let continuation: CheckedContinuation<WorkPermit, any Error>
        var bypasses = 0
    }
    private let maximumJobs: Int
    private let maximumBytes: Int
    private var jobs = 0
    private var bytes = 0
    private var exclusive = false
    private var activeReservations: [UUID: Reservation] = [:]
    private var waiting: [Waiter] = []

    public init(maximumJobs: Int = 2, maximumBytes: Int = 64 * 1024 * 1024) {
        self.maximumJobs = max(1, maximumJobs)
        self.maximumBytes = max(1, maximumBytes)
    }
    public var activeJobs: Int { jobs }
    public var admittedBytes: Int { bytes }
    public var queuedJobs: Int { waiting.count }

    public func acquire(bytes requested: Int) async throws -> WorkPermit {
        try await acquire(Reservation(bytes: requested))
    }

    private func acquire(_ reservation: Reservation, urgency: Urgency = .normal) async throws
        -> WorkPermit
    {
        try Task.checkCancellation()
        guard reservation.bytes >= 0, reservation.bytes <= maximumBytes, waiting.count < 32 else {
            throw WorkspaceFailure.unavailable(
                "The shared processing budget is full. Retry after other work finishes.")
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.append(
                    Waiter(id: id, reservation: reservation, urgency: urgency, continuation: continuation))
                drain()
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        // Once admitted, the caller owns release even if cancellation raced with admission.
    }
    fileprivate func release(id: UUID) {
        guard let reservation = activeReservations.removeValue(forKey: id) else { return }
        jobs -= 1
        bytes -= reservation.bytes
        if reservation.exclusive { exclusive = false }
        drain()
    }

    /// Run bounded CPU work without releasing its reservation until the detached operation exits.
    /// Cancellation reaches the worker, and callers do not regain capacity while it is still running.
    public func run<T: Sendable>(
        bytes: Int, priority: TaskPriority = .userInitiated,
        operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await run(memory: .bytes(bytes), priority: priority, operation: operation)
    }

    /// An estimate above the current pool size runs alone, so sizing uncertainty does not
    /// reject a supported input. The reservation covers the running worker's lifetime.
    package func run<T: Sendable>(
        memory: MemoryRequest, urgency: Urgency = .normal, priority: TaskPriority = .userInitiated,
        operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let reservation =
            switch memory {
            case .bytes(let requested):
                Reservation(bytes: requested)
            case .estimate(let requested):
                Reservation(bytes: min(requested, maximumBytes), exclusive: requested > maximumBytes)
            }
        let permit = try await acquire(reservation, urgency: urgency)
        let worker = Task.detached(priority: priority) {
            try Task.checkCancellation()
            return try operation()
        }
        let result = await withTaskCancellationHandler {
            await worker.result
        } onCancel: {
            worker.cancel()
        }
        await permit.release()
        try Task.checkCancellation()
        return try result.get()
    }
    private func cancel(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
        drain()
    }
    private func drain() {
        while !exclusive, jobs < maximumJobs, let first = waiting.first {
            let index: Int
            if first.urgency == .normal, first.bypasses < 2,
                let interactive = waiting.indices.dropFirst().first(where: {
                    waiting[$0].urgency == .interactive && fits(waiting[$0].reservation)
                })
            {
                index = interactive
            } else if fits(first.reservation) {
                index = 0
            } else if first.bypasses < 2,
                let fitting = waiting.indices.dropFirst().first(where: { fits(waiting[$0].reservation) })
            {
                index = fitting
            } else {
                break
            }
            // A waiting request can be bypassed for latency or capacity, but both share a limit.
            if index != 0 { waiting[0].bypasses += 1 }
            let next = waiting.remove(at: index)
            jobs += 1
            bytes += next.reservation.bytes
            exclusive = next.reservation.exclusive
            activeReservations[next.id] = next.reservation
            next.continuation.resume(returning: WorkPermit(id: next.id, admission: self))
        }
    }

    private func fits(_ reservation: Reservation) -> Bool {
        reservation.bytes <= maximumBytes - bytes && (!reservation.exclusive || jobs == 0)
    }
}
