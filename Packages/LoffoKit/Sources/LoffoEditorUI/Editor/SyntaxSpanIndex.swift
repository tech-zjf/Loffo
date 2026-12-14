import Foundation
import LoffoDomain

/// Index UTF-16 ranges by start and prefix maximum end, retaining original paint order.
struct SyntaxSpanIndex: Sendable {
    // Swift arrays share immutable storage with the presentation. The index stores only offsets,
    // so a window does not duplicate every span while preserving the original paint order.
    private let spans: [SyntaxSpan]
    private let entries: [Int]
    private let maximumEnds: [Int]

    init(_ spans: [SyntaxSpan]) {
        self.init(spans, check: {})
    }

    static func cancellable(_ spans: [SyntaxSpan]) throws -> Self {
        try Self(spans, check: Task.checkCancellation)
    }

    private init(_ spans: [SyntaxSpan], check: () throws -> Void) rethrows {
        self.spans = spans
        var offsets: [Int] = []
        offsets.reserveCapacity(spans.count)
        var ascending = true
        var strictlyDescending = true
        var previousStart = 0
        var varyingBits = 0
        for (index, span) in spans.enumerated() {
            if index.isMultiple(of: 4_096) { try check() }
            let range = span.range
            guard range.location != NSNotFound, range.location >= 0, range.length > 0,
                !range.location.addingReportingOverflow(range.length).overflow
            else { continue }
            offsets.append(index)
            if offsets.count > 1 {
                if range.location < previousStart { ascending = false } else { strictlyDescending = false }
                varyingBits |= previousStart ^ range.location
            }
            previousStart = range.location
        }
        if !ascending {
            if strictlyDescending {
                // There are no ties, so reversing this run also preserves paint order.
                for i in 0..<(offsets.count / 2) {
                    if i.isMultiple(of: 4_096) { try check() }
                    offsets.swapAt(i, offsets.count - 1 - i)
                }
            } else {
                try Self.sort(&offsets, spans: spans, varyingBits: varyingBits, check: check)
            }
        }
        entries = offsets
        var maxima: [Int] = []
        maxima.reserveCapacity(offsets.count)
        var maximum = 0
        for (index, entry) in offsets.enumerated() {
            if index.isMultiple(of: 4_096) { try check() }
            maximum = max(maximum, NSMaxRange(spans[entry].range))
            maxima.append(maximum)
        }
        try check()
        maximumEnds = maxima
    }

    /// Large inputs use stable byte passes over nonnegative UTF-16 offsets. Equal starts retain paint order.
    private static func sort(
        _ offsets: inout [Int], spans: [SyntaxSpan], varyingBits: Int, check: () throws -> Void
    ) rethrows {
        if offsets.count <= 4_096 {
            offsets.sort { spans[$0].range.location < spans[$1].range.location }
            return
        }
        var scratch = [Int](repeating: 0, count: offsets.count)
        for shift in stride(from: 0, to: Int.bitWidth, by: 8) where ((varyingBits >> shift) & 255) != 0 {
            var positions = [Int](repeating: 0, count: 256)
            for (i, offset) in offsets.enumerated() {
                if i.isMultiple(of: 4_096) { try check() }
                positions[(spans[offset].range.location >> shift) & 255] += 1
            }
            var start = 0
            for digit in positions.indices {
                let count = positions[digit]
                positions[digit] = start
                start += count
            }
            for (i, offset) in offsets.enumerated() {
                if i.isMultiple(of: 4_096) { try check() }
                let digit = (spans[offset].range.location >> shift) & 255
                scratch[positions[digit]] = offset
                positions[digit] += 1
            }
            swap(&offsets, &scratch)
        }
    }

    func intersecting(_ visible: NSRange, storageLength: Int) -> [SyntaxSpan] {
        guard visible.length > 0, visible.location != NSNotFound else { return [] }
        let visibleEnd = visible.location.addingReportingOverflow(visible.length)
        guard !visibleEnd.overflow else { return [] }
        var low = 0
        var high = maximumEnds.count
        while low < high {
            let middle = low + (high - low) / 2
            if maximumEnds[middle] <= visible.location { low = middle + 1 } else { high = middle }
        }
        var matches: [Int] = []
        while low < entries.count && spans[entries[low]].range.location < visibleEnd.partialValue {
            let index = entries[low]
            let end = NSMaxRange(spans[index].range)
            if end > visible.location && end <= storageLength { matches.append(index) }
            low += 1
        }
        return matches.sorted().map { spans[$0] }
    }
}
