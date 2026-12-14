import Foundation
import LoffoDomain

enum CommitPatchPresentation {
    static func make(_ patch: String) throws -> CodePresentation {
        var rows: [PresentedLine] = []
        var hunks: [Int] = []
        var old: Int?
        var new: Int?
        var text = ""
        var remaining = patch.utf8[...]
        while !remaining.isEmpty {
            let newline = remaining.firstIndex(of: 10)
            let end = newline.map { remaining.index(after: $0) } ?? remaining.endIndex
            let bytes = remaining[..<end]
            remaining = remaining[end...]
            try Task.checkCancellation()
            let contentBytes = bytes.count - (newline == nil ? 0 : 1)
            guard rows.count < 6000, contentBytes <= 20_000 else {
                throw WorkspaceFailure.unavailable("The patch exceeds the display limit.")
            }
            let line = String(decoding: bytes, as: UTF8.self)
            var kind = DiffKind.context
            var oldLine: Int?
            var newLine: Int?
            if line.hasPrefix("@@ ") {
                hunks.append(rows.count)
                let ranges = line.split(separator: " ", maxSplits: 3)
                func start(_ field: Substring) -> Int? {
                    field.dropFirst().split(separator: ",").first.flatMap { Int($0) }
                }
                if ranges.count >= 3 {
                    old = start(ranges[1])
                    new = start(ranges[2])
                }
            } else if let a = old, let b = new {
                switch bytes.first {
                case 43:
                    kind = .added
                    newLine = b
                    new = b + 1
                case 45:
                    kind = .removed
                    oldLine = a
                    old = a + 1
                // diff.suppressBlankEmpty drops the leading space of blank context rows.
                case 32, 10:
                    oldLine = a
                    newLine = b
                    old = a + 1
                    new = b + 1
                default: break
                }
            }
            let row = PresentedLine(
                line: DiffLine(text: line, kind: kind, oldNumber: oldLine, newNumber: newLine))
            rows.append(row)
            text += row.text
        }
        return CodePresentation(text: text, rows: rows, hunkStarts: hunks)
    }
}
