import Foundation
import LoffoDomain

/// Computes bounded, token-aligned UTF-16 inline change spans for paired removed/added lines.
enum InlineWordDiff {
    private static let maxBlockLines = 64
    private static let maxLineUTF16 = 4_096
    private static let maxMatrixCells = 16_384

    private enum TokenKind: Equatable {
        case word
        case whitespace
        case punctuation
    }

    private struct Token {
        let kind: TokenKind
        let slice: Substring
        let range: NSRange

        func matches(_ other: Self, ignoreWhitespace: Bool) -> Bool {
            if ignoreWhitespace && kind == .whitespace && other.kind == .whitespace {
                return true
            }
            return kind == other.kind && slice.utf8.elementsEqual(other.slice.utf8)
        }
    }

    static func annotate(_ lines: inout [DiffLine], ignoreWhitespace: Bool) throws {
        var index = 0
        while index < lines.count {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            guard lines[index].kind != .context else {
                index += 1
                continue
            }
            var removedIndices: [Int] = []
            var addedIndices: [Int] = []
            var scan = index
            while scan < lines.count, lines[scan].kind != .context {
                if lines[scan].kind == .removed {
                    removedIndices.append(scan)
                } else if lines[scan].kind == .added {
                    addedIndices.append(scan)
                }
                scan += 1
            }
            let pairCount = min(removedIndices.count, addedIndices.count)
            if pairCount > 0, max(removedIndices.count, addedIndices.count) <= maxBlockLines {
                for offset in 0..<pairCount {
                    try Task.checkCancellation()
                    let oldIdx = removedIndices[offset]
                    let newIdx = addedIndices[offset]
                    let oldLine = lines[oldIdx]
                    let newLine = lines[newIdx]
                    let (oldSpans, newSpans) = computePair(
                        before: bodySlice(of: oldLine.text),
                        after: bodySlice(of: newLine.text),
                        ignoreWhitespace: ignoreWhitespace)
                    if !oldSpans.isEmpty {
                        lines[oldIdx] = DiffLine(
                            text: oldLine.text, kind: oldLine.kind,
                            oldNumber: oldLine.oldNumber, newNumber: oldLine.newNumber,
                            inlineChanges: oldSpans, beforeText: oldLine.beforeText)
                    }
                    if !newSpans.isEmpty {
                        lines[newIdx] = DiffLine(
                            text: newLine.text, kind: newLine.kind,
                            oldNumber: newLine.oldNumber, newNumber: newLine.newNumber,
                            inlineChanges: newSpans, beforeText: newLine.beforeText)
                    }
                }
            }
            index = scan
        }
    }

    private static func bodySlice(of line: String) -> Substring {
        guard let last = line.last, last.isNewline else { return line[...] }
        return line.dropLast()
    }

    static func computePair(
        before: Substring, after: Substring, ignoreWhitespace: Bool
    ) -> (before: [NSRange], after: [NSRange]) {
        let beforeLen = before.utf16.count
        let afterLen = after.utf16.count
        guard beforeLen > 0, afterLen > 0,
            beforeLen <= maxLineUTF16, afterLen <= maxLineUTF16
        else { return ([], []) }

        let oldTokens = tokenize(before)
        let newTokens = tokenize(after)
        guard !oldTokens.isEmpty, !newTokens.isEmpty else { return ([], []) }

        var prefix = 0
        while prefix < min(oldTokens.count, newTokens.count),
            oldTokens[prefix].matches(newTokens[prefix], ignoreWhitespace: ignoreWhitespace)
        {
            prefix += 1
        }
        var suffix = 0
        while suffix < min(oldTokens.count, newTokens.count) - prefix,
            oldTokens[oldTokens.count - 1 - suffix].matches(
                newTokens[newTokens.count - 1 - suffix], ignoreWhitespace: ignoreWhitespace)
        {
            suffix += 1
        }

        let oldMidEnd = oldTokens.count - suffix
        let newMidEnd = newTokens.count - suffix
        guard prefix < oldMidEnd || prefix < newMidEnd else { return ([], []) }

        var unchangedMeaningfulUTF16 = 0
        for i in 0..<prefix where oldTokens[i].kind != .whitespace {
            unchangedMeaningfulUTF16 += oldTokens[i].range.length
        }
        for i in 0..<suffix where oldTokens[oldTokens.count - 1 - i].kind != .whitespace {
            unchangedMeaningfulUTF16 += oldTokens[oldTokens.count - 1 - i].range.length
        }

        let midOld = Array(oldTokens[prefix..<oldMidEnd])
        let midNew = Array(newTokens[prefix..<newMidEnd])

        var changedOld: [Token] = []
        var changedNew: [Token] = []

        if midOld.isEmpty {
            changedNew = midNew.filter { !ignoreWhitespace || $0.kind != .whitespace }
        } else if midNew.isEmpty {
            changedOld = midOld.filter { !ignoreWhitespace || $0.kind != .whitespace }
        } else if midOld.count * midNew.count <= maxMatrixCells {
            let width = midNew.count + 1
            var dp = [Int32](repeating: 0, count: (midOld.count + 1) * width)
            for i in stride(from: midOld.count - 1, through: 0, by: -1) {
                for j in stride(from: midNew.count - 1, through: 0, by: -1) {
                    if midOld[i].matches(midNew[j], ignoreWhitespace: ignoreWhitespace) {
                        dp[i * width + j] = 1 + dp[(i + 1) * width + j + 1]
                    } else {
                        dp[i * width + j] = max(dp[(i + 1) * width + j], dp[i * width + j + 1])
                    }
                }
            }
            var i = 0
            var j = 0
            while i < midOld.count || j < midNew.count {
                if i < midOld.count, j < midNew.count,
                    midOld[i].matches(midNew[j], ignoreWhitespace: ignoreWhitespace)
                {
                    if midOld[i].kind != .whitespace {
                        unchangedMeaningfulUTF16 += midOld[i].range.length
                    }
                    i += 1
                    j += 1
                } else if i < midOld.count
                    && (j == midNew.count || dp[(i + 1) * width + j] >= dp[i * width + j + 1])
                {
                    if !ignoreWhitespace || midOld[i].kind != .whitespace {
                        changedOld.append(midOld[i])
                    }
                    i += 1
                } else if j < midNew.count {
                    if !ignoreWhitespace || midNew[j].kind != .whitespace {
                        changedNew.append(midNew[j])
                    }
                    j += 1
                }
            }
        } else {
            changedOld = midOld.filter { !ignoreWhitespace || $0.kind != .whitespace }
            changedNew = midNew.filter { !ignoreWhitespace || $0.kind != .whitespace }
        }

        // Avoid noisy confetti when two paired rows share no meaningful code tokens at all.
        guard unchangedMeaningfulUTF16 > 0 else { return ([], []) }

        return (coalesce(changedOld, allTokens: oldTokens), coalesce(changedNew, allTokens: newTokens))
    }

    private static func tokenize(_ text: Substring) -> [Token] {
        var tokens: [Token] = []
        var cursor = text.startIndex
        var utf16Offset = 0
        while cursor < text.endIndex {
            let start = cursor
            let startUTF16 = utf16Offset
            let first = text[cursor]
            let kind = classify(first)
            cursor = text.index(after: cursor)
            utf16Offset += first.utf16.count
            if kind != .punctuation {
                while cursor < text.endIndex, classify(text[cursor]) == kind {
                    utf16Offset += text[cursor].utf16.count
                    cursor = text.index(after: cursor)
                }
            }
            tokens.append(
                Token(
                    kind: kind,
                    slice: text[start..<cursor],
                    range: NSRange(location: startUTF16, length: utf16Offset - startUTF16)))
        }
        return tokens
    }

    private static func classify(_ character: Character) -> TokenKind {
        if character == " " || character == "\t" { return .whitespace }
        if character == "_" || character.isLetter || character.isNumber { return .word }
        return .punctuation
    }

    private static func coalesce(_ changed: [Token], allTokens: [Token]) -> [NSRange] {
        guard !changed.isEmpty else { return [] }
        // Bridge single short whitespace gaps between changed tokens for smooth visual pills.
        let whitespaceRanges = Set(
            allTokens.compactMap { token -> Range<Int>? in
                guard token.kind == .whitespace, token.range.length <= 2 else { return nil }
                return token.range.location..<(token.range.location + token.range.length)
            })
        var merged: [NSRange] = [changed[0].range]
        for token in changed.dropFirst() {
            let last = merged[merged.count - 1]
            let lastEnd = NSMaxRange(last)
            if token.range.location == lastEnd {
                merged[merged.count - 1] = NSRange(
                    location: last.location, length: NSMaxRange(token.range) - last.location)
            } else if whitespaceRanges.contains(lastEnd..<token.range.location) {
                merged[merged.count - 1] = NSRange(
                    location: last.location, length: NSMaxRange(token.range) - last.location)
            } else {
                merged.append(token.range)
            }
        }
        return merged
    }
}
