import Darwin
import Foundation
import LoffoDomain
import LoffoProcessing
import os

/// Compact 256-bit inline Bloom signature over case-folded ASCII (and exact UTF-8) trigrams.
/// Guaranteed zero false negatives: if `containsAll(of: queryMask)` is false, the file cannot match.
package struct TrigramBloom256: Equatable, Sendable {
    package var w0: UInt64 = 0
    package var w1: UInt64 = 0
    package var w2: UInt64 = 0
    package var w3: UInt64 = 0

    package static let empty = TrigramBloom256()

    package var isEmpty: Bool { (w0 | w1 | w2 | w3) == 0 }

    @inline(__always)
    package func containsAll(of mask: TrigramBloom256) -> Bool {
        (w0 & mask.w0) == mask.w0
            && (w1 & mask.w1) == mask.w1
            && (w2 & mask.w2) == mask.w2
            && (w3 & mask.w3) == mask.w3
    }

    @inline(__always)
    package mutating func insertTrigram(_ a: UInt8, _ b: UInt8, _ c: UInt8) {
        let f0 = Self.foldASCII(a)
        let f1 = Self.foldASCII(b)
        let f2 = Self.foldASCII(c)
        let h1 =
            (UInt32(f0) &* 2_654_435_761)
            ^ (UInt32(f1) &* 2_246_822_519)
            ^ (UInt32(f2) &* 3_266_489_917)
        let h2 =
            (UInt32(f0) &* 3_266_489_917)
            &+ (UInt32(f1) &* 668_265_263)
            &+ (UInt32(f2) &* 374_761_393)
        setBit(Int((h1 >> 24) ^ (h1 & 0xFF)) & 255)
        setBit(Int((h2 >> 24) ^ (h2 & 0xFF)) & 255)
    }

    @inline(__always)
    private mutating func setBit(_ bit: Int) {
        let shift = UInt64(bit & 63)
        let mask: UInt64 = 1 << shift
        switch bit >> 6 {
        case 0: w0 |= mask
        case 1: w1 |= mask
        case 2: w2 |= mask
        default: w3 |= mask
        }
    }

    @inline(__always)
    private static func foldASCII(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? (byte &+ 0x20) : byte
    }

    package static func build(from data: Data) -> TrigramBloom256 {
        var sig = TrigramBloom256()
        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = raw.count
            guard count >= 3 else { return }
            var i = 0
            let end = count - 2
            while i < end {
                let b0 = ptr[i]
                let b1 = ptr[i + 1]
                let b2 = ptr[i + 2]
                // Newlines never match inside single-line search queries.
                if b0 != 0x0A && b0 != 0x0D && b1 != 0x0A && b1 != 0x0D && b2 != 0x0A && b2 != 0x0D {
                    sig.insertTrigram(b0, b1, b2)
                }
                i &+= 1
            }
        }
        return sig
    }

    /// Extracts provably mandatory trigrams for `query`. Any uncertainty yields fewer bits (never false negatives).
    package static func queryMask(for query: ProjectSearchQuery) -> TrigramBloom256 {
        guard !query.text.isEmpty else { return .empty }
        if !query.isRegex {
            var mask = TrigramBloom256()
            appendLiteralRun(query.text, caseSensitive: query.isCaseSensitive, into: &mask)
            return mask
        }
        // Conservative regex required-literal extractor: bail out on alternation or brace quantifiers.
        let pattern = query.text
        if pattern.contains("|") || pattern.contains("{") { return .empty }
        var mask = TrigramBloom256()
        var currentRun = ""
        var index = pattern.startIndex
        let metaSet: Set<Character> = [".", "^", "$", "*", "+", "?", "(", ")", "[", "]", "{", "}", "|"]

        func flushRun() {
            if currentRun.utf8.count >= 3 {
                appendLiteralRun(currentRun, caseSensitive: query.isCaseSensitive, into: &mask)
            }
            currentRun.removeAll(keepingCapacity: true)
        }

        while index < pattern.endIndex {
            let ch = pattern[index]
            if ch == "\\" {
                let nextIdx = pattern.index(after: index)
                guard nextIdx < pattern.endIndex else {
                    flushRun()
                    break
                }
                let escaped = pattern[nextIdx]
                if metaSet.contains(escaped) || escaped == "/" || escaped == "\\" {
                    currentRun.append(escaped)
                } else {
                    flushRun()
                }
                index = pattern.index(after: nextIdx)
                continue
            }
            if ch == "[" {
                flushRun()
                index = pattern.index(after: index)
                while index < pattern.endIndex {
                    if pattern[index] == "\\" {
                        let after = pattern.index(after: index)
                        index = after < pattern.endIndex ? pattern.index(after: after) : pattern.endIndex
                        continue
                    }
                    if pattern[index] == "]" {
                        index = pattern.index(after: index)
                        break
                    }
                    index = pattern.index(after: index)
                }
                continue
            }
            if ch == "?" || ch == "*" {
                // Zero-occurrence quantifier makes the immediately preceding atom optional.
                if !currentRun.isEmpty { currentRun.removeLast() }
                flushRun()
                index = pattern.index(after: index)
                continue
            }
            if ch == "+" {
                // Preceding atom is required at least once; flush so repeated occurrences aren't assumed contiguous.
                flushRun()
                index = pattern.index(after: index)
                continue
            }
            if metaSet.contains(ch) {
                flushRun()
                index = pattern.index(after: index)
                continue
            }
            currentRun.append(ch)
            index = pattern.index(after: index)
        }
        flushRun()
        return mask
    }

    private static func appendLiteralRun(
        _ run: String, caseSensitive: Bool, into mask: inout TrigramBloom256
    ) {
        let bytes = Array(run.utf8)
        guard bytes.count >= 3 else { return }
        for i in 0...(bytes.count - 3) {
            let b0 = bytes[i]
            let b1 = bytes[i + 1]
            let b2 = bytes[i + 2]
            if b0 == 0x0A || b0 == 0x0D || b1 == 0x0A || b1 == 0x0D || b2 == 0x0A || b2 == 0x0D {
                continue
            }
            // Non-ASCII case folding can change UTF-8 byte sequences (e.g. Ä vs ä); only require
            // pure-ASCII trigrams when matching case-insensitively.
            if !caseSensitive && (b0 >= 0x80 || b1 >= 0x80 || b2 >= 0x80) {
                continue
            }
            mask.insertTrigram(b0, b1, b2)
        }
    }
}

/// Bounded in-memory `(dev, ino, size, mtime)`-verified trigram index backed by `RetainedByteLedger`.
/// Holds zero disk state and drops cleanly under OS memory pressure.
final class ProjectSearchTrigramCache: Sendable {
    static let maximumEntries = 32_768
    private static let estimatedBytesPerEntry = 112
    private static let leaseQuantumBytes = 256 * 1_024

    struct FileStatKey: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    enum ProbeOutcome: Sendable {
        case knownBinary
        case definitelyNoMatch
        case mustRead(FileStatKey?)
    }

    private struct CacheKey: Hashable, Sendable {
        let rootPath: String
        let relativePath: String
    }

    private struct Entry: Sendable {
        let stat: FileStatKey
        let isBinary: Bool
        let bloom: TrigramBloom256
    }

    private struct State: Sendable {
        var entries: [CacheKey: Entry] = [:]
        var ring: [CacheKey] = []
        var hand = 0
        var leases: [RetainedByteLease] = []
        var reservedBytes = 0
    }

    private let ledger: RetainedByteLedger
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(retainedBytes: RetainedByteLedger) {
        self.ledger = retainedBytes
    }

    var entryCount: Int { state.withLock { $0.entries.count } }

    func discardAll() {
        // Releasing leases outside the lock keeps lock ordering clean with RetainedByteLedger.
        let released: [RetainedByteLease] = state.withLock { st in
            st.entries.removeAll()
            st.ring.removeAll()
            st.hand = 0
            st.reservedBytes = 0
            let old = st.leases
            st.leases = []
            return old
        }
        _ = released
    }

    func releaseWorkspace(canonicalRootPath: String) {
        let released: [RetainedByteLease] = state.withLock { st in
            let beforeCount = st.entries.count
            st.entries = st.entries.filter { $0.key.rootPath != canonicalRootPath }
            guard st.entries.count != beforeCount else { return [] }
            st.ring = Array(st.entries.keys)
            st.hand = 0
            let requiredBytes = st.entries.count * Self.estimatedBytesPerEntry
            let neededLeases =
                requiredBytes == 0
                ? 0 : (requiredBytes + Self.leaseQuantumBytes - 1) / Self.leaseQuantumBytes
            guard st.leases.count > neededLeases else { return [] }
            let excess = Array(st.leases[neededLeases...])
            st.leases.removeSubrange(neededLeases...)
            st.reservedBytes = st.leases.count * Self.leaseQuantumBytes
            return excess
        }
        _ = released
    }

    func probe(
        canonicalRootPath: String,
        relativePath: String,
        queryMask: TrigramBloom256
    ) -> ProbeOutcome {
        let fullPath = canonicalRootPath + "/" + relativePath
        var st = Darwin.stat()
        guard Darwin.lstat(fullPath, &st) == 0 else {
            return .mustRead(nil)
        }
        // Symlinks and non-regular files always defer to StableFileReader's policy checks.
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            return .mustRead(nil)
        }
        guard st.st_size >= 0 && st.st_size <= off_t(TextLimits.bytes) else {
            return .mustRead(nil)
        }
        let statKey = FileStatKey(
            device: st.st_dev,
            inode: st.st_ino,
            size: st.st_size,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec)
        let key = CacheKey(rootPath: canonicalRootPath, relativePath: relativePath)
        let cached: Entry? = state.withLock { $0.entries[key] }
        guard let cached, cached.stat == statKey else {
            return .mustRead(statKey)
        }
        if cached.isBinary {
            return .knownBinary
        }
        if !queryMask.isEmpty && !cached.bloom.containsAll(of: queryMask) {
            return .definitelyNoMatch
        }
        return .mustRead(statKey)
    }

    func record(
        canonicalRootPath: String,
        relativePath: String,
        statKey: FileStatKey,
        isBinary: Bool,
        bloom: TrigramBloom256
    ) async {
        let key = CacheKey(rootPath: canonicalRootPath, relativePath: relativePath)
        let entry = Entry(stat: statKey, isBinary: isBinary, bloom: bloom)

        let needsMoreLease: Bool = state.withLock { st in
            if st.entries[key] != nil {
                st.entries[key] = entry
                return false
            }
            if st.entries.count >= Self.maximumEntries {
                evictOne(&st)
                st.entries[key] = entry
                st.ring.append(key)
                return false
            }
            let requiredBytes = (st.entries.count + 1) * Self.estimatedBytesPerEntry
            return requiredBytes > st.reservedBytes
        }

        if needsMoreLease {
            let newLease = try? await ledger.retain(
                bytes: Self.leaseQuantumBytes, category: .searchIndex)
            state.withLock { st in
                if let newLease {
                    st.leases.append(newLease)
                    st.reservedBytes += Self.leaseQuantumBytes
                }
                if st.entries[key] != nil {
                    st.entries[key] = entry
                    return
                }
                let requiredBytes = (st.entries.count + 1) * Self.estimatedBytesPerEntry
                if st.entries.count >= Self.maximumEntries || requiredBytes > st.reservedBytes {
                    guard !st.entries.isEmpty else { return }
                    evictOne(&st)
                }
                st.entries[key] = entry
                st.ring.append(key)
            }
            return
        }

        state.withLock { st in
            if st.entries[key] == nil {
                if st.entries.count >= Self.maximumEntries {
                    evictOne(&st)
                }
                st.ring.append(key)
            }
            st.entries[key] = entry
        }
    }

    private func evictOne(_ st: inout State) {
        guard !st.ring.isEmpty else { return }
        while !st.ring.isEmpty {
            if st.hand >= st.ring.count { st.hand = 0 }
            let victim = st.ring[st.hand]
            st.hand += 1
            if st.entries.removeValue(forKey: victim) != nil {
                if st.ring.count > Self.maximumEntries * 2 {
                    st.ring = Array(st.entries.keys)
                    st.hand = 0
                }
                break
            }
        }
    }
}
