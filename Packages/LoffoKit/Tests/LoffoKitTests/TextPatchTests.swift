import Foundation
import LoffoDomain
import Testing

@testable import LoffoEditorUI

@Test func textPatchPreservesUnicodeAndSelectionOffsets() throws {
    let inputs = ["", "😃", "😄", "a\n👨‍👩‍👦 é中文\n", "a\n👨‍👩‍👧 é中文\n", "hello"]
    for before in inputs {
        for after in inputs {
            let patch = try TextPatch.between(before, after)
            #expect(
                (before as NSString).replacingCharacters(in: patch.range, with: patch.replacement) == after)
            #expect(patch.map(before.utf16.count) <= after.utf16.count)
        }
    }
}

@Test func scrollAnchorTracksInsertionAboveViewport() throws {
    let before = (0..<100).map { "line \($0)\n" }.joined()
    let after = "new A\nnew B\n" + before
    let oldStarts = try #require(TextLimits.decodeIndexed(Data(before.utf8)).lineStarts)
    let newStarts = try #require(TextLimits.decodeIndexed(Data(after.utf8)).lineStarts)
    let anchor = ScrollAnchor.capture(lineStarts: oldStarts, y: 404)
    let patch = try TextPatch.between(before, after)
    #expect(anchor.restoredY(lineStarts: newStarts, patch: patch) == 444)
}

@Test func canonicalUnicodePatchChangesCodeUnits() throws {
    let before = "let a = '\u{e9}'"
    let after = "let a = 'e\u{301}'"
    let patch = try TextPatch.between(before, after)
    let actual = (before as NSString).replacingCharacters(in: patch.range, with: patch.replacement)
    #expect(Array(actual.utf8) == Array(after.utf8))
}

@Test func textPatchNeverSplitsASurrogatePairAtEitherBoundary() throws {
    let cases = [("prefix😀tail", "prefix😃tail"), ("left😀", "left🌀")]
    for (before, after) in cases {
        let patch = try TextPatch.between(before, after)
        let actual = (before as NSString).replacingCharacters(in: patch.range, with: patch.replacement)
        #expect(Array(actual.utf16) == Array(after.utf16))
        #expect((before as NSString).substring(with: patch.range).utf16.count.isMultiple(of: 2))
        #expect(patch.replacement.utf16.count.isMultiple(of: 2))
    }
}

@Test func indexedReadMatchesCharacterBoundariesAndTheSameAdmissionLimits() throws {
    let newlines = ["\n", "\r", "\r\n", "\u{B}", "\u{C}", "\u{85}", "\u{2028}", "\u{2029}"]
    for text in ["", "👩🏽‍💻e\u{301}", newlines.joined(), newlines.joined(separator: "汉👩‍💻e\u{301}")] {
        var reference = [0]
        var offset = 0
        for character in text {
            offset += character.utf16.count
            if character.isNewline { reference.append(offset) }
        }
        let input = Data(text.utf8)
        let indexed = try TextLimits.decodeIndexed(input)
        #expect(indexed.lineStarts == reference)
        #expect(Array(indexed.text.utf8) == Array(text.utf8))
    }
    let limit = String(repeating: "😀", count: TextLimits.lineUTF16 / 2)
    #expect(try TextLimits.decodeIndexed(Data((limit + "\r\n" + limit).utf8)).lineStarts == [0, 20_002])
    #expect(throws: WorkspaceFailure.self) { try TextLimits.decodeIndexed(Data((limit + "a").utf8)) }
    let tooMany = String(repeating: "\r\n", count: TextLimits.lines - 1)
    #expect(throws: WorkspaceFailure.self) { try TextLimits.decodeIndexed(Data(tooMany.utf8)) }
}
