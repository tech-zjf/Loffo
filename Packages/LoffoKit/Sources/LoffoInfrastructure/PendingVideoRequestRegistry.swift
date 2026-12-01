import Foundation

/// Delegate-queue-owned admission table for AVFoundation's outstanding byte requests.
struct PendingVideoRequestRegistry<Value> {
    private let maximumCount: Int
    private var storage: [ObjectIdentifier: Value] = [:]

    var count: Int { storage.count }
    var values: Dictionary<ObjectIdentifier, Value>.Values { storage.values }
    subscript(_ key: ObjectIdentifier) -> Value? { storage[key] }

    init(maximumCount: Int) {
        precondition(maximumCount > 0)
        self.maximumCount = maximumCount
    }

    mutating func insert(_ value: Value, for key: ObjectIdentifier) -> Bool {
        guard storage.index(forKey: key) == nil, storage.count < maximumCount else { return false }
        storage[key] = value
        return true
    }

    @discardableResult mutating func removeValue(for key: ObjectIdentifier) -> Value? {
        storage.removeValue(forKey: key)
    }

    mutating func removeAll() {
        storage.removeAll(keepingCapacity: false)
    }
}
