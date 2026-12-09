import Foundation
import LoffoDomain

enum CommitPatchPresentation {
    static func make(_ patch: String) throws -> CodePresentation {
        var rows: [PresentedLine] = []
        var old: Int?
        var new: Int?
        for bytes in patch.utf8.split(separator: 10, omittingEmptySubsequences: false) {
            try Task.checkCancellation()
            guard rows.count < 6000, bytes.count <= 20_000 else {
                throw WorkspaceFailure.unavailable("The patch exceeds the display limit.")
            }
            let line = String(decoding: bytes, as: UTF8.self)
            var kind = DiffKind.context
            var oldLine: Int?
            var newLine: Int?
            if line.hasPrefix("@@ ") {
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
                case 32:
                    oldLine = a
                    newLine = b
                    old = a + 1
                    new = b + 1
                default: break
                }
            }
            rows.append(
                PresentedLine(line: DiffLine(text: line, kind: kind, oldNumber: oldLine, newNumber: newLine)))
        }
        return CodePresentation(text: patch, rows: rows)
    }
}
