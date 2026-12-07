struct ExpandedFileTreePaths: ExpressibleByArrayLiteral, Equatable, Sendable {
    private var buckets: [UInt64: [[UInt8]]] = [:]
    private(set) var count = 0

    init() {}

    init(arrayLiteral elements: String...) {
        for element in elements { _ = insert(element[...]) }
    }

    var isEmpty: Bool { count == 0 }

    func contains(_ path: Substring) -> Bool {
        contains(path.utf8)
    }

    private func contains(_ bytes: some Sequence<UInt8>) -> Bool {
        guard let candidates = buckets[Self.hash(bytes)] else { return false }
        return candidates.contains { $0.elementsEqual(bytes) }
    }

    @discardableResult
    mutating func insert(_ path: Substring) -> Bool {
        insert(path.utf8)
    }

    private mutating func insert(_ bytes: some Sequence<UInt8>) -> Bool {
        let key = Self.hash(bytes)
        if buckets[key, default: []].contains(where: { $0.elementsEqual(bytes) }) { return false }
        buckets[key, default: []].append(Array(bytes))
        count += 1
        return true
    }

    mutating func remove(_ path: Substring) {
        let bytes = path.utf8
        let key = Self.hash(bytes)
        guard var candidates = buckets[key],
            let index = candidates.firstIndex(where: { $0.elementsEqual(bytes) })
        else { return }
        candidates.remove(at: index)
        if candidates.isEmpty {
            buckets.removeValue(forKey: key)
        } else {
            buckets[key] = candidates
        }
        count -= 1
    }

    mutating func formUnion(_ other: Self) {
        for bucket in other.buckets.values {
            for bytes in bucket { _ = insert(bytes) }
        }
    }

    func isSubset(of other: Self) -> Bool {
        buckets.values.allSatisfy { bucket in
            bucket.allSatisfy { other.contains($0) }
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.count == rhs.count && lhs.isSubset(of: rhs)
    }

    private static func hash(_ bytes: some Sequence<UInt8>) -> UInt64 {
        bytes.reduce(14_695_981_039_346_656_037) { hash, byte in
            (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
    }
}
