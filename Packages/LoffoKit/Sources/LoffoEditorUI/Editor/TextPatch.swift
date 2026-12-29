import Foundation
import LoffoDesignSystem

struct TextPatch: Sendable {
    let range: NSRange
    let replacement: String
    let replacementUTF16Length: Int
    static func between(_ old: String, _ new: String) throws -> TextPatch {
        let oldUnits = old.utf16
        let newUnits = new.utf16
        let oldCount = oldUnits.count
        let newCount = newUnits.count
        try Task.checkCancellation()
        if old.isEmpty || new.isEmpty {
            return TextPatch(
                range: NSRange(location: 0, length: oldCount), replacement: new,
                replacementUTF16Length: newCount)
        }
        let sharedLength = min(oldCount, newCount)
        var oldForward = oldUnits.makeIterator()
        var newForward = newUnits.makeIterator()
        var prefix = 0
        var firstMismatch: (UInt16, UInt16)?
        while prefix < sharedLength, let lhs = oldForward.next(), let rhs = newForward.next() {
            if prefix.isMultiple(of: 16_384) { try Task.checkCancellation() }
            guard lhs == rhs else {
                firstMismatch = (lhs, rhs)
                break
            }
            prefix += 1
        }
        if prefix == oldCount, prefix == newCount {
            return TextPatch(
                range: NSRange(location: 0, length: 0), replacement: "", replacementUTF16Length: 0)
        }

        // Never begin the replacement between the high and low halves of a surrogate pair.
        if let (lhs, rhs) = firstMismatch {
            if (0xDC00...0xDFFF).contains(lhs) || (0xDC00...0xDFFF).contains(rhs) {
                prefix = max(0, prefix - 1)
            }
        }

        var suffix = 0
        let suffixLimit = min(oldCount - prefix, newCount - prefix)
        var oldBackward = oldUnits.reversed().makeIterator()
        var newBackward = newUnits.reversed().makeIterator()
        var firstSuffixUnit: UInt16?
        while suffix < suffixLimit, let lhs = oldBackward.next(), let rhs = newBackward.next(), lhs == rhs {
            if suffix.isMultiple(of: 16_384) { try Task.checkCancellation() }
            suffix += 1
            firstSuffixUnit = lhs
        }
        // A suffix beginning with a low surrogate would leave its high surrogate in the patch.
        if let firstSuffixUnit, (0xDC00...0xDFFF).contains(firstSuffixUnit) { suffix -= 1 }

        let replacementLength = newCount - prefix - suffix
        let replacementUnits = newUnits.dropFirst(prefix).prefix(replacementLength)
        return TextPatch(
            range: NSRange(location: prefix, length: oldCount - prefix - suffix),
            replacement: String(decoding: replacementUnits, as: UTF16.self),
            replacementUTF16Length: replacementLength)
    }
    func map(_ offset: Int) -> Int {
        if offset <= range.location { return offset }
        if offset >= NSMaxRange(range) { return offset + replacementUTF16Length - range.length }
        return range.location + min(offset - range.location, replacementUTF16Length)
    }
}

/// Keep the logical top line stable when external tools insert/delete lines above it.
struct ScrollAnchor: Sendable {
    let line: Int
    let utf16Offset: Int
    let intraLine: Double

    static func capture(
        lineStarts: [Int], y: Double, lineHeight: Double = Double(LoffoMetrics.line)
    ) -> ScrollAnchor {
        let step = max(1, lineHeight)
        let line = min(lineStarts.count - 1, max(0, Int((y - 4) / step)))
        return ScrollAnchor(
            line: line, utf16Offset: lineStarts[line], intraLine: y - Double(line) * step
        )
    }

    static func captureWrapped(
        line: Int, lineStarts: [Int], intraLine: Double
    ) -> ScrollAnchor {
        let clamped = min(max(0, line), max(0, lineStarts.count - 1))
        let offset = lineStarts.indices.contains(clamped) ? lineStarts[clamped] : 0
        return ScrollAnchor(line: clamped, utf16Offset: offset, intraLine: max(0, intraLine))
    }

    func restoredLine(lineStarts: [Int], patch: TextPatch) -> Int {
        guard !lineStarts.isEmpty else { return 0 }
        let target = patch.map(utf16Offset)
        var low = 0
        var high = lineStarts.count
        while low < high {
            let middle = low + (high - low) / 2
            if lineStarts[middle] <= target { low = middle + 1 } else { high = middle }
        }
        return min(lineStarts.count - 1, max(0, low - 1))
    }

    func restoredY(
        lineStarts: [Int], patch: TextPatch, lineHeight: Double = Double(LoffoMetrics.line)
    ) -> Double {
        let step = max(1, lineHeight)
        return max(0, Double(restoredLine(lineStarts: lineStarts, patch: patch)) * step + intraLine)
    }
}
