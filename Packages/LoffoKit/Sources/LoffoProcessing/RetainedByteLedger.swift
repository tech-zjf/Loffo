import Foundation
import LoffoDomain

public final class RetainedByteLease: RetainedStorageLease, Sendable {
    fileprivate let id: UUID
    fileprivate let ledger: RetainedByteLedger

    fileprivate init(id: UUID, ledger: RetainedByteLedger) {
        self.id = id
        self.ledger = ledger
    }

    deinit {
        ledger.release(id: id)
    }
}

/// Bounds immutable text storage retained by caches or open windows.
public actor RetainedByteLedger {
    public static let defaultMaximumEstimatedBytes = 32 * 1_024 * 1_024

    public enum Category: String, Hashable, Sendable {
        case snapshot
        case baseline
        case searchIndex
        case checkpoint
    }

    public struct Metrics: Equatable, Sendable {
        public let estimatedBytes: Int
        public let reservationCount: Int
        public let snapshotBytes: Int
        public let snapshotReservations: Int
        public let baselineBytes: Int
        public let baselineReservations: Int
        public let searchIndexBytes: Int
        public let searchIndexReservations: Int
        public let checkpointBytes: Int
        public let checkpointReservations: Int
    }

    private struct Reservation {
        let bytes: Int
        let category: Category
    }

    private struct State: Sendable {
        let maximumEstimatedBytes: Int
        var reservations: [UUID: Reservation] = [:]
        var totalEstimatedBytes = 0
        var bytesByCategory: [Category: Int] = [:]
        var reservationsByCategory: [Category: Int] = [:]
    }

    /// Every access to `value` is guarded by `lock`, including synchronous lease destruction.
    private final class LockedState: @unchecked Sendable {
        private let lock = NSLock()
        private var value: State

        init(_ value: State) { self.value = value }

        func withLock<T>(_ operation: (inout State) throws -> T) rethrows -> T {
            lock.lock()
            defer { lock.unlock() }
            return try operation(&value)
        }
    }

    nonisolated private let state: LockedState

    public init(maximumEstimatedBytes: Int = defaultMaximumEstimatedBytes) {
        let limit = max(1, maximumEstimatedBytes)
        state = LockedState(State(maximumEstimatedBytes: limit))
    }

    public var estimatedBytes: Int { state.withLock { $0.totalEstimatedBytes } }
    public var reservationCount: Int { state.withLock { $0.reservations.count } }
    public var metrics: Metrics {
        state.withLock { state in
            Metrics(
                estimatedBytes: state.totalEstimatedBytes,
                reservationCount: state.reservations.count,
                snapshotBytes: state.bytesByCategory[.snapshot, default: 0],
                snapshotReservations: state.reservationsByCategory[.snapshot, default: 0],
                baselineBytes: state.bytesByCategory[.baseline, default: 0],
                baselineReservations: state.reservationsByCategory[.baseline, default: 0],
                searchIndexBytes: state.bytesByCategory[.searchIndex, default: 0],
                searchIndexReservations: state.reservationsByCategory[.searchIndex, default: 0],
                checkpointBytes: state.bytesByCategory[.checkpoint, default: 0],
                checkpointReservations: state.reservationsByCategory[.checkpoint, default: 0])
        }
    }
    public func estimatedBytes(in category: Category) -> Int {
        state.withLock { $0.bytesByCategory[category, default: 0] }
    }
    public func reservationCount(in category: Category) -> Int {
        state.withLock { $0.reservationsByCategory[category, default: 0] }
    }

    public func retain(bytes: Int, category: Category) throws -> RetainedByteLease {
        try state.withLock { state in
            guard bytes >= 0, bytes <= state.maximumEstimatedBytes,
                bytes <= state.maximumEstimatedBytes - state.totalEstimatedBytes
            else {
                throw WorkspaceFailure.unavailable(
                    "The retained text memory budget is full. Close an unused document and try again."
                )
            }
            let id = UUID()
            state.reservations[id] = Reservation(bytes: bytes, category: category)
            state.totalEstimatedBytes += bytes
            state.bytesByCategory[category, default: 0] += bytes
            state.reservationsByCategory[category, default: 0] += 1
            return RetainedByteLease(id: id, ledger: self)
        }
    }

    /// Shrinks a conservative reservation after the retained storage has been built and measured.
    public func reconcile(_ lease: RetainedByteLease, to actualBytes: Int) throws {
        try state.withLock { state in
            guard lease.ledger === self, actualBytes >= 0,
                let reservation = state.reservations[lease.id], actualBytes <= reservation.bytes
            else {
                throw WorkspaceFailure.snapshotAccountingFailed
            }
            let difference = reservation.bytes - actualBytes
            state.reservations[lease.id] = Reservation(bytes: actualBytes, category: reservation.category)
            state.totalEstimatedBytes -= difference
            state.bytesByCategory[reservation.category, default: 0] -= difference
        }
    }

    nonisolated fileprivate func release(id: UUID) {
        state.withLock { state in
            guard let reservation = state.reservations.removeValue(forKey: id) else { return }
            state.totalEstimatedBytes -= reservation.bytes
            state.bytesByCategory[reservation.category, default: 0] -= reservation.bytes
            state.reservationsByCategory[reservation.category, default: 0] -= 1
        }
    }
}
