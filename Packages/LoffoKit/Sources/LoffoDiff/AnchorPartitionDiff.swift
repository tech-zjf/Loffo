import Foundation

/// Splits large changed regions along unique (Patience) or low-frequency structural (Histogram)
/// anchor lines so multi-function refactors stay exact and human-aligned within bounded memory.
enum AnchorPartitionDiff {
    enum Step {
        case context(oldIndex: Int, newIndex: Int)
        case added(newIndex: Int)
        case removed(oldIndex: Int)
    }

    struct Outcome {
        let steps: [Step]
        let isCoarse: Bool
    }

    private enum WorkItem {
        case anchorRange(oldStart: Int, newStart: Int, count: Int)
        case subrange(aLo: Int, aHi: Int, bLo: Int, bHi: Int, depth: Int)
    }

    private struct AnchorBlock {
        var oldStart: Int
        var newStart: Int
        var count: Int
    }

    private static let maximumPartitionDepth = 48
    private static let maximumHistogramFrequency = 32
    private static let localMyersCap = 96

    static func compare(
        old: [String],
        new: [String],
        ignoreWhitespace: Bool,
        cellBudget: Int,
        myersDistanceBudget: Int,
        anchorLineBudget: Int
    ) throws -> Outcome? {
        guard anchorLineBudget > 0,
            old.count <= anchorLineBudget,
            new.count <= anchorLineBudget,
            cellBudget > 1 || myersDistanceBudget > 0
        else {
            return nil
        }

        let interned = try internLines(old: old, new: new, ignoreWhitespace: ignoreWhitespace)
        let uniqueCount = interned.uniqueCount
        guard uniqueCount > 0 else { return nil }

        var oldCounts = [Int](repeating: 0, count: uniqueCount)
        var newCounts = [Int](repeating: 0, count: uniqueCount)
        var firstOldPos = [Int](repeating: -1, count: uniqueCount)
        var firstNewPos = [Int](repeating: -1, count: uniqueCount)
        var touchedIDs: [Int] = []
        touchedIDs.reserveCapacity(min(uniqueCount, 1_024))

        var steps: [Step] = []
        steps.reserveCapacity(old.count + new.count)
        var hasCoarseSegment = false

        var stack: [WorkItem] = [
            .subrange(aLo: 0, aHi: old.count, bLo: 0, bHi: new.count, depth: 0)
        ]

        let oldIDs = interned.oldIDs
        let newIDs = interned.newIDs
        let isNonBlank = interned.isNonBlank
        let localMyersLimit = min(myersDistanceBudget, localMyersCap)

        while let item = stack.popLast() {
            try Task.checkCancellation()
            switch item {
            case .anchorRange(let oldStart, let newStart, let count):
                for offset in 0..<count {
                    steps.append(.context(oldIndex: oldStart + offset, newIndex: newStart + offset))
                }

            case .subrange(var aLo, var aHi, var bLo, var bHi, let depth):
                while aLo < aHi, bLo < bHi, oldIDs[aLo] == newIDs[bLo] {
                    steps.append(.context(oldIndex: aLo, newIndex: bLo))
                    aLo += 1
                    bLo += 1
                }
                var suffixCount = 0
                while aLo < aHi - suffixCount, bLo < bHi - suffixCount,
                    oldIDs[aHi - 1 - suffixCount] == newIDs[bHi - 1 - suffixCount]
                {
                    suffixCount += 1
                }
                if suffixCount > 0 {
                    aHi -= suffixCount
                    bHi -= suffixCount
                    stack.append(
                        .anchorRange(oldStart: aHi, newStart: bHi, count: suffixCount))
                }

                if aLo == aHi {
                    for j in bLo..<bHi { steps.append(.added(newIndex: j)) }
                    continue
                }
                if bLo == bHi {
                    for i in aLo..<aHi { steps.append(.removed(oldIndex: i)) }
                    continue
                }

                let m = aHi - aLo
                let n = bHi - bLo
                let cells = (m + 1).multipliedReportingOverflow(by: n + 1)
                if !cells.overflow && cells.partialValue <= cellBudget {
                    try appendExactMatrix(
                        oldIDs: oldIDs, newIDs: newIDs,
                        aLo: aLo, aHi: aHi, bLo: bLo, bHi: bHi,
                        cellCount: cells.partialValue, into: &steps)
                    continue
                }

                if localMyersLimit > 0,
                    let myersResult = try myersOnIDs(
                        oldIDs: oldIDs, newIDs: newIDs,
                        aLo: aLo, aHi: aHi, bLo: bLo, bHi: bHi,
                        maximumDistance: localMyersLimit)
                {
                    steps.append(contentsOf: myersResult)
                    continue
                }

                if depth < maximumPartitionDepth {
                    let blocks = try findAnchorBlocks(
                        oldIDs: oldIDs, newIDs: newIDs, isNonBlank: isNonBlank,
                        aLo: aLo, aHi: aHi, bLo: bLo, bHi: bHi,
                        oldCounts: &oldCounts, newCounts: &newCounts,
                        firstOldPos: &firstOldPos, firstNewPos: &firstNewPos,
                        touchedIDs: &touchedIDs)
                    if !blocks.isEmpty {
                        pushPartitionedItems(
                            blocks: blocks,
                            aLo: aLo, aHi: aHi, bLo: bLo, bHi: bHi,
                            nextDepth: depth + 1,
                            onto: &stack)
                        continue
                    }
                }

                // Unanchorable region exceeding both exact matrix and Myers budgets.
                hasCoarseSegment = true
                for i in aLo..<aHi { steps.append(.removed(oldIndex: i)) }
                for j in bLo..<bHi { steps.append(.added(newIndex: j)) }
            }
        }

        return Outcome(steps: steps, isCoarse: hasCoarseSegment)
    }

    private static func pushPartitionedItems(
        blocks: [AnchorBlock],
        aLo: Int, aHi: Int, bLo: Int, bHi: Int,
        nextDepth: Int,
        onto stack: inout [WorkItem]
    ) {
        // Push in reverse document order so LIFO popping emits steps from top to bottom.
        if let last = blocks.last {
            let tailA = last.oldStart + last.count
            let tailB = last.newStart + last.count
            if tailA < aHi || tailB < bHi {
                stack.append(
                    .subrange(aLo: tailA, aHi: aHi, bLo: tailB, bHi: bHi, depth: nextDepth))
            }
        }
        for idx in stride(from: blocks.count - 1, through: 0, by: -1) {
            let block = blocks[idx]
            stack.append(
                .anchorRange(
                    oldStart: block.oldStart, newStart: block.newStart, count: block.count))
            let prevEndA = idx > 0 ? (blocks[idx - 1].oldStart + blocks[idx - 1].count) : aLo
            let prevEndB = idx > 0 ? (blocks[idx - 1].newStart + blocks[idx - 1].count) : bLo
            if prevEndA < block.oldStart || prevEndB < block.newStart {
                stack.append(
                    .subrange(
                        aLo: prevEndA, aHi: block.oldStart,
                        bLo: prevEndB, bHi: block.newStart,
                        depth: nextDepth))
            }
        }
    }

    private static func findAnchorBlocks(
        oldIDs: [Int],
        newIDs: [Int],
        isNonBlank: [Bool],
        aLo: Int, aHi: Int,
        bLo: Int, bHi: Int,
        oldCounts: inout [Int],
        newCounts: inout [Int],
        firstOldPos: inout [Int],
        firstNewPos: inout [Int],
        touchedIDs: inout [Int]
    ) throws -> [AnchorBlock] {
        touchedIDs.removeAll(keepingCapacity: true)
        defer {
            for id in touchedIDs {
                oldCounts[id] = 0
                newCounts[id] = 0
                firstOldPos[id] = -1
                firstNewPos[id] = -1
            }
        }

        for i in aLo..<aHi {
            if (i - aLo).isMultiple(of: 1_024) { try Task.checkCancellation() }
            let id = oldIDs[i]
            if oldCounts[id] == 0 && newCounts[id] == 0 {
                touchedIDs.append(id)
            }
            if oldCounts[id] == 0 {
                firstOldPos[id] = i
            }
            oldCounts[id] += 1
        }
        for j in bLo..<bHi {
            if (j - bLo).isMultiple(of: 1_024) { try Task.checkCancellation() }
            let id = newIDs[j]
            guard id >= 0 else { continue }
            if oldCounts[id] == 0 && newCounts[id] == 0 {
                touchedIDs.append(id)
            }
            if newCounts[id] == 0 {
                firstNewPos[id] = j
            }
            newCounts[id] += 1
        }

        // 1. Patience unique non-blank anchors (fallback to any unique line if none are non-blank).
        var uniqueStructuralPairs: [(oldIdx: Int, newIdx: Int)] = []
        var uniqueAnyPairs: [(oldIdx: Int, newIdx: Int)] = []
        for i in aLo..<aHi {
            let id = oldIDs[i]
            if oldCounts[id] == 1 && newCounts[id] == 1 {
                let pair = (oldIdx: i, newIdx: firstNewPos[id])
                uniqueAnyPairs.append(pair)
                if isNonBlank[id] {
                    uniqueStructuralPairs.append(pair)
                }
            }
        }

        let chosenUnique =
            !uniqueStructuralPairs.isEmpty ? uniqueStructuralPairs : uniqueAnyPairs
        if !chosenUnique.isEmpty {
            let lis = longestIncreasingSubsequence(chosenUnique)
            let coalesced = coalesceAndExpandAnchors(
                lis,
                oldIDs: oldIDs, newIDs: newIDs,
                aLo: aLo, aHi: aHi, bLo: bLo, bHi: bHi)
            if !coalesced.isEmpty {
                return coalesced
            }
        }

        // 2. Histogram low-frequency non-blank anchor split (Git xhistogram strategy).
        var bestID = -1
        var bestCombinedCount = Int.max
        for id in touchedIDs where isNonBlank[id] {
            let oc = oldCounts[id]
            let nc = newCounts[id]
            guard oc > 0, nc > 0,
                oc <= maximumHistogramFrequency,
                nc <= maximumHistogramFrequency
            else { continue }
            let sum = oc + nc
            if sum < bestCombinedCount {
                bestCombinedCount = sum
                bestID = id
            }
        }

        guard bestID >= 0 else { return [] }

        var oldPositions: [Int] = []
        oldPositions.reserveCapacity(oldCounts[bestID])
        for i in aLo..<aHi where oldIDs[i] == bestID {
            oldPositions.append(i)
        }
        var newPositions: [Int] = []
        newPositions.reserveCapacity(newCounts[bestID])
        for j in bLo..<bHi where newIDs[j] == bestID {
            newPositions.append(j)
        }

        var bestBlock: AnchorBlock?
        var bestScore = 0
        for oi in oldPositions {
            if let existing = bestBlock,
                oi >= existing.oldStart && oi < existing.oldStart + existing.count
            {
                continue
            }
            for nj in newPositions {
                var oldStart = oi
                var newStart = nj
                while oldStart > aLo, newStart > bLo,
                    oldIDs[oldStart - 1] == newIDs[newStart - 1]
                {
                    oldStart -= 1
                    newStart -= 1
                }
                var oldEnd = oi + 1
                var newEnd = nj + 1
                while oldEnd < aHi, newEnd < bHi,
                    oldIDs[oldEnd] == newIDs[newEnd]
                {
                    oldEnd += 1
                    newEnd += 1
                }
                let runCount = oldEnd - oldStart
                // Avoid splitting on a single noisy brace repeated dozens of times.
                guard runCount >= 2 || bestCombinedCount <= 8 else { continue }
                var nonBlankCount = 0
                for k in oldStart..<oldEnd where isNonBlank[oldIDs[k]] {
                    nonBlankCount += 1
                }
                let score = runCount + nonBlankCount * 2
                if score > bestScore {
                    bestScore = score
                    bestBlock = AnchorBlock(
                        oldStart: oldStart, newStart: newStart, count: runCount)
                }
            }
        }

        if let bestBlock {
            return [bestBlock]
        }
        return []
    }

    /// Standard O(K log K) Patience LIS over `newIdx` given strictly increasing `oldIdx`.
    private static func longestIncreasingSubsequence(
        _ pairs: [(oldIdx: Int, newIdx: Int)]
    ) -> [(oldIdx: Int, newIdx: Int)] {
        guard pairs.count > 1 else { return pairs }
        var tailIndices: [Int] = []
        tailIndices.reserveCapacity(pairs.count)
        var predecessors = [Int](repeating: -1, count: pairs.count)

        for (idx, pair) in pairs.enumerated() {
            var lo = 0
            var hi = tailIndices.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if pairs[tailIndices[mid]].newIdx < pair.newIdx {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            if lo > 0 {
                predecessors[idx] = tailIndices[lo - 1]
            }
            if lo == tailIndices.count {
                tailIndices.append(idx)
            } else {
                tailIndices[lo] = idx
            }
        }

        var result: [(oldIdx: Int, newIdx: Int)] = []
        result.reserveCapacity(tailIndices.count)
        var cursor = tailIndices.last ?? -1
        while cursor >= 0 {
            result.append(pairs[cursor])
            cursor = predecessors[cursor]
        }
        result.reverse()
        return result
    }

    private static func coalesceAndExpandAnchors(
        _ anchors: [(oldIdx: Int, newIdx: Int)],
        oldIDs: [Int],
        newIDs: [Int],
        aLo: Int, aHi: Int,
        bLo: Int, bHi: Int
    ) -> [AnchorBlock] {
        var blocks: [AnchorBlock] = []
        blocks.reserveCapacity(anchors.count)

        for anchor in anchors {
            if let last = blocks.last,
                anchor.oldIdx < last.oldStart + last.count
                    || anchor.newIdx < last.newStart + last.count
            {
                continue
            }
            let minOld = blocks.last.map { $0.oldStart + $0.count } ?? aLo
            let minNew = blocks.last.map { $0.newStart + $0.count } ?? bLo

            var oldStart = anchor.oldIdx
            var newStart = anchor.newIdx
            while oldStart > minOld, newStart > minNew,
                oldIDs[oldStart - 1] == newIDs[newStart - 1]
            {
                oldStart -= 1
                newStart -= 1
            }

            var oldEnd = anchor.oldIdx + 1
            var newEnd = anchor.newIdx + 1
            while oldEnd < aHi, newEnd < bHi,
                oldIDs[oldEnd] == newIDs[newEnd]
            {
                oldEnd += 1
                newEnd += 1
            }
            blocks.append(
                AnchorBlock(oldStart: oldStart, newStart: newStart, count: oldEnd - oldStart))
        }
        return blocks
    }

    private static func appendExactMatrix(
        oldIDs: [Int],
        newIDs: [Int],
        aLo: Int, aHi: Int,
        bLo: Int, bHi: Int,
        cellCount: Int,
        into steps: inout [Step]
    ) throws {
        let m = aHi - aLo
        let n = bHi - bLo
        let width = n + 1
        var lengths = [Int32](repeating: 0, count: cellCount)
        for i in stride(from: m - 1, through: 0, by: -1) {
            if i.isMultiple(of: 16) { try Task.checkCancellation() }
            let oid = oldIDs[aLo + i]
            let rowOffset = i * width
            let nextRowOffset = (i + 1) * width
            for j in stride(from: n - 1, through: 0, by: -1) {
                lengths[rowOffset + j] =
                    oid == newIDs[bLo + j]
                    ? 1 + lengths[nextRowOffset + j + 1]
                    : max(lengths[nextRowOffset + j], lengths[rowOffset + j + 1])
            }
        }
        var i = 0
        var j = 0
        while i < m || j < n {
            if (i + j).isMultiple(of: 1_024) { try Task.checkCancellation() }
            if i < m, j < n, oldIDs[aLo + i] == newIDs[bLo + j] {
                steps.append(.context(oldIndex: aLo + i, newIndex: bLo + j))
                i += 1
                j += 1
            } else if i < m
                && (j == n || lengths[(i + 1) * width + j] >= lengths[i * width + j + 1])
            {
                steps.append(.removed(oldIndex: aLo + i))
                i += 1
            } else {
                steps.append(.added(newIndex: bLo + j))
                j += 1
            }
        }
    }

    private static func myersOnIDs(
        oldIDs: [Int],
        newIDs: [Int],
        aLo: Int, aHi: Int,
        bLo: Int, bHi: Int,
        maximumDistance: Int
    ) throws -> [Step]? {
        let m = aHi - aLo
        let n = bHi - bLo
        let maximum = min(maximumDistance, m + n)
        let offset = maximum + 1
        var frontier = [Int](repeating: -1, count: 2 * offset + 1)
        frontier[offset + 1] = 0
        var trace: [[Int]] = []
        trace.reserveCapacity(maximum + 1)
        var finalDistance: Int?

        for distance in 0...maximum {
            try Task.checkCancellation()
            for diagonal in stride(from: -distance, through: distance, by: 2) {
                let index = offset + diagonal
                var x: Int
                if diagonal == -distance
                    || (diagonal != distance && frontier[index - 1] < frontier[index + 1])
                {
                    x = frontier[index + 1]
                } else {
                    x = frontier[index - 1] + 1
                }
                var y = x - diagonal
                while x < m, y < n, oldIDs[aLo + x] == newIDs[bLo + y] {
                    if x.isMultiple(of: 1_024) { try Task.checkCancellation() }
                    x += 1
                    y += 1
                }
                frontier[index] = x
                if x >= m, y >= n {
                    finalDistance = distance
                    break
                }
            }
            trace.append(Array(frontier[(offset - distance)...(offset + distance)]))
            if finalDistance != nil { break }
        }
        guard let finalDistance else { return nil }

        func value(in layer: [Int], distance: Int, diagonal: Int) -> Int {
            layer[diagonal + distance]
        }
        var x = m
        var y = n
        var reversed: [Step] = []
        reversed.reserveCapacity(m + n)
        if finalDistance > 0 {
            for distance in stride(from: finalDistance, through: 1, by: -1) {
                try Task.checkCancellation()
                let previous = trace[distance - 1]
                let diagonal = x - y
                let previousDiagonal: Int
                if diagonal == -distance
                    || (diagonal != distance
                        && value(in: previous, distance: distance - 1, diagonal: diagonal - 1)
                            < value(in: previous, distance: distance - 1, diagonal: diagonal + 1))
                {
                    previousDiagonal = diagonal + 1
                } else {
                    previousDiagonal = diagonal - 1
                }
                let previousX = value(
                    in: previous, distance: distance - 1, diagonal: previousDiagonal)
                let previousY = previousX - previousDiagonal
                while x > previousX, y > previousY {
                    reversed.append(.context(oldIndex: aLo + x - 1, newIndex: bLo + y - 1))
                    x -= 1
                    y -= 1
                }
                if x == previousX {
                    reversed.append(.added(newIndex: bLo + y - 1))
                    y -= 1
                } else {
                    reversed.append(.removed(oldIndex: aLo + x - 1))
                    x -= 1
                }
            }
        }
        while x > 0, y > 0 {
            reversed.append(.context(oldIndex: aLo + x - 1, newIndex: bLo + y - 1))
            x -= 1
            y -= 1
        }
        while x > 0 {
            reversed.append(.removed(oldIndex: aLo + x - 1))
            x -= 1
        }
        while y > 0 {
            reversed.append(.added(newIndex: bLo + y - 1))
            y -= 1
        }
        reversed.reverse()
        return reversed
    }

    private struct InternedLines {
        let oldIDs: [Int]
        let newIDs: [Int]
        let isNonBlank: [Bool]
        let uniqueCount: Int
    }

    private struct RawLineKey: Hashable {
        let bytes: [UInt8]
    }

    private static func internLines(
        old: [String], new: [String], ignoreWhitespace: Bool
    ) throws -> InternedLines {
        var table = [RawLineKey: Int](minimumCapacity: min(old.count, new.count))
        var isNonBlank: [Bool] = []
        isNonBlank.reserveCapacity(min(old.count, new.count))

        var oldIDs: [Int] = []
        oldIDs.reserveCapacity(old.count)
        for (index, line) in old.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let rawBytes =
                ignoreWhitespace
                ? LineDiff.normalizedWhitespaceBytes(line)
                : Array(line.utf8)
            let key = RawLineKey(bytes: rawBytes)
            if let existing = table[key] {
                oldIDs.append(existing)
            } else {
                let id = table.count
                table[key] = id
                isNonBlank.append(hasNonWhitespaceContent(rawBytes))
                oldIDs.append(id)
            }
        }

        var newIDs: [Int] = []
        newIDs.reserveCapacity(new.count)
        for (index, line) in new.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let rawBytes =
                ignoreWhitespace
                ? LineDiff.normalizedWhitespaceBytes(line)
                : Array(line.utf8)
            let key = RawLineKey(bytes: rawBytes)
            // Lines that never appear in `old` cannot match any `oldID` and map to `-1`.
            newIDs.append(table[key] ?? -1)
        }

        return InternedLines(
            oldIDs: oldIDs,
            newIDs: newIDs,
            isNonBlank: isNonBlank,
            uniqueCount: table.count)
    }

    private static func hasNonWhitespaceContent(_ bytes: [UInt8]) -> Bool {
        for b in bytes {
            switch b {
            case 0x09...0x0D, 0x20:
                continue
            default:
                return true
            }
        }
        return false
    }
}
