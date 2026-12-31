import Foundation
import LoffoDiff
import LoffoDomain
import LoffoEditorUI
import LoffoFeatures
import LoffoInfrastructure
import LoffoProcessing
import Testing
import os

@testable import LoffoDocument
@testable import LoffoSyntax

@Test func publicationOrdering() {
    var gate = PublicationGate()
    let intent = gate.intent
    let accepted1 = gate.accept(.init(intent: intent, contentVersion: 2))
    #expect(accepted1)
    let accepted2 = gate.accept(.init(intent: intent, contentVersion: 2, refinement: 1))
    #expect(accepted2)
    let accepted3 = !gate.accept(.init(intent: intent, contentVersion: 1, refinement: 99))
    #expect(accepted3)
    let accepted4 = !gate.accept(.init(intent: intent, contentVersion: 2))
    #expect(accepted4)
    let accepted5 = gate.accept(.init(intent: intent, contentVersion: 3))
    #expect(accepted5)
    gate.reset()
    let accepted6 = !gate.accept(.init(intent: intent, contentVersion: 100))
    #expect(accepted6)
}

@Test func diffPreservesBothInputs() async throws {
    let inputs = [
        "", "a", "a\n", "a\r\nb\r\n", "a\nb", "😃 中文\n\nend", "a\na\nb\n", "b\na\na\n", "\r", "\u{2028}x",
    ]
    for before in inputs {
        for after in inputs {
            for budget in [1, 400_000] {
                let result = try await LineDiff(cellBudget: budget).compare(before: before, after: after)
                #expect(
                    Array(result.lines.filter { $0.kind != .added }.map(\.text).joined().utf8)
                        == Array(before.utf8))
                #expect(
                    Array(result.lines.filter { $0.kind != .removed }.map(\.text).joined().utf8)
                        == Array(after.utf8))
                #expect(result.lines.compactMap(\.oldNumber) == Array(1..<(LineDiff.lines(before).count + 1)))
                #expect(result.lines.compactMap(\.newNumber) == Array(1..<(LineDiff.lines(after).count + 1)))
            }
        }
    }
}

@Test func diffLineSplittingMatchesCharactersAndPreservesExactUTF8() throws {
    let tokens = [
        "", "x", "\n", "\r", "\r\n", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}",
        "\u{84}", "\u{A0}", "\u{202F}", "😀", "e\u{301}", "👩‍💻", "🇨🇳",
    ]
    for left in tokens {
        for right in tokens {
            let input = left + right
            var expected = [[UInt8]]()
            var row = [UInt8]()
            for character in input {
                row.append(contentsOf: String(character).utf8)
                if character.isNewline {
                    expected.append(row)
                    row.removeAll(keepingCapacity: true)
                }
            }
            if !row.isEmpty { expected.append(row) }
            #expect(LineDiff.lines(input).map { Array($0.utf8) } == expected)
            let decoded = try TextLimits.decodeSnapshot(Data(input.utf8), indexed: false)
            #expect(decoded.lineStarts == nil)
            #expect(decoded.validatedLineCount == 1 + input.filter(\.isNewline).count)
            #expect(decoded.containsCarriageReturn == input.utf8.contains(13))
        }
    }
}

@Test func sideBySideProjectionAlignsChangesAndPreservesBothSides() {
    let result = DiffResult(
        lines: [
            DiffLine(text: "before\n", kind: .context, oldNumber: 1, newNumber: 1),
            DiffLine(text: "old A\n", kind: .removed, oldNumber: 2, newNumber: nil),
            DiffLine(text: "old B\n", kind: .removed, oldNumber: 3, newNumber: nil),
            DiffLine(text: "new A\n", kind: .added, oldNumber: nil, newNumber: 2),
            DiffLine(text: "middle\n", kind: .context, oldNumber: 4, newNumber: 3),
            DiffLine(text: "终わり", kind: .added, oldNumber: nil, newNumber: 4),
        ],
        isCoarse: false)

    let projection = SideBySideProjection(result: result)
    #expect(projection.rows.count == 5)
    #expect(projection.rows[0].before?.text == "before\n")
    #expect(projection.rows[0].after?.text == "before\n")
    #expect(projection.rows[1].before?.text == "old A\n")
    #expect(projection.rows[1].after?.text == "new A\n")
    #expect(projection.rows[2].before?.text == "old B\n")
    #expect(projection.rows[2].after == nil)
    #expect(projection.rows[3].before?.text == "middle\n")
    #expect(projection.rows[3].after?.text == "middle\n")
    #expect(projection.rows[4].before == nil)
    #expect(projection.rows[4].after?.text == "终わり")
    #expect(projection.hunkStarts.count == UnifiedProjection(result: result).hunkStarts.count)
    #expect(projection.before.rows.contains { $0.isPlaceholder })
    #expect(projection.after.rows.contains { $0.isPlaceholder })
}

@Test func splitDiffCarriesNestedMultilineSyntaxAcrossVirtualRows() throws {
    let result = DiffResult(
        lines: [
            DiffLine(text: "a\n", kind: .context, oldNumber: 1, newNumber: 1),
            DiffLine(text: "only before\n", kind: .removed, oldNumber: 2, newNumber: nil),
            DiffLine(text: "😀", kind: .context, oldNumber: 3, newNumber: 2),
        ], isCoarse: false)
    let spans = [
        SyntaxSpan(range: NSRange(location: 0, length: 4), kind: .comment),
        SyntaxSpan(range: NSRange(location: 1, length: 2), kind: .string),
    ]
    let column = try SideBySideProjection.cancellable(result: result, beforeSyntax: [], afterSyntax: spans)
        .after
    #expect(column.text == "a\n\n😀\n")
    #expect(
        column.syntax.map(\.range) == [
            NSRange(location: 0, length: 2), NSRange(location: 1, length: 1),
            NSRange(location: 3, length: 2), NSRange(location: 3, length: 1),
        ])
    #expect(column.syntax.map(\.kind) == [.comment, .string, .comment, .string])
}

@Test func sideBySideProjectionGroupsNearbyChangesLikeUnifiedProjection() {
    let lines = (0..<30).map { index in
        DiffLine(
            text: "line \(index)\n", kind: index == 4 || index == 8 || index == 24 ? .added : .context,
            oldNumber: index + 1, newNumber: index + 1)
    }
    let result = DiffResult(lines: lines, isCoarse: false)
    #expect(
        SideBySideProjection(result: result).hunkStarts.count
            == UnifiedProjection(result: result).hunkStarts.count)
}

@Test func myersRepeatedLinesMatchReferenceAndReconstructBytes() async throws {
    var seed: UInt64 = 0x1289_8342
    func random(_ upperBound: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1
        return Int((seed >> 32) % UInt64(upperBound))
    }
    let choices = ["a\n", "b\n", "é\n", "e\u{301}\n", "\n", "中文\n"]
    func text() -> String {
        let count = random(18)
        var value = (0..<count).map { _ in choices[random(choices.count)] }.joined()
        if !value.isEmpty && random(2) == 0 { value.removeLast() }
        return value
    }
    func distance(_ left: [String], _ right: [String]) -> Int {
        var previous = Array(0...right.count)
        for (index, old) in left.enumerated() {
            var current = [index + 1] + Array(repeating: 0, count: right.count)
            for (column, new) in right.enumerated() {
                current[column + 1] =
                    old.utf8.elementsEqual(new.utf8)
                    ? previous[column] : min(previous[column + 1], current[column]) + 1
            }
            previous = current
        }
        return previous[right.count]
    }
    let diff = LineDiff(cellBudget: 1, myersDistanceBudget: 64)
    for iteration in 0..<500 {
        let before = text()
        let after = text()
        let result = try await diff.compare(before: before, after: after)
        #expect(!result.isCoarse, "Case \(iteration) should remain exact")
        let reconstructedBefore = result.lines.filter { $0.kind != .added }.map(\.text).joined()
        let reconstructedAfter = result.lines.filter { $0.kind != .removed }.map(\.text).joined()
        #expect(reconstructedBefore.utf8.elementsEqual(before.utf8))
        #expect(reconstructedAfter.utf8.elementsEqual(after.utf8))
        #expect(result.added + result.removed == distance(LineDiff.lines(before), LineDiff.lines(after)))
    }
}

@Test func largeRewriteIsBounded() async throws {
    let old = (0..<2000).map { "old \($0)\n" }.joined()
    let new = (0..<2000).map { "new \($0)\n" }.joined()
    let result = try await LineDiff().compare(before: old, after: new)
    #expect(result.isCoarse)
    #expect(result.added == 2000 && result.removed == 2000)
}

@Test func largeSparseEditsUseExactBoundedDiff() async throws {
    var lines = (0..<20_000).map { "line \($0)\n" }
    let before = lines.joined()
    lines[4_000] = "changed one\n"
    lines[15_000] = "changed two\n"
    let result = try await LineDiff().compare(before: before, after: lines.joined())
    #expect(!result.isCoarse)
    #expect(result.added == 2 && result.removed == 2)
    #expect(result.lines.filter { $0.kind == .context }.count == 19_998)
}

@Test func standardLargeFileRetainsSyntaxAtTheEnd() async throws {
    let text = (0..<20_000).map { "export const item\($0): string = \"fixture\";\n" }.joined()
    let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/sample.ts"), version: 1, text: text)
    let highlights = await TreeSyntax().highlightsWithStatus(for: snapshot)
    #expect(!highlights.isLimited)
    #expect(highlights.spans.count > 30_000)
    let lastLine = (text as NSString).range(of: "export const item19999", options: .backwards)
    #expect(highlights.spans.contains { NSIntersectionRange($0.range, lastLine).length > 0 })
}

@Test func supportedSyntaxLanguagesColorizeCoreTokenCategories() async {
    let fixtures: [(String, String, [(String, SyntaxKind)])] = [
        (
            "sample.ts",
            "export const value: Widget = \"ok\"; // note\nconst count = 42;",
            [
                ("export", .keyword), ("Widget", .type), ("\"ok\"", .string), ("// note", .comment),
                ("42", .number),
            ]
        ),
        (
            "sample.swift",
            "public struct Widget { let count: Int = 42; } // note\nlet title = \"ok\"",
            [
                ("public", .keyword), ("Widget", .type), ("\"ok\"", .string), ("// note", .comment),
                ("42", .number),
            ]
        ),
        (
            "sample.rs",
            "pub struct Widget { pub fn count() -> i32 { 42 } } // note\nlet title = \"ok\";",
            [
                ("pub", .keyword), ("Widget", .type), ("\"ok\"", .string), ("// note", .comment),
                ("42", .number),
            ]
        ),
        (
            "sample.java",
            "public class Widget { String title = \"ok\"; int count = 42; } // note",
            [
                ("public", .keyword), ("Widget", .type), ("String", .type), ("\"ok\"", .string),
                ("// note", .comment), ("42", .number),
            ]
        ),
        (
            "sample.py",
            "def widget(count):\n    title = \"ok\"  # note\n    value = 42",
            [("def", .keyword), ("\"ok\"", .string), ("# note", .comment), ("42", .number)]
        ),
    ]

    for (path, text, expected) in fixtures {
        let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/fixture/" + path), version: 1, text: text)
        let spans = await TreeSyntax().highlightsWithStatus(for: snapshot).spans
        let source = text as NSString
        for (token, kind) in expected {
            let range = source.range(of: token)
            #expect(
                spans.contains { $0.kind == kind && $0.range == range },
                "\(path) should mark \(token) as \(kind)"
            )
        }
    }

    let text = "export const value: Widget = \"ok\";"
    let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/fixture/typed.ts"), version: 1, text: text)
    let spans = await TreeSyntax().highlightsWithStatus(for: snapshot).spans
    let source = text as NSString
    #expect(!spans.contains { $0.kind == .type && $0.range == source.range(of: "value") })
}

@Test func transientBaselineHighlightDoesNotRemainInParserCache() async throws {
    let url = URL(fileURLWithPath: "/sample.ts")
    let working = TextSnapshot(url: url, version: 1, text: "const current = 1;\n")
    let baseline = TextSnapshot(url: url, version: 2, text: "const previous = 2;\n")
    let parser = TreeSyntax()
    let initial = await parser.highlightsWithStatus(for: working)
    #expect(!initial.isLimited && !initial.spans.isEmpty)
    #expect(await parser.retainedSnapshot == working)
    let temporary = await parser.transientHighlightsWithStatus(for: baseline)
    let reference = await TreeSyntax().highlightsWithStatus(for: baseline)
    #expect(!temporary.isLimited)
    #expect(temporary.spans.map(\.range) == reference.spans.map(\.range))
    #expect(temporary.spans.map(\.kind) == reference.spans.map(\.kind))
    #expect(await parser.retainedSnapshot == nil)
    let resumed = await parser.highlightsWithStatus(for: working)
    #expect(resumed.spans.map(\.range) == initial.spans.map(\.range))
    #expect(resumed.spans.map(\.kind) == initial.spans.map(\.kind))
    #expect(await parser.retainedSnapshot == working)
    let oversized = TextSnapshot(url: url, version: 3, text: String(repeating: "x", count: 5 * 1_024 * 1_024))
    let rejected = await parser.transientHighlightsWithStatus(for: oversized)
    #expect(rejected.isLimited)
    #expect(await parser.retainedSnapshot == nil)

    let budget = WorkAdmission(maximumJobs: 1)
    let waitingParser = TreeSyntax(admission: budget)
    _ = await waitingParser.highlightsWithStatus(for: working)
    let admissionPermit = try await budget.acquire(bytes: 1)
    let waiting = Task { await waitingParser.transientHighlightsWithStatus(for: baseline) }
    waiting.cancel()
    #expect(await waiting.value.isLimited)
    #expect(await waitingParser.retainedSnapshot == nil)
    await admissionPermit.release()
}

@Test func failedIncrementalParseReleasesReusedTreeOnlyOnce() {
    let allocation = UnsafeMutableRawPointer.allocate(
        byteCount: MemoryLayout<UInt8>.size, alignment: MemoryLayout<UInt8>.alignment)
    let oldTree = OpaquePointer(allocation)
    var storedTree: OpaquePointer? = oldTree
    var releasedTrees: [OpaquePointer] = []

    TreeOwnership.finishParse(
        nil, replacing: oldTree, storedTree: &storedTree
    ) { tree in
        releasedTrees.append(tree)
        UnsafeMutableRawPointer(tree).deallocate()
    }

    #expect(storedTree == nil)
    #expect(releasedTrees == [oldTree])
}

@Test func typescriptHighlightsDirectCallsAndConstructors() async {
    let text = "const c = new EmailClient();\nconst html = renderTemplate(input);\nclient.send(html);\n"
    let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/sample.ts"), version: 1, text: text)
    let highlights = await TreeSyntax().highlightsWithStatus(for: snapshot)
    let source = text as NSString
    #expect(!highlights.isLimited)
    #expect(
        highlights.spans.contains {
            $0.kind == .constructor && $0.range == source.range(of: "EmailClient")
        })
    #expect(
        highlights.spans.contains {
            $0.kind == .functionCall && $0.range == source.range(of: "renderTemplate")
        })
    #expect(
        !highlights.spans.contains {
            $0.kind == .functionCall && $0.range == source.range(of: "send")
        })
}

@Test func syntaxBudgetReportsIncompleteInsteadOfSilentlyTruncating() async throws {
    let line = "let a=true; let b=false; let c=true;\n"
    let text = String(repeating: line, count: 25_000)
    let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/dense.ts"), version: 1, text: text)
    let highlights = await TreeSyntax().highlightsWithStatus(for: snapshot)
    #expect(highlights.isLimited)
    #expect(highlights.spans.count <= 120_000)
}

@Test func typescriptHighlightsParameterDeclarationsWithoutColoringReferences() async {
    let text =
        "function run(input: Value, optional?: string, fallback = input) { return input }\n"
        + "const f = item => item\n"
    let source = text as NSString
    let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/sample.ts"), version: 1, text: text)
    let spans = await TreeSyntax().highlightsWithStatus(for: snapshot).spans
    for name in ["input", "optional", "fallback", "item"] {
        #expect(spans.contains { $0.kind == .parameter && $0.range == source.range(of: name) })
    }
    let inputReference = source.range(of: "input", options: .backwards)
    let itemReference = source.range(of: "item", options: .backwards)
    #expect(!spans.contains { $0.kind == .parameter && $0.range == inputReference })
    #expect(!spans.contains { $0.kind == .parameter && $0.range == itemReference })
}

@Test func typescriptDestructuredParameterBindingsExcludeReferencesAndPropertyKeys() async {
    let text = """
        function run({name, key: alias = fallback, nested: {count}, [lookup]: computed, ...rest},
                     [first, second = fallback]) { return name + alias + first }
        const {local} = object
        """
    let source = text as NSString
    for ext in ["ts", "tsx", "js", "jsx"] {
        let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/sample.\(ext)"), version: 1, text: text)
        let spans = await TreeSyntax().highlightsWithStatus(for: snapshot).spans
        for name in ["name", "alias", "count", "computed", "rest", "first", "second"] {
            #expect(
                spans.contains { $0.kind == .parameter && $0.range == source.range(of: name) },
                "\(ext): \(name)")
        }
        for name in ["key", "nested", "fallback", "lookup", "local"] {
            #expect(
                !spans.contains { $0.kind == .parameter && $0.range == source.range(of: name) },
                "\(ext): \(name)")
        }
        for name in ["name", "alias", "first"] {
            #expect(
                !spans.contains {
                    $0.kind == .parameter && $0.range == source.range(of: name, options: .backwards)
                })
        }
    }
}

@Test func cancelledSyntaxWaitingForBudgetAllowsAnotherFile() async throws {
    let admission = WorkAdmission(maximumJobs: 1)
    let syntax = TreeSyntax(admission: admission)
    let admissionPermit = try await admission.acquire(bytes: 64 * 1_024 * 1_024)
    let text = String(repeating: "return ", count: 280_000)
    let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/large.py"), version: 1, text: text)
    let task = Task.detached { await syntax.highlightsWithStatus(for: snapshot) }
    task.cancel()
    let result = await task.value
    #expect(result.isLimited)
    #expect(result.spans.isEmpty)
    await admissionPermit.release()
    #expect(await admission.activeJobs == 0)
    #expect(await admission.admittedBytes == 0)
    let next = TextSnapshot(url: URL(fileURLWithPath: "/next.py"), version: 2, text: "return True\n")
    let nextResult = await syntax.highlightsWithStatus(for: next)
    #expect(!nextResult.isLimited)
    #expect(!nextResult.spans.isEmpty)
}

@Test(arguments: ["ts", "py"])
func cancelledTreeSitterParseAllowsAnotherFile(fileExtension: String) async throws {
    let admission = WorkAdmission(maximumJobs: 1)
    let syntax = TreeSyntax(admission: admission)
    let line =
        fileExtension == "py"
        ? "value: str = 'example'  # sample\n" : "export const value: string = 'example';\n"
    let text = String(repeating: line, count: 45_000)
    let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/large.\(fileExtension)"), version: 1, text: text)
    let task = Task.detached { await syntax.highlightsWithStatus(for: snapshot) }
    var observedRunning = false
    for _ in 0..<1_000 {
        if await admission.activeJobs == 1 {
            observedRunning = true
            break
        }
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(observedRunning)
    try await Task.sleep(for: .milliseconds(10))
    task.cancel()
    let result = await task.value
    #expect(result.isLimited)
    #expect(await admission.activeJobs == 0)
    #expect(await admission.admittedBytes == 0)
    let next = TextSnapshot(url: URL(fileURLWithPath: "/next.ts"), version: 2, text: "const x = 1;\n")
    let nextResult = await syntax.highlightsWithStatus(for: next)
    #expect(!nextResult.isLimited)
    #expect(!nextResult.spans.isEmpty)
}

@Test func standardHundredSparseEditsStayPreciseWithinBoundedDistance() async throws {
    var lines = (0..<20_000).map { "line \($0)\n" }
    let before = lines.joined()
    for index in 0..<100 {
        let line = index * 199 + 5
        lines[line] = lines[line].replacingOccurrences(of: "line", with: "updated")
    }
    let after = lines.joined()
    let result = try await LineDiff().compare(before: before, after: after)
    #expect(!result.isCoarse)
    #expect(result.added == 100 && result.removed == 100)
    #expect(
        result.lines.filter { $0.kind != .added }.map(\.text).joined() == before,
        "The old side must reconstruct byte for byte")
    #expect(
        result.lines.filter { $0.kind != .removed }.map(\.text).joined() == after,
        "The new side must reconstruct byte for byte")
}

@Test func boundedDiffPreservesBothSidesAtEditDistanceLimit() async throws {
    let original = (0..<3_000).map { "line \($0)\n" }
    let before = original.joined()
    let myersOnlyDiff = LineDiff(anchorLineBudget: 0)
    for edits in [128, 129] {
        var changed = original
        for index in 0..<edits { changed[index * 20 + 5] = "changed \(index)\n" }
        let after = changed.joined()
        let result = try await myersOnlyDiff.compare(before: before, after: after)
        #expect(result.isCoarse == (edits == 129))
        if edits == 128 { #expect(result.added == edits && result.removed == edits) }
        #expect(result.lines.filter { $0.kind != .added }.map(\.text).joined() == before)
        #expect(result.lines.filter { $0.kind != .removed }.map(\.text).joined() == after)
    }

    // Default LineDiff uses Patience/Histogram anchor partitioning beyond Myers' distance limit.
    var heavyChanged = original
    for index in 0..<260 { heavyChanged[index * 11 + 3] = "changed \(index)\n" }
    let heavyAfter = heavyChanged.joined()
    let anchored = try await LineDiff().compare(before: before, after: heavyAfter)
    #expect(!anchored.isCoarse)
    #expect(anchored.added == 260 && anchored.removed == 260)
    #expect(anchored.lines.filter { $0.kind != .added }.map(\.text).joined() == before)
    #expect(anchored.lines.filter { $0.kind != .removed }.map(\.text).joined() == heavyAfter)
}

@Test func documentVersionsAndValidation() async throws {
    let folder = try TemporaryFolder()
    let url = folder.url.appendingPathComponent("file.ts")
    let store = DocumentStore(io: BoundedIO())
    try "const text = '😃';\n".write(to: url, atomically: true, encoding: .utf8)
    async let first = store.read(url)
    async let second = store.read(url)
    let (a, b) = try await (first, second)
    #expect(a.version == b.version)
    try "const text = '😄';\n".write(to: url, atomically: true, encoding: .utf8)
    let c = try await store.read(url)
    #expect(c.version > a.version)
    try Data([0, 1]).write(to: url)
    await #expect(throws: WorkspaceFailure.self) { try await store.read(url) }
    try Data([0xFF]).write(to: url)
    await #expect(throws: WorkspaceFailure.self) { try await store.read(url) }
    try Data(repeating: 65, count: 2 * 1024 * 1024 + 1).write(to: url)
    await #expect(throws: WorkspaceFailure.self) { try await store.read(url) }
    try "".write(to: url, atomically: true, encoding: .utf8)
    let empty = try await store.read(url)
    #expect(empty.text.isEmpty)
}

@Test func incrementalSyntaxMatchesFreshParsing() async throws {
    let parser = TreeSyntax()
    let url = URL(fileURLWithPath: "/fixture/example.ts")
    let versions = [
        "const a = '😃';\n", "const a = '😄';\n", "// 中文\nconst a: string = 'é';\n", "",
        "export const a = 42;\n",
    ]
    for (index, text) in versions.enumerated() {
        let snapshot = TextSnapshot(url: url, version: UInt64(index), text: text)
        let incremental = await parser.highlights(for: snapshot)
        let fresh = await TreeSyntax().highlights(for: snapshot)
        #expect(incremental.map(\.range) == fresh.map(\.range))
        #expect(incremental.map { String(describing: $0.kind) } == fresh.map { String(describing: $0.kind) })
        #expect(incremental.allSatisfy { NSMaxRange($0.range) <= text.utf16.count })
    }
}

@Test func incrementalEditPointsUseUTF8BytesAndPreserveLongPrefixCoordinates() async throws {
    let base = (0..<20_000).map {
        "export const item\(String(format: "%05d", $0)): string = \"Loffo fixture \(String(format: "%05d", $0))\";\n"
    }.joined()
    let cases = [
        (
            base,
            base.replacingOccurrences(
                of: "export const item19997: string = \"Loffo fixture 19997\";",
                with: "export const item19997: string = \"😃\";\nextra")
        ),
        ("const value = '😃';\nnext\n", "const value = '😄';\nnext\n"),
        ("first\r\nsecond\r\n", "first\r\nsecond updated\r\n"),
    ]

    func point(_ bytes: [UInt8], before end: Int) -> (UInt32, UInt32) {
        var row: UInt32 = 0
        var column: UInt32 = 0
        for byte in bytes[..<end] {
            if byte == 10 {
                row += 1
                column = 0
            } else {
                column += 1
            }
        }
        return (row, column)
    }

    for (oldText, newText) in cases {
        let old = Array(oldText.utf8)
        let new = Array(newText.utf8)
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        while prefix > 0, prefix < old.count, old[prefix] & 0xC0 == 0x80 { prefix -= 1 }
        var suffix = 0
        while suffix < min(old.count, new.count) - prefix,
            old[old.count - suffix - 1] == new[new.count - suffix - 1]
        { suffix += 1 }
        while suffix > 0, old[old.count - suffix] & 0xC0 == 0x80 { suffix -= 1 }

        let edit = TreeSyntax.edit(from: old, to: new)
        let expectedStart = point(old, before: prefix)
        let expectedOldEnd = point(old, before: old.count - suffix)
        let expectedNewEnd = point(new, before: new.count - suffix)
        #expect(edit.start_byte == UInt32(prefix))
        #expect(edit.old_end_byte == UInt32(old.count - suffix))
        #expect(edit.new_end_byte == UInt32(new.count - suffix))
        #expect(edit.start_point.row == expectedStart.0)
        #expect(edit.start_point.column == expectedStart.1)
        #expect(edit.old_end_point.row == expectedOldEnd.0)
        #expect(edit.old_end_point.column == expectedOldEnd.1)
        #expect(edit.new_end_point.row == expectedNewEnd.0)
        #expect(edit.new_end_point.column == expectedNewEnd.1)

        let url = URL(fileURLWithPath: "/fixture/late-edit.ts")
        let parser = TreeSyntax()
        _ = await parser.highlights(for: TextSnapshot(url: url, version: 1, text: oldText))
        let incremental = await parser.highlights(for: TextSnapshot(url: url, version: 2, text: newText))
        let fresh = await TreeSyntax().highlights(for: TextSnapshot(url: url, version: 2, text: newText))
        #expect(incremental.map(\.range) == fresh.map(\.range))
        #expect(incremental.map { String(describing: $0.kind) } == fresh.map { String(describing: $0.kind) })
    }
}

@Test func standardSizeTypeScriptKeepsBoundedSyntaxHighlights() async throws {
    let text = (0..<20_000).map {
        "export const item\($0): string = \"fixture \($0)\";\n"
    }.joined()
    let url = URL(fileURLWithPath: "/fixture/standard.ts")
    let spans = await TreeSyntax().highlights(for: TextSnapshot(url: url, version: 1, text: text))
    #expect(!spans.isEmpty)
    #expect(spans.count <= 120_000)
    #expect(spans.allSatisfy { NSMaxRange($0.range) <= text.utf16.count })
}

@Test func folderBrowsingWithoutGit() async throws {
    let folder = try TemporaryFolder()
    try "hello".write(to: folder.url.appendingPathComponent("readme.md"), atomically: true, encoding: .utf8)
    let hidden = folder.url.appendingPathComponent("node_modules")
    try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
    try "ignored".write(to: hidden.appendingPathComponent("large.ts"), atomically: true, encoding: .utf8)
    let workspace = LocalWorkspace(gitExecutable: nil)
    let result = try await workspace.files(in: folder.url)
    #expect(result.files.map(\.path) == ["readme.md"])
    #expect(!result.usesGitIgnore)
    await #expect(throws: WorkspaceFailure.self) {
        try await workspace.baseline(in: folder.url, path: "readme.md", workingText: "hello")
    }
}

@Test @MainActor func watcherLeasesSurviveOtherWindowClosing() async throws {
    let folder = try TemporaryFolder()
    let file = folder.url.appendingPathComponent("watched.ts")
    try "old".write(to: file, atomically: true, encoding: .utf8)
    let hub = FileWatchHub()
    var received = 0
    let first = hub.observe(file) {}
    let second = hub.observe(file) { received += 1 }
    await second.waitUntilReady()
    #expect(hub.subscriptionCount == 2)
    first.cancel()
    first.cancel()
    #expect(hub.subscriptionCount == 1)
    try "new".write(to: file, atomically: true, encoding: .utf8)
    for _ in 0..<100 where received == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(received > 0)
    second.cancel()
    #expect(hub.subscriptionCount == 0)
}

@Test @MainActor func changingSelectionRejectsOldAsyncRead() async throws {
    let workspace = DelayedWorkspace()
    let model = WorkspaceModel(
        workspace: workspace, syntax: TreeSyntax(), diff: LineDiff(), observer: FileWatchHub())
    await model.open(URL(fileURLWithPath: "/nonexistent"))
    model.select("old.ts")
    try await Task.sleep(for: .milliseconds(70))
    model.select("new.ts")
    for _ in 0..<100 where model.presentation?.text != "new.ts" {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.presentation?.text == "new.ts")
    model.close()
}

@Test @MainActor func failedSameFileRefreshKeepsLastReadableTextAndMarksItStale() async throws {
    let folder = try TemporaryFolder()
    let workspace = RefreshFailureWorkspace()
    let model = WorkspaceModel(
        workspace: workspace, syntax: TreeSyntax(), diff: LineDiff(), observer: FileWatchHub())
    defer { model.close() }
    await model.open(folder.url)
    model.select("sample.ts")
    for _ in 0..<400 where model.presentation?.text != "Read 1" {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.presentation?.text == "Read 1")

    await workspace.setState(.temporarilyUnavailable)
    model.reload()
    for _ in 0..<400 where model.error == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.error == "temporary read failure")
    #expect(model.presentation?.text == "Read 1")
    #expect(model.isPresentationStale)

    await workspace.setState(.readable(version: 2))
    model.reload()
    for _ in 0..<400 where model.presentation?.text != "Read 2" {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.presentation?.text == "Read 2")
    #expect(model.error == nil)
    #expect(!model.isPresentationStale)
}

private actor RefreshFailureWorkspace: TestWorkspaceReading {
    enum State {
        case readable(version: UInt64)
        case temporarilyUnavailable
    }
    private var state: State = .readable(version: 1)

    func files(in root: URL) -> FileListing {
        FileListing(files: [], isLimited: false, usesGitIgnore: false)
    }

    func read(_ url: URL) async throws -> TextSnapshot {
        guard case .readable(let version) = state else {
            throw WorkspaceFailure.unavailable("temporary read failure")
        }
        return TextSnapshot(url: url, version: version, text: "Read \(version)")
    }

    func setState(_ state: State) { self.state = state }

    func baseline(in root: URL, path: String, workingText: String) -> ComparisonInput {
        ComparisonInput(before: "", after: workingText, label: "HEAD")
    }
}

private actor DelayedWorkspace: TestWorkspaceReading {
    func files(in root: URL) -> FileListing { .init(files: [], isLimited: false, usesGitIgnore: false) }
    func read(_ url: URL) async throws -> TextSnapshot {
        if url.lastPathComponent == "old.ts" { try await Task.sleep(for: .milliseconds(150)) }
        return .init(url: url, version: 1, text: url.lastPathComponent)
    }
    func baseline(in root: URL, path: String, workingText: String) -> ComparisonInput {
        .init(before: "", after: workingText, label: "test")
    }
}

private actor CancellableReadWorkspace: TestWorkspaceReading {
    private(set) var started = false
    private(set) var cancelled = false
    func files(in root: URL) -> FileListing {
        FileListing(files: [], isLimited: false, usesGitIgnore: false)
    }
    func read(_ url: URL) async throws -> TextSnapshot {
        if url.lastPathComponent == "old.ts" {
            started = true
            do { try await Task.sleep(for: .seconds(10)) } catch {
                cancelled = true
                throw error
            }
        }
        return TextSnapshot(url: url, version: 1, text: url.lastPathComponent)
    }
    func baseline(in root: URL, path: String, workingText: String) -> ComparisonInput {
        ComparisonInput(before: "", after: workingText, label: "HEAD")
    }
}

@Test @MainActor func switchingFilesCancelsObsoleteCooperativeRead() async throws {
    let folder = try TemporaryFolder()
    let workspace = CancellableReadWorkspace()
    let model = WorkspaceModel(
        workspace: workspace, syntax: TreeSyntax(), diff: LineDiff(), observer: FileWatchHub())
    defer { model.close() }
    await model.open(folder.url)
    model.select("old.ts")
    for _ in 0..<400 where !(await workspace.started) { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await workspace.started)
    model.select("new.ts")
    for _ in 0..<400 where model.presentation?.text != "new.ts" {
        try await Task.sleep(for: .milliseconds(10))
    }
    for _ in 0..<1_000 where !(await workspace.cancelled) { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await workspace.cancelled)
    #expect(model.presentation?.text == "new.ts")
}

private actor UncooperativeReadWorkspace: TestWorkspaceReading {
    private var continuations: [String: CheckedContinuation<Void, Never>] = [:]
    private var active = 0
    var currentActive: Int { active }
    private(set) var maximumActive = 0
    func files(in root: URL) -> FileListing {
        FileListing(files: [], isLimited: false, usesGitIgnore: false)
    }
    func read(_ url: URL) async -> TextSnapshot {
        active += 1
        maximumActive = max(maximumActive, active)
        let name = url.lastPathComponent
        if name.hasPrefix("slow") { await withCheckedContinuation { continuations[name] = $0 } }
        active -= 1
        return TextSnapshot(url: url, version: 1, text: name)
    }
    func isWaiting(_ name: String) -> Bool { continuations[name] != nil }
    func release(_ name: String) { continuations.removeValue(forKey: name)?.resume() }
    func releaseAll() {
        let pending = continuations.values
        continuations.removeAll()
        for continuation in pending { continuation.resume() }
    }
    func baseline(in root: URL, path: String, workingText: String) -> ComparisonInput {
        ComparisonInput(before: "", after: workingText, label: "HEAD")
    }
}

@Test @MainActor func rapidSwitchesBoundUncooperativeReadsAndShowLatest() async throws {
    let folder = try TemporaryFolder()
    let workspace = UncooperativeReadWorkspace()
    let model = WorkspaceModel(
        workspace: workspace, syntax: TreeSyntax(), diff: LineDiff(), observer: FileWatchHub())
    defer { model.close() }
    await model.open(folder.url)
    model.select("slow-1.ts")
    for _ in 0..<400 where !(await workspace.isWaiting("slow-1.ts")) {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await workspace.isWaiting("slow-1.ts"))
    model.select("slow-2.ts")
    for _ in 0..<400 where !(await workspace.isWaiting("slow-2.ts")) {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await workspace.isWaiting("slow-2.ts"))
    for index in 3...50 { model.select("slow-\(index).ts") }
    model.select("latest.ts")
    #expect(await workspace.maximumActive <= 2)
    await workspace.release("slow-1.ts")
    for _ in 0..<400 where model.presentation?.text != "latest.ts" {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.presentation?.text == "latest.ts")
    #expect(await workspace.isWaiting("slow-2.ts"))
    #expect(await workspace.maximumActive <= 2)
    await workspace.releaseAll()
}

@Test @MainActor func closingWindowDoesNotRetainItForUncooperativeRead() async throws {
    let folder = try TemporaryFolder()
    let workspace = UncooperativeReadWorkspace()
    var model: WorkspaceModel? = WorkspaceModel(
        workspace: workspace, syntax: TreeSyntax(), diff: LineDiff(), observer: FileWatchHub())
    weak let weakModel = model
    await model?.open(folder.url)
    model?.select("slow-1.ts")
    for _ in 0..<400 where !(await workspace.isWaiting("slow-1.ts")) {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await workspace.isWaiting("slow-1.ts"))
    model?.close()
    model = nil
    for _ in 0..<100 where weakModel != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(weakModel == nil)
    await workspace.releaseAll()
}

@Test @MainActor func appReadBudgetSurvivesClosedWindowsUntilProvidersExit() async throws {
    let folder = try TemporaryFolder()
    let workspace = UncooperativeReadWorkspace()
    let admission = WorkAdmission(maximumJobs: 2, maximumBytes: 2)
    let observer = FileWatchHub()
    var models: [WorkspaceModel] = []
    for index in 0..<5 {
        let model = WorkspaceModel(
            workspace: workspace, syntax: TreeSyntax(), diff: LineDiff(), observer: observer,
            appReadAdmission: admission)
        await model.open(folder.url)
        model.select("slow-\(index).ts")
        models.append(model)
    }
    for _ in 0..<400 where await workspace.currentActive < 2 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await workspace.currentActive == 2)
    #expect(await admission.activeJobs == 2)
    #expect(await workspace.maximumActive <= 2)
    for model in models { model.close() }
    models.removeAll()
    for _ in 0..<400 where await admission.activeJobs != 2 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await admission.activeJobs == 2)

    let next = WorkspaceModel(
        workspace: workspace, syntax: TreeSyntax(), diff: LineDiff(), observer: observer,
        appReadAdmission: admission)
    defer { next.close() }
    await next.open(folder.url)
    next.select("latest.ts")
    try await Task.sleep(for: .milliseconds(50))
    #expect(next.presentation == nil)
    #expect(await workspace.maximumActive <= 2)
    if await workspace.isWaiting("slow-0.ts") {
        await workspace.release("slow-0.ts")
    } else if await workspace.isWaiting("slow-1.ts") {
        await workspace.release("slow-1.ts")
    } else if await workspace.isWaiting("slow-2.ts") {
        await workspace.release("slow-2.ts")
    } else if await workspace.isWaiting("slow-3.ts") {
        await workspace.release("slow-3.ts")
    } else {
        await workspace.release("slow-4.ts")
    }
    for _ in 0..<400 where next.presentation?.text != "latest.ts" {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(next.presentation?.text == "latest.ts")
    #expect(await workspace.maximumActive <= 2)
    await workspace.releaseAll()
    for _ in 0..<400 where await admission.activeJobs != 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await admission.activeJobs == 0)
    #expect(await admission.admittedBytes == 0)
}

final class TemporaryFolder: Sendable {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("loffo-test-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

@Test func documentCacheKeepsRecentlyReadSnapshotsWhenEvicting() async throws {
    let folder = try TemporaryFolder()
    let store = DocumentStore(io: BoundedIO())
    let files = (0..<9).map { folder.url.appendingPathComponent("file-\($0).txt") }
    for (index, file) in files.enumerated() {
        try "content \(index)\n".write(to: file, atomically: true, encoding: .utf8)
    }
    var versions: [UInt64] = []
    for file in files.prefix(8) { versions.append(try await store.read(file).version) }
    #expect(try await store.read(files[0]).version == versions[0])
    _ = try await store.read(files[8])
    #expect(try await store.read(files[0]).version == versions[0])
    #expect(try await store.read(files[1]).version != versions[1])
}

@Test func documentCacheEvictsByBytesBeforeEntryCount() async throws {
    let folder = try TemporaryFolder()
    let store = DocumentStore(io: BoundedIO())
    let content = String(repeating: String(repeating: "x", count: 99) + "\n", count: 19_000)
    let files = (0..<5).map { folder.url.appendingPathComponent("large-\($0).txt") }
    for file in files { try content.write(to: file, atomically: true, encoding: .utf8) }
    var versions: [UInt64] = []
    for file in files.prefix(4) { versions.append(try await store.read(file).version) }
    #expect(try await store.read(files[0]).version == versions[0])
    _ = try await store.read(files[4])
    #expect(try await store.read(files[0]).version == versions[0])
    #expect(try await store.read(files[1]).version != versions[1])
}

@Test func discardingSnapshotsDoesNotAllowAnOlderReadToRefillTheCache() async throws {
    let folder = try TemporaryFolder()
    let file = folder.url.appendingPathComponent("sample.txt")
    try "current\n".write(to: file, atomically: true, encoding: .utf8)
    let io = BoundedIO(concurrency: 1)
    let store = DocumentStore(io: io)
    let gate = DispatchSemaphore(value: 0)
    let started = OSAllocatedUnfairLock(initialState: false)
    defer { gate.signal() }
    let blocker = Task.detached {
        try await io.run {
            started.withLock { $0 = true }
            gate.wait()
        }
    }
    for _ in 0..<300 where !started.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
    #expect(started.withLock { $0 })
    let pending = Task { try await store.read(file) }
    for _ in 0..<300 where await io.queuedOperationCount == 0 {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await io.queuedOperationCount == 1)
    await store.discardCachedSnapshots()
    gate.signal()
    try await blocker.value
    let old = try await pending.value
    let reloaded = try await store.read(file)
    #expect(old.text == reloaded.text)
    #expect(old.version != reloaded.version)
    #expect(try await store.read(file).version == reloaded.version)
}

@Test func discardingSyntaxCachePreventsWaitingParseFromRetainingATree() async throws {
    let admission = WorkAdmission(maximumJobs: 1)
    let admissionPermit = try await admission.acquire(bytes: 1)
    let syntax = TreeSyntax(admission: admission)
    let snapshot = TextSnapshot(
        url: URL(fileURLWithPath: "/sample.ts"), version: 1, text: "const value = 1;\n")
    let pending = Task { await syntax.highlightsWithStatus(for: snapshot) }
    for _ in 0..<300 where await admission.queuedJobs == 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(await admission.queuedJobs == 1)
    await syntax.discardCachedTree()
    await admissionPermit.release()
    let highlights = await pending.value
    #expect(!highlights.spans.isEmpty && !highlights.isLimited)
    #expect(await syntax.retainedSnapshot == nil)
    _ = await syntax.highlightsWithStatus(for: snapshot)
    #expect(await syntax.retainedSnapshot == snapshot)
    await syntax.discardCachedTree()
    #expect(await syntax.retainedSnapshot == nil)
}

@Test func workspaceReadRejectsParentReplacementDuringRead() throws {
    let folder = try TemporaryFolder()
    let root = folder.url.appendingPathComponent("project", isDirectory: true)
    let parent = root.appendingPathComponent("src", isDirectory: true)
    let moved = root.appendingPathComponent("old-src", isDirectory: true)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    try "old\n".write(to: parent.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
    #expect(throws: WorkspaceFailure.self) {
        try StableFileReader.read(in: root, path: "src/file.txt", limit: 1_024) {
            try FileManager.default.moveItem(at: parent, to: moved)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
            try "new\n".write(
                to: parent.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        }
    }
    #expect(try StableFileReader.read(in: root, path: "src/file.txt", limit: 1_024) == Data("new\n".utf8))
}

@Test func workspaceReadDoesNotReportMissingFileWhenItsParentWasReplaced() throws {
    let folder = try TemporaryFolder()
    let root = folder.url.appendingPathComponent("project", isDirectory: true)
    let parent = root.appendingPathComponent("src", isDirectory: true)
    let moved = root.appendingPathComponent("old-src", isDirectory: true)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    try "old\n".write(to: parent.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
    #expect(throws: WorkspaceFailure.self) {
        try StableFileReader.read(in: root, path: "src/file.txt", limit: 1_024) {
            try FileManager.default.moveItem(at: parent, to: moved)
            try FileManager.default.removeItem(at: moved.appendingPathComponent("file.txt"))
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        }
    }
}

@Test func verifiedFileReadLeaseReadsBoundedRangesAndRejectsPathReplacement() throws {
    let folder = try TemporaryFolder()
    let root = folder.url.appendingPathComponent("project", isDirectory: true)
    let sourceDirectory = root.appendingPathComponent("media", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
    let source = sourceDirectory.appendingPathComponent("clip.mp4")
    let moved = sourceDirectory.appendingPathComponent("original.mp4")
    try Data((0..<1_000_000).map { UInt8($0 % 251) }).write(to: source)
    let rootIdentity = try StableFileReader.rootIdentity(at: root)
    let lease = try VerifiedFileReadLease.open(
        in: root, path: "media/clip.mp4", expectedRootIdentity: rootIdentity)

    #expect(lease.size == 1_000_000)
    #expect(try lease.read(offset: 0, length: 32) == Data((0..<32).map(UInt8.init)))
    #expect(try lease.read(offset: 999_990, length: 32).count == 10)
    #expect(try lease.read(offset: lease.size, length: 32).isEmpty)
    #expect(try lease.read(offset: 0, length: 0).isEmpty)
    #expect(throws: WorkspaceFailure.self) {
        try lease.read(offset: 0, length: VerifiedFileReadLease.maximumReadSize + 1)
    }

    try FileManager.default.moveItem(at: source, to: moved)
    try Data("replacement".utf8).write(to: source)
    #expect(throws: WorkspaceFailure.self) { try lease.read(offset: 0, length: 32) }

    let releasableLease = try VerifiedFileReadLease.open(
        in: root, path: "media/clip.mp4", expectedRootIdentity: rootIdentity)
    releasableLease.close()
    releasableLease.close()
    #expect(throws: WorkspaceFailure.self) { try releasableLease.read(offset: 0, length: 32) }
    #expect(throws: WorkspaceFailure.self) { try releasableLease.read(offset: 0, length: 0) }
    #expect(throws: WorkspaceFailure.self) {
        try releasableLease.read(offset: releasableLease.size, length: 32)
    }
}

@Test func workspaceReadRejectsRootReplacementDuringRead() throws {
    let folder = try TemporaryFolder()
    let root = folder.url.appendingPathComponent("project", isDirectory: true)
    let moved = folder.url.appendingPathComponent("old-project", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    try "old\n".write(to: root.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
    #expect(throws: WorkspaceFailure.self) {
        try StableFileReader.read(in: root, path: "file.txt", limit: 1_024) {
            try FileManager.default.moveItem(at: root, to: moved)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try "new\n".write(to: root.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        }
    }
    #expect(try StableFileReader.read(in: root, path: "file.txt", limit: 1_024) == Data("new\n".utf8))
}

@Test func workspaceReadRejectsRootReplacementSinceFolderSelection() throws {
    let folder = try TemporaryFolder()
    let root = folder.url.appendingPathComponent("project", isDirectory: true)
    let moved = folder.url.appendingPathComponent("selected-project", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    try "selected\n".write(
        to: root.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
    let identity = try StableFileReader.rootIdentity(at: root)
    try FileManager.default.moveItem(at: root, to: moved)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    try "replacement\n".write(
        to: root.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)

    #expect(throws: WorkspaceFailure.self) {
        try StableFileReader.read(
            in: root, path: "file.txt", limit: 1_024, expectedRootIdentity: identity)
    }
}

@Test func rootIdentityPermissionFailureDoesNotMasqueradeAsRootReplacement() throws {
    let folder = try TemporaryFolder()
    let root = folder.url.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let identity = try StableFileReader.rootIdentity(at: root)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)

    do {
        try StableFileReader.validateRootIdentity(at: root, expected: identity)
        Issue.record("An unreadable root must prevent identity validation.")
    } catch let failure as WorkspaceFailure {
        guard case .unavailable = failure else {
            Issue.record("A temporary permission failure must not be reported as a replaced root.")
            return
        }
    }
}

@Test func workspaceReadReportsMissingCapturedRootAsTemporarilyUnavailable() throws {
    let folder = try TemporaryFolder()
    let root = folder.url.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let identity = try StableFileReader.rootIdentity(at: root)
    try FileManager.default.removeItem(at: root)

    do {
        _ = try StableFileReader.read(
            in: root, path: "file.txt", limit: 1_024, expectedRootIdentity: identity)
        Issue.record("A missing captured root must be rejected while recovery remains possible.")
    } catch let failure as WorkspaceFailure {
        guard case .workspaceRootTemporarilyUnavailable = failure else {
            Issue.record("A missing captured root must remain distinct from an identity replacement.")
            return
        }
    }
}

@Test func documentCacheDoesNotBypassWorkspaceRootIdentityValidation() async throws {
    let folder = try TemporaryFolder()
    let root = folder.url.appendingPathComponent("project", isDirectory: true)
    let moved = folder.url.appendingPathComponent("selected-project", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    try "selected\n".write(
        to: root.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
    let identity = try StableFileReader.rootIdentity(at: root)
    let store = DocumentStore(io: BoundedIO())
    let snapshot = try await store.read(
        in: root, path: "file.txt", allowMissing: false, expectedRootIdentity: identity)
    #expect(snapshot.text == "selected\n")

    try FileManager.default.moveItem(at: root, to: moved)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    try "replacement\n".write(
        to: root.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
    await #expect(throws: WorkspaceFailure.self) {
        try await store.read(
            in: root, path: "file.txt", allowMissing: false, expectedRootIdentity: identity)
    }
}

@Test func workspaceReadRejectsRootAncestorRedirectDuringRead() throws {
    let folder = try TemporaryFolder()
    let outside = try TemporaryFolder()
    let ancestor = folder.url.appendingPathComponent("ancestor", isDirectory: true)
    let root = ancestor.appendingPathComponent("project", isDirectory: true)
    let moved = folder.url.appendingPathComponent("old-ancestor", isDirectory: true)
    let outsideRoot = outside.url.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
    try "old\n".write(to: root.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
    try "outside\n".write(
        to: outsideRoot.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
    #expect(throws: WorkspaceFailure.self) {
        try StableFileReader.read(in: root, path: "file.txt", limit: 1_024) {
            try FileManager.default.moveItem(at: ancestor, to: moved)
            try FileManager.default.createSymbolicLink(at: ancestor, withDestinationURL: outside.url)
        }
    }
}

@Test func readerRejectsSymlinksWithoutFollowingTarget() async throws {
    let folder = try TemporaryFolder()
    let target = folder.url.appendingPathComponent("target.ts")
    let link = folder.url.appendingPathComponent("link.ts")
    try "private target".write(to: target, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let store = DocumentStore(io: BoundedIO())
    await #expect(throws: (any Error).self) { try await store.read(link) }
}

@Test func workspaceReadsCoalesceOnlyByteIdenticalPaths() async throws {
    let folder = try TemporaryFolder()
    let root = folder.url
    let composed = "caf\u{E9}.swift"
    let decomposed = "cafe\u{301}.swift"
    // Identical bytes on purpose: even a volume that aliases both names must not mask
    // accidental sharing of an in-flight read or the snapshot's version.
    for path in [composed, decomposed] {
        try "let x = 1".write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    let io = BoundedIO(concurrency: 1)
    let store = DocumentStore(io: io)
    let (entered, signalEntered) = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    let blocker = Task {
        try await io.run {
            signalEntered.yield()
            release.wait()
        }
    }
    defer { release.signal() }
    var iterator = entered.makeAsyncIterator()
    _ = await iterator.next()
    let reads = [composed, decomposed, composed].map { path in
        Task { try await store.read(in: root, path: path, allowMissing: false) }
    }
    for _ in 0..<400 where await store.activeReadSubscribers < 3 {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(await store.activeReadSubscribers == 3)
    release.signal()
    try await blocker.value
    let first = try await reads[0].value
    let second = try await reads[1].value
    #expect(first.version != second.version)
    #expect(first.content.id != second.content.id)
    #expect(try await reads[2].value.version == first.version)
    #expect(try await store.read(in: root, path: composed, allowMissing: false).version == first.version)
    #expect(try await store.read(in: root, path: decomposed, allowMissing: false).version == second.version)
}

@Test func sharedDocumentReadCancellationDoesNotCancelAnotherSubscriber() async throws {
    let folder = try TemporaryFolder()
    let file = folder.url.appendingPathComponent("shared.swift")
    try "shared content\n".write(to: file, atomically: true, encoding: .utf8)
    let io = BoundedIO(concurrency: 1)
    let store = DocumentStore(io: io)
    let (entered, signalEntered) = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    let blocker = Task {
        try await io.run {
            signalEntered.yield()
            release.wait()
        }
    }
    var iterator = entered.makeAsyncIterator()
    _ = await iterator.next()
    let first = Task { try await store.read(file) }
    let second = Task { try await store.read(file) }
    for _ in 0..<400 where await store.activeReadSubscribers < 2 {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await store.activeReadSubscribers == 2)
    first.cancel()
    await #expect(throws: CancellationError.self) { try await first.value }
    #expect(await store.activeReadSubscribers == 1)
    release.signal()
    _ = try await blocker.value
    let snapshot = try await second.value
    #expect(snapshot.text == "shared content\n")
    #expect(await store.activeReadSubscribers == 0)
}

@Test func cancelledQueuedIOIsNotExecuted() async throws {
    let io = BoundedIO(concurrency: 1)
    let (entered, signalEntered) = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    let ran = OSAllocatedUnfairLock(initialState: false)
    let blocker = Task {
        try await io.run {
            signalEntered.yield()
            release.wait()
        }
    }
    var iterator = entered.makeAsyncIterator()
    _ = await iterator.next()
    let waiting = Task { try await io.run { ran.withLock { $0 = true } } }
    try await Task.sleep(for: .milliseconds(20))
    waiting.cancel()
    release.signal()
    _ = try await blocker.value
    await #expect(throws: CancellationError.self) { try await waiting.value }
    #expect(!ran.withLock { $0 })
}

@Test func cancelledQueuedIOWaiterResumesBeforeBusyWorkCompletes() async throws {
    let io = BoundedIO(concurrency: 1)
    let (entered, signalEntered) = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let blocker = Task {
        try await io.run {
            signalEntered.yield()
            release.wait()
            return 1
        }
    }
    var iterator = entered.makeAsyncIterator()
    _ = await iterator.next()

    let waiting = Task {
        return try await io.run { 2 }
    }
    for _ in 0..<300 where await io.queuedOperationCount == 0 {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await io.queuedOperationCount == 1)

    waiting.cancel()
    let (completion, signalCompletion) = AsyncStream<Bool>.makeStream()
    let monitor = Task {
        let result = await waiting.result
        if case .failure(let error) = result {
            signalCompletion.yield(error is CancellationError)
        } else {
            signalCompletion.yield(false)
        }
    }
    let timeout = Task {
        try? await Task.sleep(for: .milliseconds(100))
        signalCompletion.yield(false)
    }
    var completionIterator = completion.makeAsyncIterator()
    let resumedBeforeRelease = await completionIterator.next() ?? false
    timeout.cancel()
    release.signal()
    #expect(try await blocker.value == 1)
    await #expect(throws: CancellationError.self) { try await waiting.value }
    _ = await monitor.value
    signalCompletion.finish()
    #expect(resumedBeforeRelease)
}

@Test func boundedIOCapsQueuedWorkAndReportsOverflow() async throws {
    let io = BoundedIO(concurrency: 1)
    let (entered, signalEntered) = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let blocker = Task {
        try await io.run {
            signalEntered.yield()
            release.wait()
        }
    }
    var iterator = entered.makeAsyncIterator()
    _ = await iterator.next()

    let waiting = (0..<32).map { _ in Task { try await io.run {} } }
    for _ in 0..<300 where await io.queuedOperationCount < waiting.count {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await io.queuedOperationCount == waiting.count)
    #expect(io.operationCount == 1)
    await #expect(throws: WorkspaceFailure.self) { try await io.run {} }

    for task in waiting { task.cancel() }
    for task in waiting {
        await #expect(throws: CancellationError.self) { try await task.value }
    }
    release.signal()
    try await blocker.value
    #expect(await io.queuedOperationCount == 0)
}

@Test func canonicallyEquivalentEditsPreserveExactBytes() async throws {
    let before = "const name = '\u{e9}';\n"
    let after = "const name = 'e\u{301}';\n"
    let folder = try TemporaryFolder()
    let url = folder.url.appendingPathComponent("unicode.ts")
    let store = DocumentStore(io: BoundedIO())
    try before.write(to: url, atomically: true, encoding: .utf8)
    let first = try await store.read(url)
    try after.write(to: url, atomically: true, encoding: .utf8)
    let second = try await store.read(url)
    #expect(second.version > first.version)
    #expect(Array(second.text.utf8) == Array(after.utf8))
    for budget in [1, 400_000] {
        let result = try await LineDiff(cellBudget: budget).compare(before: before, after: after)
        #expect(result.added == 1 && result.removed == 1)
        #expect(
            Array(result.lines.filter { $0.kind != .added }.map(\.text).joined().utf8) == Array(before.utf8))
        #expect(
            Array(result.lines.filter { $0.kind != .removed }.map(\.text).joined().utf8) == Array(after.utf8))
    }
}

@Test func sharedTextAdmissionRejectsLongHistoricalLines() throws {
    #expect(throws: WorkspaceFailure.self) {
        try TextLimits.decode(Data(String(repeating: "a", count: 20_001).utf8))
    }
    #expect(throws: WorkspaceFailure.self) {
        try TextLimits.validatePresentation(String(repeating: "😀", count: 10_001))
    }
    #expect(try TextLimits.decode(Data("hello\r\n".utf8)) == "hello\r\n")
}

@Test func streamedPresentationLimitsMatchJoinedOutput() {
    func outcome(_ operation: () throws -> Void) -> String {
        do {
            try operation()
            return "ok"
        } catch {
            return String(describing: error)
        }
    }
    let cases: [[String]] = [
        [], [""], ["before\r", "after\r\n", "👩‍💻 e\u{301}", "\u{2028}end"],
        [String(repeating: "😀", count: 10_000)],
        [String(repeating: "😀", count: 10_001)],
        Array(repeating: "", count: 60_000),
        [String(repeating: "a", count: 4 * 1_024 * 1_024 + 2)],
    ]
    for rows in cases {
        let joined = rows.map { $0.hasSuffix("\n") ? $0 : $0 + "\n" }.joined()
        let expected = outcome { try TextLimits.validatePresentation(joined) }
        let actual = outcome { try TextLimits.validatePresentationRows(rows) }
        #expect(actual == expected)
    }
}

@Test func streamedPresentationValidationHonorsCancellation() async {
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try TextLimits.validatePresentationRows(["line\n"])
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func sharedAdmissionCancelsWaitersAndReleasesCapacity() async throws {
    let budget = WorkAdmission(maximumJobs: 1, maximumBytes: 10)
    let heldPermit = try await budget.acquire(bytes: 8)
    let pending = Task { try await budget.acquire(bytes: 4) }
    try await Task.sleep(for: .milliseconds(20))
    pending.cancel()
    await #expect(throws: CancellationError.self) { try await pending.value }
    #expect(await budget.activeJobs == 1)
    #expect(await budget.admittedBytes == 8)
    await heldPermit.release()
    #expect(await budget.activeJobs == 0)
    let fullPermit = try await budget.acquire(bytes: 10)
    await fullPermit.release()
    await #expect(throws: WorkspaceFailure.self) { try await budget.acquire(bytes: 11) }
    await #expect(throws: WorkspaceFailure.self) { try await budget.acquire(bytes: -1) }
}

@Test func repeatedWorkPermitReleaseCannotReleaseAnotherReservation() async throws {
    let budget = WorkAdmission(maximumJobs: 1, maximumBytes: 10)
    let first = try await budget.acquire(bytes: 8)
    let pending = Task { try await budget.acquire(bytes: 2) }
    for _ in 0..<200 where await budget.queuedJobs != 1 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await budget.queuedJobs == 1)

    await first.release()
    let second = try await pending.value
    await first.release()
    #expect(await budget.activeJobs == 1)
    #expect(await budget.admittedBytes == 2)

    await second.release()
    #expect(await budget.activeJobs == 0)
    #expect(await budget.admittedBytes == 0)
}

@Test func abandonedWorkPermitReturnsItsReservation() async throws {
    let budget = WorkAdmission(maximumJobs: 1, maximumBytes: 10)
    var permit: WorkPermit? = try await budget.acquire(bytes: 6)
    #expect(permit != nil)
    #expect(await budget.activeJobs == 1)
    permit = nil
    for _ in 0..<200 where await budget.activeJobs != 0 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await budget.activeJobs == 0)
    #expect(await budget.admittedBytes == 0)
}

@Test func cancellingFirstBudgetWaiterAdmitsTheNextEligibleTask() async throws {
    let budget = WorkAdmission(maximumJobs: 2, maximumBytes: 10)
    let heldPermit = try await budget.acquire(bytes: 8)
    let blocked = Task { try await budget.acquire(bytes: 3) }
    for _ in 0..<200 where await budget.queuedJobs != 1 { try await Task.sleep(for: .milliseconds(2)) }
    #expect(await budget.queuedJobs == 1)
    for _ in 0..<2 {
        let bypass = Task { try await budget.acquire(bytes: 2) }
        for _ in 0..<200 where await budget.activeJobs != 2 { try await Task.sleep(for: .milliseconds(2)) }
        if await budget.activeJobs != 2 {
            Issue.record("Expected an eligible task to bypass the blocked head")
            bypass.cancel()
            blocked.cancel()
            await heldPermit.release()
            return
        }
        let bypassPermit = try await bypass.value
        await bypassPermit.release()
    }
    let following = Task { try await budget.acquire(bytes: 2) }
    for _ in 0..<200 where await budget.queuedJobs != 2 { try await Task.sleep(for: .milliseconds(2)) }
    #expect(await budget.queuedJobs == 2)
    blocked.cancel()
    await #expect(throws: CancellationError.self) { try await blocked.value }
    for _ in 0..<100 where await budget.activeJobs != 2 {
        try await Task.sleep(for: .milliseconds(2))
    }
    let admitted = await budget.activeJobs == 2
    #expect(admitted, "Removing a blocked waiter must drain the queue immediately")
    if admitted {
        let followingPermit = try await following.value
        await followingPermit.release()
    } else {
        following.cancel()
        _ = try? await following.value
    }
    await heldPermit.release()
    #expect(await budget.activeJobs == 0)
}

@Test func budgetAllowsLimitedBypassesWithoutStarvingLargeRequests() async throws {
    let budget = WorkAdmission(maximumJobs: 3, maximumBytes: 10)
    let heldPermit = try await budget.acquire(bytes: 8)
    let large = Task { try await budget.acquire(bytes: 4) }
    for _ in 0..<200 where await budget.queuedJobs != 1 { try await Task.sleep(for: .milliseconds(2)) }
    #expect(await budget.queuedJobs == 1)
    for _ in 0..<2 {
        let small = Task { try await budget.acquire(bytes: 2) }
        for _ in 0..<200 where await budget.activeJobs != 2 { try await Task.sleep(for: .milliseconds(2)) }
        let admitted = await budget.activeJobs == 2
        #expect(admitted, "Available capacity should admit a small task behind a blocked large task")
        if !admitted {
            small.cancel()
            large.cancel()
            await heldPermit.release()
            return
        }
        let smallPermit = try await small.value
        await smallPermit.release()
    }
    let following = Task { try await budget.acquire(bytes: 2) }
    for _ in 0..<200 where await budget.queuedJobs != 2 { try await Task.sleep(for: .milliseconds(2)) }
    #expect(await budget.queuedJobs == 2, "The bypass limit must reserve capacity for the large task")
    #expect(await budget.activeJobs == 1)
    await heldPermit.release()
    let largePermit = try await large.value
    let followingPermit = try await following.value
    #expect(await budget.activeJobs == 2)
    #expect(await budget.admittedBytes == 6)
    await largePermit.release()
    await followingPermit.release()
    #expect(await budget.queuedJobs == 0)
    #expect(await budget.admittedBytes == 0)
}

@Test func cancellingRunningDiffReleasesBudgetForNextComparison() async throws {
    let budget = WorkAdmission(maximumJobs: 1, maximumBytes: 64 * 1024 * 1024)
    let diff = LineDiff(cellBudget: 9_000_000, admission: budget)
    let common = String(repeating: "x", count: 200)
    let before = (0..<2_500).map { "\(common)old\($0)\n" }.joined()
    let after = (0..<2_500).map { "\(common)new\($0)\n" }.joined()
    let running = Task { try await diff.compare(before: before, after: after) }
    for _ in 0..<500 where await budget.activeJobs == 0 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await budget.activeJobs == 1)
    running.cancel()
    await #expect(throws: CancellationError.self) { try await running.value }
    #expect(await budget.activeJobs == 0)
    #expect(await budget.admittedBytes == 0)
    let next = try await diff.compare(before: "one\n", after: "two\n")
    #expect(next.added == 1 && next.removed == 1)
    #expect(await budget.activeJobs == 0)
}

@Test @MainActor func folderEventsRefreshNestedFilesAndHiddenWindowsCatchUp() async throws {
    let folder = try TemporaryFolder()
    let child = folder.url.appendingPathComponent("src")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    let hub = FileWatchHub()
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(), observer: hub)
    await model.open(folder.url)
    let file = child.appendingPathComponent("new.ts")
    try "new".write(to: file, atomically: true, encoding: .utf8)
    for _ in 0..<300 where !model.files.contains(where: { $0.path == "src/new.ts" }) {
        try await Task.sleep(for: .milliseconds(10))
    }
    let discoveredNewFile = model.files.contains { $0.path == "src/new.ts" }
    #expect(discoveredNewFile, "A nested file event should update the visible workspace listing")
    model.setVisible(false)
    try FileManager.default.moveItem(at: file, to: child.appendingPathComponent("renamed.ts"))
    try await Task.sleep(for: .milliseconds(700))
    model.setVisible(true)
    for _ in 0..<300 where !model.files.contains(where: { $0.path == "src/renamed.ts" }) {
        try await Task.sleep(for: .milliseconds(10))
    }
    let discoveredRenamedFile = model.files.contains { $0.path == "src/renamed.ts" }
    let removedOldName = !model.files.contains { $0.path == "src/new.ts" }
    #expect(discoveredRenamedFile, "A hidden window should catch up to a nested rename")
    #expect(removedOldName, "The pre-rename path should leave the workspace listing")
    model.close()
    #expect(hub.repositorySubscriptionCount == 0)
}

@Test func diffSyntaxCoordinatesFollowEachSourceSide() async throws {
    let before = "const a = 'é';\nconst b = 1;\n"
    let after = "const a = 'e\u{301}';\nconst b = 2;\n"
    let url = URL(fileURLWithPath: "/fixture.ts")
    let syntax = TreeSyntax()
    let oldSpans = await syntax.highlights(for: TextSnapshot(url: url, version: 1, text: before))
    let newSpans = await syntax.highlights(for: TextSnapshot(url: url, version: 2, text: after))
    let result = try await LineDiff().compare(before: before, after: after)
    let spans = DiffSyntaxProjection.spans(result: result, before: oldSpans, after: newSpans)
    let display = result.lines.map { $0.text.hasSuffix("\n") ? $0.text : $0.text + "\n" }.joined() as NSString
    #expect(spans.allSatisfy { NSMaxRange($0.range) <= display.length })
    let strings = spans.filter { $0.kind == .string }.map { Array(display.substring(with: $0.range).utf8) }
    #expect(strings.contains(Array("'é'".utf8)))
    #expect(strings.contains(Array("'e\u{301}'".utf8)))
}

@Test func syntaxHighlighterSupportsCommonSourceLanguages() async {
    let fixtures: [(String, String)] = [
        ("swift", "// Swift\nstruct Reader { let count = 42 }\n"),
        ("py", "# Python\ndef read():\n    return 42\n"),
        ("rs", "// Rust\nfn read() { let count: i32 = 42; }\n"),
        ("java", "// Java\nclass Reader { int count = 42; }\n"),
    ]
    for (index, fixture) in fixtures.enumerated() {
        let syntax = TreeSyntax()
        let snapshot = TextSnapshot(
            url: URL(fileURLWithPath: "/fixture/sample.\(fixture.0)"),
            version: UInt64(index + 1), text: fixture.1)
        let spans = await syntax.highlights(for: snapshot)
        #expect(spans.contains { $0.kind == .keyword }, "\(fixture.0) should highlight keywords")
        #expect(spans.contains { $0.kind == .number }, "\(fixture.0) should highlight numeric literals")
        #expect(spans.contains { $0.kind == .comment }, "\(fixture.0) should highlight comments")
    }
}

@Test func syntaxHighlighterColorsJSONData() async {
    let text = "// Config\n{\"name\": \"Loffo\", \"enabled\": true, \"count\": 42}"
    let syntax = TreeSyntax()
    let spans = await syntax.highlights(
        for: TextSnapshot(url: URL(fileURLWithPath: "/fixture/settings.jsonc"), version: 1, text: text))
    #expect(spans.contains { $0.kind == .property })
    #expect(spans.contains { $0.kind == .string })
    #expect(spans.contains { $0.kind == .constant })
    #expect(spans.contains { $0.kind == .number })
    #expect(spans.contains { $0.kind == .comment })
}

@Test func syntaxCaptureOrderIsStrictForEquivalentSpans() {
    let property = TreeSyntax.PendingSpan(startByte: 4, endByte: 10, kind: .property)
    let sameProperty = TreeSyntax.PendingSpan(startByte: 4, endByte: 10, kind: .property)
    let overlappingString = TreeSyntax.PendingSpan(startByte: 4, endByte: 10, kind: .string)
    let earlier = TreeSyntax.PendingSpan(startByte: 2, endByte: 5, kind: .string)

    #expect(!TreeSyntax.pendingSpanComesBefore(property, property))
    #expect(!TreeSyntax.pendingSpanComesBefore(property, sameProperty))
    #expect(!TreeSyntax.pendingSpanComesBefore(sameProperty, property))
    #expect(TreeSyntax.pendingSpanComesBefore(property, overlappingString))
    #expect(!TreeSyntax.pendingSpanComesBefore(overlappingString, property))
    #expect(TreeSyntax.pendingSpanComesBefore(earlier, property))
}

@Test func jsonPropertyCaptureWinsOverAnOverlappingStringCapture() async {
    let text = #"{"name": "Loffo", "enabled": true}"#
    let snapshot = TextSnapshot(
        url: URL(fileURLWithPath: "/fixture/settings.json"), version: 1, text: text)

    for _ in 0..<3 {
        let spans = await TreeSyntax().highlightsWithStatus(for: snapshot).spans
        let propertyRange = (text as NSString).range(of: #""name""#)
        #expect(spans.contains { $0.kind == .property && $0.range == propertyRange })
        #expect(!spans.contains { $0.kind == .string && $0.range == propertyRange })
        let sorted = spans.sorted {
            if $0.range.location != $1.range.location {
                return $0.range.location < $1.range.location
            }
            if $0.range.length != $1.range.length {
                return $0.range.length > $1.range.length
            }
            return $0.kind == .property && $1.kind != .property
        }
        #expect(
            zip(spans, sorted).allSatisfy { actual, expected in
                actual.range == expected.range && actual.kind == expected.kind
            })
    }
}

@Test func syntaxHighlighterColorsMarkdownStructure() async {
    let text = "# Heading\n\nRead [the guide](https://example.com).\n\n```swift\nlet count = 42\n```\n"
    let syntax = TreeSyntax()
    let spans = await syntax.highlights(
        for: TextSnapshot(url: URL(fileURLWithPath: "/fixture/README.md"), version: 1, text: text))
    #expect(spans.contains { $0.kind == .heading })
    #expect(spans.contains { $0.kind == .markup })
    #expect(spans.contains { $0.kind == .code })
}

@Test func markdownIncrementalTreesAreReusedAndReleasedOnLanguageChange() async {
    let url = URL(fileURLWithPath: "/fixture/README.md")
    let syntax = TreeSyntax()
    let first = "# First\n\nRead [the guide](https://example.com).\n"
    let second = "# Updated\n\nRead [the new guide](https://example.org).\n"
    let firstSpans = await syntax.highlights(
        for: TextSnapshot(url: url, version: 1, text: first))
    let secondSpans = await syntax.highlights(
        for: TextSnapshot(url: url, version: 2, text: second))
    let freshSpans = await TreeSyntax().highlights(
        for: TextSnapshot(url: url, version: 2, text: second))
    #expect(!firstSpans.isEmpty)
    #expect(secondSpans.map(\.kind).elementsEqual(freshSpans.map(\.kind)))
    #expect(secondSpans.map(\.range).elementsEqual(freshSpans.map(\.range)))

    let jsonSpans = await syntax.highlights(
        for: TextSnapshot(
            url: URL(fileURLWithPath: "/fixture/settings.json"), version: 3,
            text: "{\"enabled\": true}"))
    #expect(jsonSpans.contains { $0.kind == .property })
    #expect(jsonSpans.contains { $0.kind == .constant })
    #expect(await syntax.retainedQueryCount == 1)
    await syntax.discardCachedTree()
    #expect(await syntax.retainedQueryCount == 0)
}

@Test func typeScriptAndTSXKeepGrammarSpecificQueries() async {
    let syntax = TreeSyntax()
    let source = "const View = () => <Widget title=\"hello\" />"
    let typeScriptURL = URL(fileURLWithPath: "/fixture/View.ts")
    let tsxURL = URL(fileURLWithPath: "/fixture/View.tsx")
    _ = await syntax.highlights(
        for: TextSnapshot(url: typeScriptURL, version: 1, text: source))
    let actual = await syntax.highlights(
        for: TextSnapshot(url: tsxURL, version: 2, text: source))
    let expected = await TreeSyntax().highlights(
        for: TextSnapshot(url: tsxURL, version: 2, text: source))
    #expect(actual.map(\.kind).elementsEqual(expected.map(\.kind)))
    #expect(actual.map(\.range).elementsEqual(expected.map(\.range)))
    #expect(await syntax.retainedQueryCount == 1)
}

@Test func vscodeThemeImportsCommonTextMateScopes() throws {
    let json =
        ##"{"settings":{"foreground":"#222222"},"tokenColors":[{"scope":["keyword.control","storage.type"],"settings":{"foreground":"#aa11bb"}},{"scope":"string.quoted","settings":{"foreground":"#22bb44"}},{"scope":"comment.line","settings":{"foreground":"#999999"}},{"scope":"constant.numeric","settings":{"foreground":"#123456"}},{"scope":"entity.name.type","settings":{"foreground":"#abcdef"}}]}"##
    let theme = try EditorSyntaxTheme(importing: Data(json.utf8))
    #expect(theme.hexColor(for: .keyword) == "#aa11bb")
    #expect(
        theme.hexColor(for: .string) == EditorSyntaxTheme(colors: [.string: "#22bb44"]).hexColor(for: .string)
    )
    #expect(
        theme.hexColor(for: .comment)
            == EditorSyntaxTheme(colors: [.comment: "#999999"]).hexColor(for: .comment))
    #expect(theme.hexColor(for: .number) == "#123456")
    #expect(theme.hexColor(for: .type) == EditorSyntaxTheme(colors: [.type: "#abcdef"]).hexColor(for: .type))
    #expect(theme.hexForeground == "#222222")
}

@Test func vscodeThemeImportsCallAndConstructorColors() throws {
    let json =
        ##"{"tokenColors":[{"scope":"entity.name.function","settings":{"foreground":"#112233"}},{"scope":"entity.name.type","settings":{"foreground":"#445566"}}]}"##
    let theme = try EditorSyntaxTheme(importing: Data(json.utf8))
    #expect(theme.hexColor(for: .functionCall) == "#112233")
    #expect(theme.hexColor(for: .constructor) == "#445566")
}

@Test func vscodeThemeImportsParameterColor() throws {
    let json = ##"{"tokenColors":[{"scope":"variable.parameter","settings":{"foreground":"#1234ab"}}]}"##
    let theme = try EditorSyntaxTheme(importing: Data(json.utf8))
    #expect(theme.hexColor(for: .parameter) == "#1234ab")
    #expect(theme.hexForeground == "000950")
    #expect(EditorSyntaxTheme.standard.hexColor(for: .type) == "000950")
}

@Test func zedThemeImportsSyntaxPalette() throws {
    let json =
        ##"{"name":"Imported","themes":[{"name":"Imported Light","appearance":"light","style":{"foreground":"#202124","syntax":{"keyword":{"color":"#a020f0"},"property":{"color":"#075985"},"constant":{"color":"#b45309"},"heading":{"color":"#111827"}}}}]}"##
    let theme = try EditorSyntaxTheme(importing: Data(json.utf8))
    #expect(theme.hexForeground == "#202124")
    #expect(theme.hexColor(for: .keyword) == "#a020f0")
    #expect(theme.hexColor(for: .property) == "#075985")
    #expect(theme.hexColor(for: .constant) == "#B35208")
    #expect(theme.hexColor(for: .heading) == "#111827")
}

@Test func foldedDiffCopyExcludesVirtualHeaders() async throws {
    let before = (0..<30).map { "line \($0)\n" }.joined()
    let after = before.replacingOccurrences(of: "line 15\n", with: "changed 15\n")
    let result = try await LineDiff().compare(before: before, after: after)
    let projection = UnifiedProjection(result: result)
    #expect(projection.rows.contains { $0.heading != nil })
    #expect(projection.rows.count < result.lines.count)
    let copy = UnifiedProjection.copy(
        range: NSRange(location: 0, length: projection.text.utf16.count), rows: projection.rows)
    #expect(!copy.hasPrefix("\n"))
    #expect(!copy.contains("@@"))
    #expect(copy.contains("line 15\nchanged 15\n"))
    let expanded = UnifiedProjection(result: result, expanded: true)
    #expect(!expanded.rows.contains { $0.heading != nil })
    #expect(expanded.rows.count == result.lines.count)
    #expect(expanded.hunkStarts.count == 1)
    #expect(
        expanded.rows[expanded.hunkStarts[0]].line?.kind == .removed
            || expanded.rows[expanded.hunkStarts[0]].line?.kind == .context)

    let separatedBefore = (0..<80).map { "line \($0)\n" }.joined()
    let separatedAfter =
        separatedBefore
        .replacingOccurrences(of: "line 10\n", with: "changed 10\n")
        .replacingOccurrences(of: "line 60\n", with: "changed 60\n")
    let separated = try await LineDiff().compare(before: separatedBefore, after: separatedAfter)
    #expect(UnifiedProjection(result: separated).hunkStarts.count == 2)
    #expect(UnifiedProjection(result: separated, expanded: true).hunkStarts.count == 2)
}

@Test func unifiedHunkNavigationIncludesChangesAtTheStartOfTheFile() async throws {
    let before = (1...16).map { "line \($0)\n" }.joined()
    let after =
        before
        .replacingOccurrences(of: "line 1\n", with: "first change\n")
        .replacingOccurrences(of: "line 16\n", with: "last change\n")
    let result = try await LineDiff().compare(before: before, after: after)
    let folded = UnifiedProjection(result: result)
    let expanded = UnifiedProjection(result: result, expanded: true)

    #expect(folded.hunkStarts.count == 2)
    #expect(expanded.hunkStarts == [0, 13])
    #expect(SideBySideProjection(result: result).hunkStarts.count == expanded.hunkStarts.count)
    let changedLines = result.lines.filter { $0.kind != .context }
    #expect(UnifiedProjection(result: result, context: .min).rows.compactMap(\.line) == changedLines)
    let allContext = UnifiedProjection(result: result, context: .max)
    #expect(allContext.hunkStarts == [0])
    #expect(allContext.rows.compactMap(\.line) == result.lines)
}

@Test func manyHunkProjectionPreservesNavigationAndCopy() throws {
    var lines: [DiffLine] = []
    for number in 1...20_000 {
        if number % 20 == 10 {
            lines.append(DiffLine(text: "旧 \(number)\n", kind: .removed, oldNumber: number, newNumber: nil))
            lines.append(DiffLine(text: "新 \(number)\n", kind: .added, oldNumber: nil, newNumber: number))
        } else {
            lines.append(
                DiffLine(text: "line \(number)\n", kind: .context, oldNumber: number, newNumber: number))
        }
    }
    let result = DiffResult(lines: lines, isCoarse: false)
    let folded = UnifiedProjection(result: result)
    let expanded = UnifiedProjection(result: result, expanded: true)
    #expect(folded.text == folded.rows.map(\.text).joined())
    #expect(expanded.text == expanded.rows.map(\.text).joined())
    #expect(result.added == 1_000)
    #expect(result.removed == 1_000)
    #expect(folded.hunkStarts.count == 1_000)
    #expect(expanded.hunkStarts.count == 1_000)
    #expect(folded.hunkStarts.allSatisfy { folded.rows[$0].heading != nil })
    #expect(expanded.rows.compactMap(\.line) == lines)
    let copied = UnifiedProjection.copy(
        range: NSRange(location: 0, length: expanded.text.utf16.count), rows: expanded.rows)
    #expect(copied == result.text)
    let foldedCopy = UnifiedProjection.copy(
        range: NSRange(location: 0, length: folded.text.utf16.count), rows: folded.rows)
    #expect(!foldedCopy.contains("@@"))
    #expect(foldedCopy.contains("旧 19990\n新 19990\n"))
}

@Test func cancelledDiffProjectionsDoNotProducePartialResults() async {
    let result = DiffResult(
        lines: [DiffLine(text: "old\n", kind: .removed, oldNumber: 1, newNumber: nil)], isCoarse: false)
    let unified = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try UnifiedProjection.cancellable(result: result)
    }
    await #expect(throws: CancellationError.self) { try await unified.value }
    let syntax = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try DiffSyntaxProjection.cancellableSpans(result: result, before: [], after: [])
    }
    await #expect(throws: CancellationError.self) { try await syntax.value }
}

@Test func syntaxPoolPreservesConcurrentResultsAndReleasesTrees() async {
    let admission = WorkAdmission(maximumJobs: 2)
    let pool = SyntaxPool(admission: admission)
    let snapshots = (0..<5).map { index in
        TextSnapshot(
            url: URL(fileURLWithPath: "/project-\(index)/file.ts"), version: 1,
            text: "export const value\(index): string = \"hello\";\n")
    }
    await withTaskGroup(of: Bool.self) { group in
        for snapshot in snapshots {
            group.addTask {
                let actual = await pool.highlightsWithStatus(for: snapshot)
                let expected = await TreeSyntax().highlightsWithStatus(for: snapshot)
                return !actual.isLimited
                    && actual.spans.map(\.range) == expected.spans.map(\.range)
                    && actual.spans.map(\.kind) == expected.spans.map(\.kind)
            }
        }
        for await matches in group { #expect(matches) }
    }
    #if DEBUG
        #expect(await pool.diagnosticCachedTreeCount <= 2)
        #expect(await pool.diagnosticCachedTreeCount > 0)
    #endif
    await pool.discardCachedTrees()
    #if DEBUG
        #expect(await pool.diagnosticCachedTreeCount == 0)
    #endif
    #expect(await admission.activeJobs == 0)
    #expect(await admission.admittedBytes == 0)
}

@Test func syntaxPoolSharesOneSnapshotProjectionAcrossConcurrentWindows() async {
    let pool = SyntaxPool(admission: WorkAdmission(maximumJobs: 2))
    let snapshot = TextSnapshot(
        url: URL(fileURLWithPath: "/shared/Feature.tsx"), version: 1,
        text: "export function App() { return <main>hello</main>; }\n")
    await withTaskGroup(of: SyntaxHighlights.self) { group in
        for _ in 0..<5 {
            group.addTask { await pool.highlightsWithStatus(for: snapshot) }
        }
        var first: SyntaxHighlights?
        for await result in group {
            #expect(!result.isLimited)
            if let first {
                #expect(result.spans.map(\.range) == first.spans.map(\.range))
                #expect(result.spans.map(\.kind) == first.spans.map(\.kind))
            } else {
                first = result
            }
        }
    }
    #expect(await pool.diagnosticHighlightBuildCount == 1)
    #expect(await pool.diagnosticCachedHighlightEntries == 1)
    #expect(await pool.diagnosticCachedHighlightBytes <= 8 * 1024 * 1024)
    await pool.discardCachedTrees()
    #expect(await pool.diagnosticHighlightBuildCount == 1)
    #expect(await pool.diagnosticCachedHighlightEntries == 0)
    #expect(await pool.diagnosticCachedHighlightBytes == 0)
}

@Test func verifiedReadsTrackParentOfCombiningMarkFilename() throws {
    let folder = try TemporaryFolder()
    let parent = folder.url.appendingPathComponent("src")
    let moved = folder.url.appendingPathComponent("moved")
    let filename = "\u{301}notes.txt"
    let path = "src/" + filename
    let text = Data("tracked file".utf8)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    try text.write(to: parent.appendingPathComponent(filename))
    let lease = try VerifiedFileReadLease.open(in: folder.url, path: path, expectedRootIdentity: nil)
    defer { lease.close() }
    #expect(try lease.read(offset: 0, length: 32) == text)
    #expect(try StableFileReader.read(in: folder.url, path: path, limit: 32) == text)
    #expect(throws: WorkspaceFailure.self) {
        try StableFileReader.read(in: folder.url, path: path, limit: 32) {
            try FileManager.default.moveItem(at: parent, to: moved)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
            try text.write(to: parent.appendingPathComponent(filename))
        }
    }
    #expect(throws: WorkspaceFailure.self) { try lease.read(offset: 0, length: 32) }
}
