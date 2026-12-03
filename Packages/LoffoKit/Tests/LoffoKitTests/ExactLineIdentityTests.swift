import LoffoDiff
import Testing

@Test func denseDiffComparesOriginalBytesAcrossLongSharedPrefixes() async throws {
    let prefix = String(repeating: "source column ", count: 75)
    let composed = prefix + "\u{e9}\n"
    let decomposed = prefix + "e\u{301}\n"
    let shared = prefix + "stable\r\n"
    let old = [composed, shared, composed, shared].joined()
    let new = [decomposed, shared, shared, decomposed, decomposed].joined()
    for (before, after) in [(old, new), (new, old)] {
        let result = try await LineDiff().compare(before: before, after: after)
        #expect(!result.isCoarse)
        #expect(result.lines.filter { $0.kind == .context }.map(\.text) == [shared, shared])
        #expect(
            result.lines.filter { $0.kind != .added }.map(\.text).joined().utf8.elementsEqual(before.utf8))
        #expect(
            result.lines.filter { $0.kind != .removed }.map(\.text).joined().utf8.elementsEqual(after.utf8))
    }
}

@Test func oneSidedDiffHasAnExactAnswerWithoutAnyMatrix() async throws {
    let engine = LineDiff(cellBudget: 1, myersDistanceBudget: 0)
    let text = String(repeating: "long file\n", count: 600)
    let insert = try await engine.compare(before: "", after: text)
    let delete = try await engine.compare(before: text, after: "")
    #expect(!insert.isCoarse && insert.added == 600 && insert.removed == 0)
    #expect(!delete.isCoarse && delete.added == 0 && delete.removed == 600)
}
