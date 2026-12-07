import Foundation
import LoffoDocument
import LoffoDomain
import LoffoProcessing
import Testing

@Test func markdownPreviewProjectsStructuredBlocksAndRichText() async throws {
    let preview = try await MarkdownPreviewParser().parse(
        """
        # Hello ***世界***

        Code `a  b`, ~~old~~ &amp; text.\u{20}\u{20}
        Next.

        > Quote
        >
        > 3. Nested
        >    - [x] Done

        ```swift
        let value = "中文"
          print(value)
        ```

        ---
        """)
    let heading = MarkdownBlock.heading(
        level: 1, content: [.init(text: "Hello "), .init(text: "世界", styles: [.emphasis, .strong])])
    let nested = MarkdownBlock.list(
        ordered: false,
        items: [.init(ordinal: nil, blocks: [.paragraph([.init(text: "Done")])], taskChecked: true)])
    let ordered = MarkdownBlock.list(
        ordered: true,
        items: [.init(ordinal: 3, blocks: [.paragraph([.init(text: "Nested")]), nested])])
    #expect(preview.blocks.count == 5)
    #expect(preview.blocks.first == heading)
    #expect(preview.blocks.dropFirst(2).first == .quote([.paragraph([.init(text: "Quote")]), ordered]))
    #expect(
        preview.blocks.dropFirst(3).first
            == .codeBlock(
                language: "swift", text: "let value = \"中文\"\n  print(value)\n"))
    #expect(preview.blocks.last == .thematicBreak)
    #expect(
        preview.rows.map(\.nesting) == [[], [], [.quote], [.quote, .list], [.quote, .list, .list], [], []])
    #expect(preview.rows.map(\.marker) == [nil, nil, nil, .number(3), .task(checked: true), nil, nil])

    guard case .paragraph(let runs) = preview.blocks.dropFirst().first else {
        Issue.record("Expected a paragraph following the heading")
        return
    }
    #expect(runs.map(\.text).joined() == "Code a  b, old & text.\nNext.")
    #expect(runs.contains(.init(text: "a  b", styles: .code)))
    #expect(runs.contains(.init(text: "old", styles: .strikethrough)))
}

@Test func markdownPreviewKeepsLinksControlledAndTreatsHTMLAsText() async throws {
    let preview = try await MarkdownPreviewParser().parse(
        """
        [site][reference] [local](guide.md) [file](file:///tmp/sample) [other](mailto:test@example.invalid)
        [custom](custom:target) [credentials](https://user@example.invalid/path)
        ![Alternative text](https://example.invalid/image.png) <b>raw</b>

        [reference]: https://example.invalid/docs

        <div>HTML block</div>
        """)

    guard case .paragraph(let runs) = preview.blocks.first,
        case .paragraph(let html) = preview.blocks.last
    else {
        Issue.record("Expected native plain text blocks")
        return
    }
    let safe = runs.first { $0.text == "site" }
    #expect(safe?.destination?.absoluteString == "https://example.invalid/docs")
    #expect(safe?.styles.contains(.link) == true)
    #expect(runs.compactMap(\.destination).count == 1)
    let text = runs.map(\.text).joined()
    for label in ["local", "file", "other", "custom", "credentials", "<b>raw</b>"] {
        #expect(text.contains(label))
    }
    #expect(runs.contains(.init(text: "Alternative text", styles: .imageAlternative)))
    #expect(!text.contains("image.png"))
    #expect(html.map(\.text).joined().contains("<div>HTML block</div>"))
    #expect(html.allSatisfy { $0.styles.isEmpty && $0.destination == nil })
}

@Test func markdownPreviewProjectsTableColumnsAndEmptyCells() async throws {
    let preview = try await MarkdownPreviewParser().parse(
        """
        | A | B | C |
        | :-- | :-: | --: |
        | **x** | | `y` |
        | | right | |
        """)
    let header = [[MarkdownInline(text: "A")], [.init(text: "B")], [.init(text: "C")]]
    let rows = [
        [[MarkdownInline(text: "x", styles: .strong)], [], [.init(text: "y", styles: .code)]],
        [[], [MarkdownInline(text: "right")], []],
    ]
    let expected = MarkdownTable(alignments: [.leading, .center, .trailing], header: header, rows: rows)
    #expect(preview.blocks == [.table(expected)])
}

@Test func markdownPreviewSeparatesAdjacentBlocksAndTreatsEmptySourceAsEmpty() async throws {
    let parser = MarkdownPreviewParser()
    #expect(try await parser.parse("").blocks.isEmpty)
    let preview = try await parser.parse("## First\n\n## Second\n\nOne\n\nTwo\n")
    #expect(
        preview.blocks == [
            .heading(level: 2, content: [.init(text: "First")]),
            .heading(level: 2, content: [.init(text: "Second")]),
            .paragraph([.init(text: "One")]),
            .paragraph([.init(text: "Two")]),
        ])
}

@Test func markdownPreviewLimitsSourceBytesAndOutputStructure() async throws {
    let parser = MarkdownPreviewParser()
    let tooManyBytes = String(repeating: "界", count: MarkdownPreviewLimits.maximumSourceBytes / 3 + 1)
    await #expect(throws: MarkdownPreviewError.sourceTooLarge) { try await parser.parse(tooManyBytes) }
    let tooManyRuns = String(repeating: "*x* ", count: MarkdownPreviewLimits.maximumItems)
    await #expect(throws: MarkdownPreviewError.structureTooComplex) { try await parser.parse(tooManyRuns) }
    let tooDeep = String(repeating: "> ", count: MarkdownPreviewLimits.maximumDepth + 1) + "nested"
    await #expect(throws: MarkdownPreviewError.structureTooComplex) { try await parser.parse(tooDeep) }
    let tooBig = String(repeating: "x", count: MarkdownPreviewLimits.maximumBlockBytes + 1)
    await #expect(throws: MarkdownPreviewError.structureTooComplex) { try await parser.parse(tooBig) }
    await #expect(throws: MarkdownPreviewError.structureTooComplex) {
        try await parser.parse("```\n\(tooBig)\n```")
    }
    let table =
        "| A | B |\n| --- | --- |\n"
        + String(repeating: "| x | |\n", count: MarkdownPreviewLimits.maximumTableCells / 2)
    await #expect(throws: MarkdownPreviewError.structureTooComplex) { try await parser.parse(table) }
}

@Test func markdownPreviewFlattensLargeListsAndKeepsContinuationRowsAligned() async throws {
    let source = "- First\n\n  Continuation\n\n" + (1..<6_000).map { "- Item \($0)\n" }.joined()
    let preview = try await MarkdownPreviewParser().parse(source)
    #expect(preview.blocks.count == 1)
    #expect(preview.rows.count == 6_001)
    #expect(
        preview.rows.first
            == .init(
                block: .paragraph([.init(text: "First")]), nesting: [.list], marker: .bullet,
                containerIDs: [1]))
    let continuation = preview.rows.dropFirst().first
    #expect(
        continuation
            == .init(block: .paragraph([.init(text: "Continuation")]), nesting: [.list], containerIDs: [1]))
    #expect(
        preview.rows.last
            == .init(
                block: .paragraph([.init(text: "Item 5999")]), nesting: [.list], marker: .bullet,
                containerIDs: [1]))
}

@Test func markdownPreviewCancelsQueuedWorkAndReleasesAdmission() async throws {
    let admission = WorkAdmission(maximumJobs: 1)
    let parser = MarkdownPreviewParser(admission: admission)
    let admissionPermit = try await admission.acquire(bytes: 1)
    let pending = Task { try await parser.parse("# Pending") }
    for _ in 0..<100 where await admission.queuedJobs == 0 {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await admission.queuedJobs == 1)
    pending.cancel()
    await #expect(throws: CancellationError.self) { try await pending.value }
    #expect(await admission.queuedJobs == 0)
    await admissionPermit.release()
    let completed = try await parser.parse("# Completed")
    #expect(completed.blocks == [.heading(level: 1, content: [.init(text: "Completed")])])
    #expect(await admission.activeJobs == 0)
    #expect(await admission.admittedBytes == 0)
}

@Test func markdownPreviewRecognizesSupportedFileExtensions() {
    for path in ["README.md", "docs/overview.MARKDOWN", "guide.MdOwn", "notes.mkd"] {
        #expect(MarkdownPreview.supports(path: path))
    }
    for path in ["README", "docs/README.md/image.png", "notes.txt", "Markdown.swift"] {
        #expect(!MarkdownPreview.supports(path: path))
    }
}

@Test func markdownPreviewRecognizesOnlyLiteralTaskAndCalloutMarkers() async throws {
    let preview = try await MarkdownPreviewParser().parse(
        #"""
        - [x] **Done**
        - [ ] Pending
        - \[x] Literal
        - &#91;x] Entity
        - `[x]` Code

        > [!NOTE]
        > Hello **world**

        > \[!NOTE]
        > Literal

        > [!TIP] Not a standalone marker

        ```md
        - [x] Code block
        > [!WARNING]
        ```
        """#)
    #expect(
        preview.rows.prefix(5).map(\.marker) == [
            .task(checked: true), .task(checked: false), .bullet, .bullet, .bullet,
        ])
    #expect(
        preview.rows.filter {
            if case .calloutTitle = $0.block { return true }
            return false
        }.count == 1)
    #expect(
        preview.blocks.contains {
            if case .callout(.note, _) = $0 { return true }
            return false
        })
    #expect(
        preview.rows.contains { row in
            if case .paragraph(let runs) = row.block {
                return runs.contains(.init(text: "world", styles: .strong))
            }
            return false
        })
    #expect(preview.blocks.last == .codeBlock(language: "md", text: "- [x] Code block\n> [!WARNING]\n"))
}

@Test func markdownPreviewKeepsAdjacentContainerIdentityAndOrderedTasks() async throws {
    let preview = try await MarkdownPreviewParser().parse(
        """
        7. [x] Completed
        8. [ ] Pending

        > [!NOTE]
        > First

        <!-- separator -->

        > [!NOTE]
        > Second
        >
        > - Nested content
        """)
    #expect(preview.rows[0].marker == .task(checked: true))
    #expect(preview.rows[1].marker == .task(checked: false))
    let notes = preview.rows.filter { $0.nesting.contains(.callout(.note)) }
    #expect(notes.count == 5)
    #expect(notes[0].containerIDs == notes[1].containerIDs)
    #expect(notes[0].containerIDs != notes[2].containerIDs)
    #expect(notes[2].containerIDs == notes[3].containerIDs)
    #expect(notes[4].containerIDs.first == notes[2].containerIDs.first)
}

@Test func markdownPreviewTaskMarkersAcceptTabsButDoNotConsumeLiteralBrackets() async throws {
    let preview = try await MarkdownPreviewParser().parse("- [x]\tChecked\n- [ ]\tPending\n- [x]Literal\n")
    #expect(preview.rows.map(\.marker) == [.task(checked: true), .task(checked: false), .bullet])
}
