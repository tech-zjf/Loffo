import Foundation
import LoffoDiff
import LoffoDomain
import Testing

@Test func unifiedHeadingsMatchGitOnBothSidesOfEachDisplayedHunk() async throws {
    let git = try GitFixture()
    let path = git.folder.url.appendingPathComponent("sample.txt")
    let separated = (1...18).map { "line \($0)\n" }.joined()
    let cases = [
        ("original\n", "replacement\n"), ("", "one\ntwo\n"), ("one\ntwo\n", ""),
        ("a\nc\n", "a\nb\nc\n"), ("a\nb\nc\n", "a\nc\n"), ("a\n", "a\nb"),
        ("a\nb", "a\n"), (separated, "first\n" + separated + "last\n"),
        (
            separated,
            separated.replacingOccurrences(of: "line 4\n", with: "changed\n")
                .replacingOccurrences(of: "line 8\n", with: "")
        ),
    ]
    for (old, new) in cases {
        try Data(old.utf8).write(to: path)
        try git.run(["add", "--", "sample.txt"])
        try Data(new.utf8).write(to: path)
        let result = try await LineDiff().compare(before: old, after: new)
        for context in [0, 3] {
            let expected = String(
                decoding: try git.runCapture([
                    "diff", "--no-color", "--no-ext-diff", "--no-textconv", "--unified=\(context)", "--",
                    "sample.txt",
                ]), as: UTF8.self
            ).split(separator: "\n").filter { $0.hasPrefix("@@ ") }.map {
                $0.components(separatedBy: " @@")[0] + " @@"
            }
            let projected = UnifiedProjection(result: result, context: context)
            let actual = projected.rows.compactMap(\.heading).map {
                $0.replacingOccurrences(of: "−", with: "-")
            }
            #expect(!expected.isEmpty && actual == expected)
            #expect(
                projected.hunkStarts.map { projected.rows[$0].heading }
                    == projected.rows.compactMap(\.heading))
        }
    }
}
