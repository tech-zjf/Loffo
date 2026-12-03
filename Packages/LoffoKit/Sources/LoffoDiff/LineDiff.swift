import Foundation
import LoffoDomain
import LoffoProcessing
import OSLog

/// Each comparison owns its scratch storage. Shared admission bounds concurrent CPU and memory use.
public struct LineDiff: DiffComputing {
    private enum Step {
        case context(String)
        case added(String)
        case removed(String)
    }

    private let cellBudget: Int
    private let myersDistanceBudget: Int
    private let admission: WorkAdmission
    public init(
        cellBudget: Int = 400_000, myersDistanceBudget: Int = 256,
        admission: WorkAdmission = WorkAdmission()
    ) {
        self.cellBudget = max(1, cellBudget)
        self.myersDistanceBudget = max(0, myersDistanceBudget)
        self.admission = admission
    }

    public func compare(before: String, after: String) async throws -> DiffResult {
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
            try compute(before: before, after: after)
        }
    }

    private func compute(before: String, after: String) throws -> DiffResult {
        let signposter = OSSignposter(subsystem: "app.loffo", category: "Diff")
        let interval = signposter.beginInterval("diffComputed")
        defer { signposter.endInterval("diffComputed", interval) }
        let old = try Self.lines(before) { try Task.checkCancellation() }
        let new = try Self.lines(after) { try Task.checkCancellation() }
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix].utf8.elementsEqual(new[prefix].utf8) {
            if prefix.isMultiple(of: 1024) { try Task.checkCancellation() }
            prefix += 1
        }
        var suffix = 0
        while suffix < min(old.count, new.count) - prefix,
            old[old.count - suffix - 1].utf8.elementsEqual(new[new.count - suffix - 1].utf8)
        {
            if suffix.isMultiple(of: 1024) { try Task.checkCancellation() }
            suffix += 1
        }
        let a = Array(old[prefix..<(old.count - suffix)])
        let b = Array(new[prefix..<(new.count - suffix)])
        var output: [DiffLine] = []
        var oldNumber = 1
        var newNumber = 1
        func append(_ text: String, _ kind: DiffKind) {
            output.append(
                DiffLine(
                    text: text, kind: kind,
                    oldNumber: kind == .added ? nil : oldNumber,
                    newNumber: kind == .removed ? nil : newNumber))
            if kind != .added { oldNumber += 1 }
            if kind != .removed { newNumber += 1 }
        }
        for line in old.prefix(prefix) { append(line, .context) }
        let cells = (a.count + 1).multipliedReportingOverflow(by: b.count + 1)
        let matrixFits = !cells.overflow && cells.partialValue <= cellBudget
        try Task.checkCancellation()
        let hasBothSides = !a.isEmpty && !b.isEmpty
        let myersSteps =
            hasBothSides && !matrixFits
            ? try Self.myers(a, b, maximumDistance: myersDistanceBudget)
            : nil
        let coarse = hasBothSides && !matrixFits && myersSteps == nil
        if coarse || !hasBothSides {
            for line in a { append(line, .removed) }
            for line in b { append(line, .added) }
        } else if let myersSteps {
            for step in myersSteps {
                switch step {
                case .context(let line): append(line, .context)
                case .added(let line): append(line, .added)
                case .removed(let line): append(line, .removed)
                }
            }
        } else {
            let width = b.count + 1
            let (oldIDs, newIDs) = try Self.matrixLineIDs(a, b)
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
                    append(a[i], .context)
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
        for line in old.suffix(suffix) { append(line, .context) }
        return DiffResult(lines: output, isCoarse: coarse)
    }

    /// Intern the smaller side of the matrix once. Swift String equality normalizes Unicode,
    /// so both hashing and collision resolution must use the original bytes including the terminator.
    private struct LineBytes: Hashable {
        let text: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }

        func hash(into hasher: inout Hasher) {
            var text = text
            text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        }
    }

    private static func matrixLineIDs(_ old: [String], _ new: [String]) throws -> ([Int], [Int]) {
        if old.count > new.count {
            let (right, left) = try matrixLineIDs(new, old)
            return (left, right)
        }
        var identities = [LineBytes: Int](minimumCapacity: old.count)
        var left: [Int] = []
        left.reserveCapacity(old.count)
        for (index, text) in old.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let key = LineBytes(text: text)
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
            right.append(identities[LineBytes(text: text)] ?? -1)
        }
        return (left, right)
    }

    /// Myers finds small edit distances in large files without allocating an N×M matrix.
    /// The distance limit bounds both trace storage and worst-case comparison work.
    private static func myers(_ old: [String], _ new: [String], maximumDistance: Int) throws -> [Step]? {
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
                    old[x].utf8.elementsEqual(new[y].utf8)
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
                    reversed.append(.context(old[x - 1]))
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
            reversed.append(.context(old[x - 1]))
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
