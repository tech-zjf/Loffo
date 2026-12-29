import Foundation

public struct CodeNavigation: Sendable, Equatable {
    public enum Target: Sendable, Equatable {
        /// Direct 0-based display row in the active presentation.
        case displayRow(Int)
        /// Hunk jump index paired with its fallback 0-based unified display row.
        case hunk(index: Int, unifiedRow: Int)
        /// 1-based logical source line number, optionally preferring the baseline (`before`) side.
        case sourceLine(Int, preferBefore: Bool)
    }

    public let id: UUID
    public let line: Int
    public let target: Target

    public init(line: Int, id: UUID = UUID()) {
        let clamped = max(0, line)
        self.id = id
        self.line = clamped
        self.target = .displayRow(clamped)
    }

    public static func hunk(index: Int, unifiedRow: Int, id: UUID = UUID()) -> Self {
        let clampedRow = max(0, unifiedRow)
        return Self(
            id: id,
            line: clampedRow,
            target: .hunk(index: max(0, index), unifiedRow: clampedRow))
    }

    public static func sourceLine(
        _ oneBasedLine: Int, preferBefore: Bool = false, id: UUID = UUID()
    ) -> Self {
        let clamped = max(1, oneBasedLine)
        return Self(
            id: id,
            line: clamped - 1,
            target: .sourceLine(clamped, preferBefore: preferBefore))
    }

    private init(id: UUID, line: Int, target: Target) {
        self.id = id
        self.line = line
        self.target = target
    }

    public func resolvedDisplayRow(in presentation: CodePresentation) -> Int {
        switch target {
        case .displayRow(let row):
            return max(0, row)
        case .hunk(let index, let unifiedRow):
            if presentation.hunkStarts.indices.contains(index) {
                return max(0, presentation.hunkStarts[index])
            }
            return max(0, unifiedRow)
        case .sourceLine(let targetLine, let preferBefore):
            if let rows = presentation.rows {
                return Self.bestMatchingRow(
                    count: rows.count,
                    targetLine: targetLine,
                    preferBefore: preferBefore,
                    numbersAt: { idx in
                        guard let item = rows[idx].line else { return (nil, nil) }
                        return (item.oldNumber, item.newNumber)
                    }) ?? max(0, targetLine - 1)
            }
            if let lines = presentation.diff?.lines {
                return Self.bestMatchingRow(
                    count: lines.count,
                    targetLine: targetLine,
                    preferBefore: preferBefore,
                    numbersAt: { idx in (lines[idx].oldNumber, lines[idx].newNumber) })
                    ?? max(0, targetLine - 1)
            }
            return max(0, targetLine - 1)
        }
    }

    public func resolvedSideBySideRow(in projection: SideBySideProjection) -> Int? {
        switch target {
        case .displayRow(let row):
            guard !projection.rows.isEmpty else { return nil }
            return min(max(0, row), projection.rows.count - 1)
        case .hunk(let index, _):
            guard !projection.hunkStarts.isEmpty else { return nil }
            return projection.hunkStarts[min(max(0, index), projection.hunkStarts.count - 1)]
        case .sourceLine(let targetLine, let preferBefore):
            guard !projection.rows.isEmpty else { return nil }
            return Self.bestMatchingRow(
                count: projection.rows.count,
                targetLine: targetLine,
                preferBefore: preferBefore,
                numbersAt: { idx in
                    let aligned = projection.rows[idx]
                    return (
                        aligned.before?.oldNumber ?? aligned.after?.oldNumber,
                        aligned.after?.newNumber ?? aligned.before?.newNumber
                    )
                }) ?? min(max(0, targetLine - 1), projection.rows.count - 1)
        }
    }

    private static func bestMatchingRow(
        count: Int,
        targetLine: Int,
        preferBefore: Bool,
        numbersAt: (Int) -> (old: Int?, new: Int?)
    ) -> Int? {
        guard count > 0 else { return nil }
        var alternateExact: Int?
        var nearestRow: Int?
        var nearestDistance = Int.max

        for idx in 0..<count {
            let (oldNum, newNum) = numbersAt(idx)
            let primary = preferBefore ? oldNum : newNum
            let secondary = preferBefore ? newNum : oldNum
            if primary == targetLine {
                return idx
            }
            if alternateExact == nil, secondary == targetLine {
                alternateExact = idx
            }
            if let candidate = primary ?? secondary {
                let dist = abs(candidate - targetLine)
                if dist < nearestDistance {
                    nearestDistance = dist
                    nearestRow = idx
                }
            }
        }
        return alternateExact ?? nearestRow
    }
}
