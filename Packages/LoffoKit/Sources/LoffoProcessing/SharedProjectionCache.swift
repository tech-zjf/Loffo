import Foundation

/// Caches immutable projections. Each caller owns its wait; the last cancellation retires the build.
package actor SharedProjectionCache<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        let getValue: @Sendable () -> Value?
        let bytes: Int
    }

    private struct Build {
        let id: UUID
        let generation: UInt64
        let task: Task<Void, Never>
        var subscribers: [UUID: CheckedContinuation<Value, any Error>]
    }

    private let admission: WorkAdmission
    private let maximumEntries: Int
    private let maximumBytes: Int
    private let storeValue: @Sendable (Value) -> (@Sendable () -> Value?)
    private let byteCost: @Sendable (Value) -> Int
    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []
    private var builds: [Key: Build] = [:]
    private var generation: UInt64 = 0

    package private(set) var cachedBytes = 0
    package private(set) var buildCount = 0
    package var entryCount: Int { entries.count }
    package var activeBuildCount: Int { builds.count }
    package var subscriberCount: Int { builds.values.reduce(0) { $0 + $1.subscribers.count } }

    package init(
        admission: WorkAdmission, maximumEntries: Int, maximumBytes: Int,
        byteCost: @escaping @Sendable (Value) -> Int
    ) {
        self.admission = admission
        self.maximumEntries = max(1, maximumEntries)
        self.maximumBytes = max(1, maximumBytes)
        self.byteCost = byteCost
        self.storeValue = { value in { value } }
    }

    /// Indexes values owned by active consumers; the cache never prolongs their lifetime.
    package init(admission: WorkAdmission, maximumWeakEntries: Int) where Value: AnyObject {
        self.admission = admission
        self.maximumEntries = max(1, maximumWeakEntries)
        self.maximumBytes = 0
        self.byteCost = { _ in 0 }
        self.storeValue = { value in { [weak value] in value } }
    }

    package func value(
        for key: Key, memory: WorkAdmission.MemoryRequest, urgency: WorkAdmission.Urgency = .normal,
        build: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        if let entry = entries[key] {
            order.removeAll { $0 == key }
            if let value = entry.getValue() {
                order.append(key)
                return value
            }
            entries.removeValue(forKey: key)
            order.removeAll { $0 == key }
            cachedBytes -= entry.bytes
        }

        let subscriber = UUID()
        let value: Value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if builds[key] != nil {
                    builds[key]?.subscribers[subscriber] = continuation
                } else {
                    let id = UUID()
                    let task = Task {
                        do {
                            let value = try await admission.run(
                                memory: memory, urgency: urgency, operation: build)
                            finish(key, id: id, result: .success(value))
                        } catch {
                            finish(key, id: id, result: .failure(error))
                        }
                    }
                    builds[key] = Build(
                        id: id, generation: generation, task: task, subscribers: [subscriber: continuation])
                    buildCount += 1
                }
            }
        } onCancel: {
            Task { await self.cancel(key, subscriber: subscriber) }
        }
        try Task.checkCancellation()
        return value
    }

    /// Shares async work whose provider already owns its processing admission.
    package func valueAsync(
        for key: Key, build: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        if let entry = entries[key] {
            order.removeAll { $0 == key }
            if let value = entry.getValue() {
                order.append(key)
                return value
            }
            entries.removeValue(forKey: key)
            order.removeAll { $0 == key }
            cachedBytes -= entry.bytes
        }

        let subscriber = UUID()
        let value: Value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if builds[key] != nil {
                    builds[key]?.subscribers[subscriber] = continuation
                } else {
                    let id = UUID()
                    let task = Task {
                        do {
                            finish(key, id: id, result: .success(try await build()))
                        } catch {
                            finish(key, id: id, result: .failure(error))
                        }
                    }
                    builds[key] = Build(
                        id: id, generation: generation, task: task, subscribers: [subscriber: continuation])
                    buildCount += 1
                }
            }
        } onCancel: {
            Task { await self.cancel(key, subscriber: subscriber) }
        }
        try Task.checkCancellation()
        return value
    }

    private func cancel(_ key: Key, subscriber: UUID) {
        guard let waiter = builds[key]?.subscribers.removeValue(forKey: subscriber) else { return }
        if builds[key]?.subscribers.isEmpty == true { builds.removeValue(forKey: key)?.task.cancel() }
        waiter.resume(throwing: CancellationError())
    }

    private func finish(_ key: Key, id: UUID, result: Result<Value, any Error>) {
        // The last subscriber may already have left and a newer request may now own this key.
        guard builds[key]?.id == id, let build = builds.removeValue(forKey: key) else { return }
        if build.generation == generation, case .success(let value) = result {
            let bytes = byteCost(value)
            if bytes <= maximumBytes {
                while cachedBytes > maximumBytes - bytes || order.count >= maximumEntries {
                    let oldest = order.removeFirst()
                    if let entry = entries.removeValue(forKey: oldest) { cachedBytes -= entry.bytes }
                }
                entries[key] = Entry(getValue: storeValue(value), bytes: bytes)
                order.append(key)
                cachedBytes += bytes
            }
        }
        for subscriber in build.subscribers.values { subscriber.resume(with: result) }
    }

    package func discardAll() {
        generation &+= 1
        entries.removeAll()
        order.removeAll()
        cachedBytes = 0
    }
}
