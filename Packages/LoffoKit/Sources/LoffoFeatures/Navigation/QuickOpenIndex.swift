import Foundation
import LoffoDomain

final class QuickOpenIndex: Sendable {
    static let resultLimit = 200

    // Every grapheme occupies one byte position. The final byte value marks a
    // symbol stored in the overflow array, so byte offsets stay valid in the scorer.
    private static let overflowMarker = UInt8.max

    private struct Candidate: Sendable {
        let file: ProjectFile
        // Paths are appended in candidate order. The preceding ends are this path's starts.
        let byteEnd: Int
        let overflowEnd: Int
    }

    private struct ExtendedPath: Sequence, IteratorProtocol {
        var bytes: ArraySlice<UInt8>.Iterator
        let overflow: [UInt32]
        var overflowIndex: Int

        mutating func next() -> UInt32? {
            guard let byte = bytes.next() else { return nil }
            guard byte == QuickOpenIndex.overflowMarker else { return UInt32(byte) }
            defer { overflowIndex += 1 }
            return overflow[overflowIndex]
        }
    }

    private struct RankedMatch: Sendable {
        let file: ProjectFile
        let score: Int
        let position: Int
        let collationPath: String
    }

    private let identity = UUID()
    private let candidates: [Candidate]
    private let pathBytes: [UInt8]
    private let overflow: [UInt32]
    private let alphabet: [Character: UInt32]
    let searchWorkingBytes: Int

    private static let asciiAlphabet = Dictionary(
        uniqueKeysWithValues: (UInt8(0)...127).map { (Character(UnicodeScalar($0)), UInt32($0)) })

    // Keep ASCII separators directly comparable. Character equality in the dictionary
    // preserves canonical equivalence and treats a combined grapheme as one search position.
    private static func asciiCode(_ character: Character) -> UInt32? {
        // Character.asciiValue maps CR-LF to LF. The index distinguishes both.
        let bytes = character.utf8
        guard bytes.count == 1, let byte = bytes.first else { return nil }
        return UInt32(byte)
    }

    init(files: [ProjectFile]) {
        var candidates: [Candidate] = []
        var pathBytes: [UInt8] = []
        var overflow: [UInt32] = []
        var alphabet: [Character: UInt32] = [:]
        var longestPathBytes = 0
        candidates.reserveCapacity(files.count)
        for (index, file) in files.enumerated() {
            if index.isMultiple(of: 64), Self.currentTaskIsCancelled { break }
            let bytes = file.path.utf8
            longestPathBytes = max(longestPathBytes, bytes.count)
            // CR-LF is a single Swift Character; preserve grapheme positions for such filenames.
            if bytes.allSatisfy({ $0 < 128 && $0 != UInt8(ascii: "\r") }) {
                for byte in bytes {
                    pathBytes.append(
                        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte)
                }
            } else {
                if alphabet.isEmpty { alphabet = Self.asciiAlphabet }
                for character in file.path.lowercased() {
                    let code: UInt32
                    if let existing = Self.asciiCode(character) ?? alphabet[character] {
                        code = existing
                    } else {
                        // The alphabet starts with ASCII, including canonically equivalent spellings.
                        code = UInt32(alphabet.count)
                        alphabet[character] = code
                    }
                    if code < Self.overflowMarker {
                        pathBytes.append(UInt8(code))
                    } else {
                        pathBytes.append(Self.overflowMarker)
                        overflow.append(code)
                    }
                }
            }
            candidates.append(Candidate(file: file, byteEnd: pathBytes.count, overflowEnd: overflow.count))
        }
        self.candidates = candidates
        self.pathBytes = pathBytes
        self.overflow = overflow
        self.alphabet = alphabet
        // One history copy plus the collation operands in the bounded heap and current candidate.
        searchWorkingBytes =
            QuickOpenTieHistory.workingBytes(for: candidates.count)
            + (Self.resultLimit + 2) * (128 + 3 * longestPathBytes)
    }

    func matching(_ query: String) -> [ProjectFile] {
        search(query).files
    }

    func search(_ query: String) -> QuickOpenSearchResults {
        var history = QuickOpenTieHistory()
        return search(query, reusing: &history)
    }

    func search(_ query: String, reusing history: inout QuickOpenTieHistory) -> QuickOpenSearchResults {
        let folded = query.lowercased().precomposedStringWithCanonicalMapping
        guard !folded.isEmpty, let symbols = encodedGraphemes(in: folded) else {
            return QuickOpenSearchResults(files: [], hasMore: false)
        }
        let byteNeedle = symbols.allSatisfy { $0 < Self.overflowMarker } ? symbols.map { UInt8($0) } : nil
        let locale = Locale.current
        history.prepare(for: identity, locale: locale)

        // Keep only the best visible rows plus one sentinel to tell the user to refine the query.
        // This bounds sorting, SwiftUI identity work, and scroll layout for broad searches.
        let capacity = Self.resultLimit + 1
        var best: [RankedMatch] = []
        best.reserveCapacity(capacity)
        var byteStart = 0
        var overflowStart = 0
        for (candidateIndex, candidate) in candidates.enumerated() {
            if candidateIndex.isMultiple(of: 64), Self.currentTaskIsCancelled {
                return QuickOpenSearchResults(files: [], hasMore: false)
            }
            defer {
                byteStart = candidate.byteEnd
                overflowStart = candidate.overflowEnd
            }
            let score: Int?
            let bytes = pathBytes[byteStart..<candidate.byteEnd]
            if let byteNeedle {
                score = Self.score(
                    bytes, count: bytes.count, needle: byteNeedle, isSeparator: Self.isSeparator)
            } else if overflowStart < candidate.overflowEnd {
                let extended = ExtendedPath(
                    bytes: bytes.makeIterator(), overflow: overflow, overflowIndex: overflowStart)
                score = Self.score(extended, count: bytes.count, needle: symbols) { code in
                    code < 128 && Self.isSeparator(UInt8(code))
                }
            } else {
                continue
            }
            guard let score else { continue }
            if best.count == capacity {
                let cutoff = best[0]
                if score < cutoff.score { continue }
                if score == cutoff.score, history.hasRejected(candidateIndex, against: cutoff.position) {
                    continue
                }
            }
            let match = RankedMatch(
                file: candidate.file, score: score, position: candidateIndex,
                collationPath: Self.collationPath(candidate.file.path, graphemeCount: bytes.count))
            if best.count < capacity {
                best.append(match)
                siftUp(&best, from: best.count - 1)
            } else {
                let cutoff = best[0]
                if outranks(match, cutoff) {
                    best[0] = match
                    siftDown(&best, from: 0)
                } else {
                    history.reject(candidateIndex, against: cutoff.position, candidateCount: candidates.count)
                }
            }
        }
        guard !Self.currentTaskIsCancelled else {
            return QuickOpenSearchResults(files: [], hasMore: false)
        }
        best.sort(by: outranks)
        if locale != Locale.current { history = QuickOpenTieHistory() }
        let hasMore = best.count > Self.resultLimit
        return QuickOpenSearchResults(
            files: best.prefix(Self.resultLimit).map(\.file), hasMore: hasMore)
    }

    static func collationPath(_ original: String, graphemeCount: Int) -> String {
        let utf8 = original.utf8
        // Core Foundation can compare its own long, multibyte strings without
        // requesting UTF-16 fragments repeatedly from Swift's UTF-8 storage.
        guard utf8.count >= 64, utf8.count > graphemeCount else { return original }
        // Pass code units so a leading U+FEFF is preserved as part of the filename.
        return Array(original.utf16).withUnsafeBufferPointer { units in
            guard let start = units.baseAddress else { return original }
            return NSString(characters: start, length: units.count) as String
        }
    }

    private func encodedGraphemes(in folded: String) -> [UInt32]? {
        var codes: [UInt32] = []
        for character in folded {
            guard let code = Self.asciiCode(character) ?? alphabet[character] else { return nil }
            codes.append(code)
        }
        return codes
    }

    private static func isSeparator(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "/"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"), UInt8(ascii: " "):
            true
        default: false
        }
    }

    private static func score<Path: Sequence>(
        _ path: Path, count: Int, needle: [Path.Element], isSeparator: (Path.Element) -> Bool
    ) -> Int? where Path.Element: Equatable {
        var next = 0
        var previousMatch = -2
        var previous = needle[0]
        var score = 0
        for (offset, symbol) in path.enumerated() {
            defer { previous = symbol }
            guard symbol == needle[next] else { continue }
            let segmentStart = offset == 0 || isSeparator(previous)
            score += segmentStart ? 12 : 1
            if offset == previousMatch + 1 { score += 8 }
            score -= offset / 24
            next += 1
            if next == needle.count { return score - count / 64 }
            previousMatch = offset
        }
        return nil
    }

    private func siftUp(_ heap: inout [RankedMatch], from index: Int) {
        var child = index
        while child > 0 {
            let parent = (child - 1) / 2
            guard isWorse(heap[child], than: heap[parent]) else { return }
            heap.swapAt(child, parent)
            child = parent
        }
    }

    private func siftDown(_ heap: inout [RankedMatch], from index: Int) {
        var parent = index
        while true {
            let left = parent * 2 + 1
            let right = left + 1
            var worst = parent
            if left < heap.count, isWorse(heap[left], than: heap[worst]) { worst = left }
            if right < heap.count, isWorse(heap[right], than: heap[worst]) { worst = right }
            guard worst != parent else { return }
            heap.swapAt(parent, worst)
            parent = worst
        }
    }

    private func outranks(_ lhs: RankedMatch, _ rhs: RankedMatch) -> Bool {
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        return lhs.collationPath.localizedStandardCompare(rhs.collationPath) == .orderedAscending
    }

    private func isWorse(_ lhs: RankedMatch, than rhs: RankedMatch) -> Bool {
        outranks(rhs, lhs)
    }

    private static var currentTaskIsCancelled: Bool {
        withUnsafeCurrentTask { $0?.isCancelled ?? false }
    }
}

/// One exact cutoff decision per candidate. The panel carries it between queries on the same index.
struct QuickOpenTieHistory: Sendable {
    private var index: UUID?
    private var locale: Locale?
    private var rejectedBy: [UInt16] = []

    fileprivate static func workingBytes(for candidateCount: Int) -> Int {
        candidateCount <= Int(UInt16.max) ? candidateCount * MemoryLayout<UInt16>.stride : 0
    }

    fileprivate mutating func prepare(for index: UUID, locale: Locale) {
        guard self.index != index || self.locale != locale else { return }
        self.index = index
        self.locale = locale
        rejectedBy = []
    }

    fileprivate func hasRejected(_ candidate: Int, against cutoff: Int) -> Bool {
        !rejectedBy.isEmpty && Int(rejectedBy[candidate]) == cutoff + 1
    }

    fileprivate mutating func reject(_ candidate: Int, against cutoff: Int, candidateCount: Int) {
        guard Self.workingBytes(for: candidateCount) > 0 else { return }
        if rejectedBy.isEmpty { rejectedBy = Array(repeating: 0, count: candidateCount) }
        // Zero means unknown. This entry is usable only when the same candidate is the heap cutoff.
        rejectedBy[candidate] = UInt16(cutoff + 1)
    }
}

struct QuickOpenSearchResults: Sendable {
    let files: [ProjectFile]
    let hasMore: Bool
}
