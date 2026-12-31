import Foundation
import LoffoDomain
import LoffoProcessing
import OSLog

/// Each comparison owns its scratch storage. Shared admission bounds concurrent CPU and memory use.
public struct LineDiff: DiffComputing {
    private enum Step {
        case context(before: String, after: String)
        case added(String)
        case removed(String)
    }

    private let cellBudget: Int
    private let myersDistanceBudget: Int
    private let anchorLineBudget: Int
    private let admission: WorkAdmission
    public init(
        cellBudget: Int = 400_000,
        myersDistanceBudget: Int = 256,
        anchorLineBudget: Int = 30_000,
        admission: WorkAdmission = WorkAdmission()
    ) {
        self.cellBudget = max(1, cellBudget)
        self.myersDistanceBudget = max(0, myersDistanceBudget)
        self.anchorLineBudget = max(0, anchorLineBudget)
        self.admission = admission
    }

    public func compare(before: String, after: String) async throws -> DiffResult {
        try await compare(before: before, after: after, options: DiffOptions())
    }

    public func compare(
        before: String, after: String, options: DiffOptions
    ) async throws -> DiffResult {
        let beforeBytes = before.utf8.count
        let afterBytes = after.utf8.count
        // Each nonempty line has at least one byte. A tiny input never needs the entire matrix budget.
        let cellLimit = (beforeBytes + 1).multipliedReportingOverflow(by: afterBytes + 1)
        let cells = min(cellBudget, cellLimit.overflow ? Int.max : cellLimit.partialValue)
        let storage = (beforeBytes + afterBytes) * 6
        guard cells <= (Int.max - storage) / MemoryLayout<Int32>.stride else {
            throw WorkspaceFailure.unavailable("The comparison exceeds the processing budget.")
        }
        let cost = storage + cells * MemoryLayout<Int32>.stride
        return try await admission.run(bytes: cost, priority: Task.currentPriority) {
            try compute(before: before, after: after, options: options)
        }
    }

    private func compute(before: String, after: String, options: DiffOptions) throws -> DiffResult {
        let signposter = OSSignposter(subsystem: "app.loffo", category: "Diff")
        let interval = signposter.beginInterval("diffComputed")
        defer { signposter.endInterval("diffComputed", interval) }
        let ignoreWS = options.ignoreWhitespace
        if !ignoreWS, before.utf8.elementsEqual(after.utf8) {
            let exactLines = try Self.lines(after) { try Task.checkCancellation() }
            var output: [DiffLine] = []
            output.reserveCapacity(exactLines.count)
            for (idx, line) in exactLines.enumerated() {
                output.append(DiffLine(text: line, kind: .context, oldNumber: idx + 1, newNumber: idx + 1))
            }
            return DiffResult(lines: output, isCoarse: false, options: options)
        }
        let old = try Self.lines(before) { try Task.checkCancellation() }
        let new = try Self.lines(after) { try Task.checkCancellation() }
        var prefix = 0
        while prefix < min(old.count, new.count),
            Self.linesEqual(old[prefix], new[prefix], ignoreWhitespace: ignoreWS)
        {
            if prefix.isMultiple(of: 1024) { try Task.checkCancellation() }
            prefix += 1
        }
        var suffix = 0
        while suffix < min(old.count, new.count) - prefix,
            Self.linesEqual(
                old[old.count - suffix - 1], new[new.count - suffix - 1], ignoreWhitespace: ignoreWS)
        {
            if suffix.isMultiple(of: 1024) { try Task.checkCancellation() }
            suffix += 1
        }
        let a = Array(old[prefix..<(old.count - suffix)])
        let b = Array(new[prefix..<(new.count - suffix)])
        var output: [DiffLine] = []
        var oldNumber = 1
        var newNumber = 1
        func appendContext(oldLine: String, newLine: String) {
            let preservedBefore =
                ignoreWS && !oldLine.utf8.elementsEqual(newLine.utf8) ? oldLine : nil
            output.append(
                DiffLine(
                    text: newLine, kind: .context, oldNumber: oldNumber, newNumber: newNumber,
                    beforeText: preservedBefore))
            oldNumber += 1
            newNumber += 1
        }
        func append(_ text: String, _ kind: DiffKind) {
            output.append(
                DiffLine(
                    text: text, kind: kind,
                    oldNumber: kind == .added ? nil : oldNumber,
                    newNumber: kind == .removed ? nil : newNumber))
            if kind != .added { oldNumber += 1 }
            if kind != .removed { newNumber += 1 }
        }
        for idx in 0..<prefix { appendContext(oldLine: old[idx], newLine: new[idx]) }
        let cells = (a.count + 1).multipliedReportingOverflow(by: b.count + 1)
        let matrixFits = !cells.overflow && cells.partialValue <= cellBudget
        try Task.checkCancellation()
        let hasBothSides = !a.isEmpty && !b.isEmpty
        let myersSteps =
            hasBothSides && !matrixFits
            ? try Self.myers(a, b, maximumDistance: myersDistanceBudget, ignoreWhitespace: ignoreWS)
            : nil
        let anchoredOutcome =
            hasBothSides && !matrixFits && myersSteps == nil
            ? try AnchorPartitionDiff.compare(
                old: a, new: b,
                ignoreWhitespace: ignoreWS,
                cellBudget: cellBudget,
                myersDistanceBudget: myersDistanceBudget,
                anchorLineBudget: anchorLineBudget)
            : nil
        let coarse: Bool
        if !hasBothSides {
            coarse = false
            for line in a { append(line, .removed) }
            for line in b { append(line, .added) }
        } else if let myersSteps {
            coarse = false
            for step in myersSteps {
                switch step {
                case .context(let oldLine, let newLine):
                    appendContext(oldLine: oldLine, newLine: newLine)
                case .added(let line): append(line, .added)
                case .removed(let line): append(line, .removed)
                }
            }
        } else if let anchoredOutcome {
            coarse = anchoredOutcome.isCoarse
            for step in anchoredOutcome.steps {
                switch step {
                case .context(let oldIndex, let newIndex):
                    appendContext(oldLine: a[oldIndex], newLine: b[newIndex])
                case .added(let newIndex):
                    append(b[newIndex], .added)
                case .removed(let oldIndex):
                    append(a[oldIndex], .removed)
                }
            }
        } else if !matrixFits {
            coarse = true
            for line in a { append(line, .removed) }
            for line in b { append(line, .added) }
        } else {
            coarse = false
            let width = b.count + 1
            let (oldIDs, newIDs) = try Self.matrixLineIDs(a, b, ignoreWhitespace: ignoreWS)
            var lengths = [Int32](repeating: 0, count: cells.partialValue)
            for i in stride(from: a.count - 1, through: 0, by: -1) {
                if i.isMultiple(of: 16) { try Task.checkCancellation() }
                for j in stride(from: b.count - 1, through: 0, by: -1) {
                    lengths[i * width + j] =
                        oldIDs[i] == newIDs[j]
                        ? 1 + lengths[(i + 1) * width + j + 1]
                        : max(lengths[(i + 1) * width + j], lengths[i * width + j + 1])
                }
            }
            var i = 0
            var j = 0
            while i < a.count || j < b.count {
                if (i + j).isMultiple(of: 1024) { try Task.checkCancellation() }
                if i < a.count && j < b.count && oldIDs[i] == newIDs[j] {
                    appendContext(oldLine: a[i], newLine: b[j])
                    i += 1
                    j += 1
                } else if i < a.count
                    && (j == b.count || lengths[(i + 1) * width + j] >= lengths[i * width + j + 1])
                {
                    append(a[i], .removed)
                    i += 1
                } else {
                    append(b[j], .added)
                    j += 1
                }
            }
        }
        for offset in 0..<suffix {
            appendContext(
                oldLine: old[old.count - suffix + offset],
                newLine: new[new.count - suffix + offset])
        }
        if !coarse {
            try InlineWordDiff.annotate(&output, ignoreWhitespace: ignoreWS)
        }
        return DiffResult(lines: output, isCoarse: coarse, options: options)
    }

    private static func linesEqual(_ lhs: String, _ rhs: String, ignoreWhitespace: Bool) -> Bool {
        if !ignoreWhitespace { return lhs.utf8.elementsEqual(rhs.utf8) }
        return normalizedWhitespaceBytes(lhs) == normalizedWhitespaceBytes(rhs)
    }

    /// Normalizes leading/trailing horizontal spaces/tabs and collapses interior runs to one space,
    /// while preserving whether a line terminator exists.
    static func normalizedWhitespaceBytes(_ line: String) -> [UInt8] {
        var text = line
        return text.withUTF8 { bytes in
            var end = bytes.count
            var hasTerminator = false
            if end > 0 {
                if bytes[end - 1] == 0x0A {
                    hasTerminator = true
                    end -= 1
                    if end > 0, bytes[end - 1] == 0x0D { end -= 1 }
                } else if (0x0B...0x0D).contains(bytes[end - 1]) {
                    hasTerminator = true
                    end -= 1
                } else if end >= 2, bytes[end - 2] == 0xC2, bytes[end - 1] == 0x85 {
                    hasTerminator = true
                    end -= 2
                } else if end >= 3, bytes[end - 3] == 0xE2, bytes[end - 2] == 0x80,
                    bytes[end - 1] == 0xA8 || bytes[end - 1] == 0xA9
                {
                    hasTerminator = true
                    end -= 3
                }
            }
            var start = 0
            while start < end, bytes[start] == 0x20 || bytes[start] == 0x09 { start += 1 }
            while end > start, bytes[end - 1] == 0x20 || bytes[end - 1] == 0x09 { end -= 1 }
            var out: [UInt8] = []
            out.reserveCapacity(end - start + 1)
            var inSpace = false
            for idx in start..<end {
                let b = bytes[idx]
                if b == 0x20 || b == 0x09 {
                    if !inSpace {
                        out.append(0x20)
                        inSpace = true
                    }
                } else {
                    inSpace = false
                    out.append(b)
                }
            }
            if hasTerminator { out.append(0x0A) }
            return out
        }
    }

    /// Intern the smaller side of the matrix once. Swift String equality normalizes Unicode,
    /// so both hashing and collision resolution must use the original bytes including the terminator.
    private struct LineBytes: Hashable {
        let bytes: [UInt8]

        init(_ text: String, ignoreWhitespace: Bool) {
            if ignoreWhitespace {
                bytes = LineDiff.normalizedWhitespaceBytes(text)
            } else {
                bytes = Array(text.utf8)
            }
        }
    }

    private static func matrixLineIDs(
        _ old: [String], _ new: [String], ignoreWhitespace: Bool
    ) throws -> ([Int], [Int]) {
        if old.count > new.count {
            let (right, left) = try matrixLineIDs(new, old, ignoreWhitespace: ignoreWhitespace)
            return (left, right)
        }
        var identities = [LineBytes: Int](minimumCapacity: old.count)
        var left: [Int] = []
        left.reserveCapacity(old.count)
        for (index, text) in old.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let key = LineBytes(text, ignoreWhitespace: ignoreWhitespace)
            let next = identities.count
            if let id = identities[key] {
                left.append(id)
            } else {
                identities[key] = next
                left.append(next)
            }
        }
        var right: [Int] = []
        right.reserveCapacity(new.count)
        for (index, text) in new.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            right.append(identities[LineBytes(text, ignoreWhitespace: ignoreWhitespace)] ?? -1)
        }
        return (left, right)
    }

    /// Myers finds small edit distances in large files without allocating an N×M matrix.
    /// The distance limit bounds both trace storage and worst-case comparison work.
    private static func myers(
        _ old: [String], _ new: [String], maximumDistance: Int, ignoreWhitespace: Bool
    ) throws -> [Step]? {
        let maximum = min(maximumDistance, old.count + new.count)
        // Only diagonals reachable within the edit-distance budget are ever addressed.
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
                while x < old.count, y < new.count,
                    linesEqual(old[x], new[y], ignoreWhitespace: ignoreWhitespace)
                {
                    if x.isMultiple(of: 1024) { try Task.checkCancellation() }
                    x += 1
                    y += 1
                }
                frontier[index] = x
                if x >= old.count, y >= new.count {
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
        var x = old.count
        var y = new.count
        var reversed: [Step] = []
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
                    reversed.append(.context(before: old[x - 1], after: new[y - 1]))
                    x -= 1
                    y -= 1
                }
                if x == previousX {
                    reversed.append(.added(new[y - 1]))
                    y -= 1
                } else {
                    reversed.append(.removed(old[x - 1]))
                    x -= 1
                }
            }
        }
        while x > 0, y > 0 {
            reversed.append(.context(before: old[x - 1], after: new[y - 1]))
            x -= 1
            y -= 1
        }
        while x > 0 {
            reversed.append(.removed(old[x - 1]))
            x -= 1
        }
        while y > 0 {
            reversed.append(.added(new[y - 1]))
            y -= 1
        }
        return reversed.reversed()
    }

    /// Include each complete terminator so both sides can be reconstructed byte-for-byte.
    public static func lines(_ text: String) -> [String] {
        lines(text, check: {})
    }

    private static func lines(_ text: String, check: () throws -> Void) rethrows -> [String] {
        var contiguous = text
        return try contiguous.withUTF8 { bytes in
            var lines = [String]()
            var start = 0
            var index = 0
            var nextCheck = 0
            while index < bytes.count {
                if index >= nextCheck {
                    try check()
                    nextCheck = index + 4_096
                }
                let byte = bytes[index]
                index += 1
                switch byte {
                case 0x0A...0x0D:
                    if byte == 0x0D && index < bytes.count && bytes[index] == 0x0A { index += 1 }
                case 0xC2 where index < bytes.count && bytes[index] == 0x85:
                    index += 1  // U+0085 NEXT LINE
                case 0xE2
                where index + 1 < bytes.count && bytes[index] == 0x80
                    && (bytes[index + 1] == 0xA8 || bytes[index + 1] == 0xA9):
                    index += 2  // U+2028 LINE SEPARATOR or U+2029 PARAGRAPH SEPARATOR
                default:
                    continue
                }
                lines.append(String(decoding: bytes[start..<index], as: UTF8.self))
                start = index
            }
            if start < index { lines.append(String(decoding: bytes[start..<index], as: UTF8.self)) }
            try check()
            return lines
        }
    }
}
