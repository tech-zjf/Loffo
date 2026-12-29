import AppKit
import Foundation
import LoffoDiff
import LoffoDocument
import LoffoDomain
import LoffoProcessing
import LoffoSyntax
import Testing

@testable import LoffoDomain
@testable import LoffoEditorUI
@testable import LoffoFeatures
@testable import LoffoInfrastructure

@Test func sha256HasherMatchesNISTVectorsAcrossSingleAndMultiBlockPayloads() {
    #expect(
        SHA256Hasher.hex(of: "")
            == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    #expect(
        SHA256Hasher.hex(of: "abc")
            == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(
        SHA256Hasher.hex(
            of: "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
            == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
}

@Test func codeNavigationResolvesCollapsedUnifiedAndSideBySideTargetsAccurately() async throws {
    var beforeLines = (1...20).map { "let line\($0) = \($0)" }
    var afterLines = beforeLines
    beforeLines[14] = "let legacyValue = 15"
    afterLines[14] = "let updatedValue = 150\nlet insertedLine = 151"

    let beforeText = beforeLines.joined(separator: "\n") + "\n"
    let afterText = afterLines.joined(separator: "\n") + "\n"

    let diff = try await LineDiff().compare(before: beforeText, after: afterText)
    let unified = try UnifiedProjection.cancellable(result: diff, expanded: false)
    let collapsed = CodePresentation(result: diff, unified: unified)
    let projection = try SideBySideProjection.cancellable(result: diff)
    let withSplit = collapsed.withSideBySide(projection)

    // In collapsed diff, display row count is much smaller than source line 21,
    // yet maximumSourceLine reflects the true logical line bound for Go to Line (⌘G).
    #expect((withSplit.rows?.count ?? 99) < 15)
    #expect(withSplit.maximumSourceLine == 21)

    // Source line 15 on After (`updatedValue`) resolves to its exact collapsed unified row and split row.
    let navAfter = CodeNavigation.sourceLine(15, preferBefore: false)
    let unifiedAfterRow = navAfter.resolvedDisplayRow(in: withSplit)
    let collapsedRows = try #require(withSplit.rows)
    #expect(collapsedRows[unifiedAfterRow].line?.newNumber == 15)

    let splitAfterRow = try #require(navAfter.resolvedSideBySideRow(in: projection))
    #expect(projection.rows[splitAfterRow].after?.newNumber == 15)

    // Source line 15 on Before (`legacyValue`, removed) resolves to the removed row when preferBefore is true.
    let navBefore = CodeNavigation.sourceLine(15, preferBefore: true)
    let unifiedBeforeRow = navBefore.resolvedDisplayRow(in: withSplit)
    #expect(collapsedRows[unifiedBeforeRow].line?.oldNumber == 15)
    #expect(collapsedRows[unifiedBeforeRow].line?.kind == DiffKind.removed)

    let splitBeforeRow = try #require(navBefore.resolvedSideBySideRow(in: projection))
    #expect(projection.rows[splitBeforeRow].before?.oldNumber == 15)

    // Hunk navigation resolves to the projection's own hunkStarts rather than unified row indices.
    let hunkNav = CodeNavigation.hunk(index: 0, unifiedRow: withSplit.hunkStarts[0])
    let resolvedHunkSplit = try #require(hunkNav.resolvedSideBySideRow(in: projection))
    #expect(resolvedHunkSplit == projection.hunkStarts[0])
}

@Test @MainActor func sideBySideFindSearchesBeforeAndAfterWithIsolatedUTF16Ranges() async throws {
    let before = """
        // Header prefix with short text
        let legacyOnlyDeletedToken = 1
        let sharedContextAnchor = true
        """
    let after = """
        // Header prefix with significantly longer text to shift UTF-16 offsets 🚀👩🏽‍💻
        let replacementModernToken = 2
        let sharedContextAnchor = true
        """
    let diff = try await LineDiff().compare(before: before, after: after)
    let unified = try UnifiedProjection.cancellable(result: diff, expanded: false)
    let projection = try SideBySideProjection.cancellable(result: diff)
    let presentation = CodePresentation(result: diff, unified: unified).withSideBySide(projection)
    let admission = WorkAdmission()

    // 1. Deleted token on Before must be found and highlighted ONLY on the Before column.
    let find = DocumentFindSession()
    find.open(seeding: "legacyOnlyDeletedToken")
    find.updateSearch(presentation: presentation, admission: admission, sideBySideActive: true)
    for _ in 0..<100 where find.totalNavigableCount == 0 {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(find.totalNavigableCount == 1)
    let deletedHighlights = try #require(find.highlights)
    let deletedBefore = try #require(deletedHighlights.before)
    #expect(deletedBefore.matches.count == 1)
    #expect(deletedBefore.activeIndex == 0)
    #expect(deletedHighlights.after?.matches.isEmpty != false)
    let beforeMatched = (projection.before.text as NSString).substring(
        with: deletedBefore.matches[0])
    #expect(beforeMatched == "legacyOnlyDeletedToken")

    // 2. Shared context token with shifted UTF-16 offsets highlights accurately on BOTH sides
    // while deduplicating navigable stops to 1 row.
    find.query = "sharedContextAnchor"
    find.updateSearch(presentation: presentation, admission: admission, sideBySideActive: true)
    for _ in 0..<100 where find.afterMatches.isEmpty {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(find.totalNavigableCount == 1)
    let sharedHighlights = try #require(find.highlights)
    let sharedBefore = try #require(sharedHighlights.before)
    let sharedAfter = try #require(sharedHighlights.after)
    #expect(sharedBefore.matches.count == 1)
    #expect(sharedAfter.matches.count == 1)
    #expect(sharedBefore.matches[0] != sharedAfter.matches[0])
    #expect(
        (projection.before.text as NSString).substring(with: sharedBefore.matches[0])
            == "sharedContextAnchor")
    #expect(
        (projection.after.text as NSString).substring(with: sharedAfter.matches[0])
            == "sharedContextAnchor")
}

@Test @MainActor
func workingTreeCheckpointIsolatesSecondTurnEditsWithoutRepoWritesAndReleasesLedger() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    try "let round1 = 0\n".write(
        to: root.appendingPathComponent("RoundOneOnly.swift"), atomically: true, encoding: .utf8)
    try "let step = 0\n".write(
        to: root.appendingPathComponent("Iterated.swift"), atomically: true, encoding: .utf8)
    try "let clean = true\n".write(
        to: root.appendingPathComponent("CleanThenEdited.swift"), atomically: true, encoding: .utf8)
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-m", "Baseline"])

    // Simulate AI Agent Turn 1 (uncommitted)
    try "let round1 = 1\n".write(
        to: root.appendingPathComponent("RoundOneOnly.swift"), atomically: true, encoding: .utf8)
    try "let step = 1\n".write(
        to: root.appendingPathComponent("Iterated.swift"), atomically: true, encoding: .utf8)
    try "let helper = 1\n".write(
        to: root.appendingPathComponent("TurnOneHelper.swift"), atomically: true, encoding: .utf8)

    let ledger = RetainedByteLedger()
    let workspace = LocalWorkspace(gitExecutable: fixture.git, retainedBytes: ledger)
    let opened = try await workspace.openRoot(at: root)
    let turn1Listing = try await workspace.changes(in: opened.url)
    #expect(turn1Listing.files.count == 3)

    let session = WorkingTreeCheckpointSession(workspace: workspace, retainedBytes: ledger)
    var activated = false
    session.pin(
        in: opened,
        gitChanges: turn1Listing,
        validateCurrent: { true },
        onActivated: { activated = true })
    for _ in 0..<100 where !activated {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(session.checkpoint?.capturedPaths.count == 3)
    #expect(await ledger.estimatedBytes(in: .checkpoint) > 0)

    // Immediately after pinning Turn 1, incremental diff against Turn 1 is empty.
    let immediate = try await session.projectIncrementalChanges(
        from: turn1Listing, in: opened)
    #expect(immediate.files.isEmpty)

    // Simulate AI Agent Turn 2: modifies Iterated.swift again and touches CleanThenEdited.swift,
    // leaving RoundOneOnly.swift and TurnOneHelper.swift untouched.
    try "let step = 2\n".write(
        to: root.appendingPathComponent("Iterated.swift"), atomically: true, encoding: .utf8)
    try "let clean = false\n".write(
        to: root.appendingPathComponent("CleanThenEdited.swift"), atomically: true, encoding: .utf8)

    let turn2WorkingListing = try await workspace.changes(in: opened.url)
    #expect(turn2WorkingListing.files.count == 4)

    let incremental = try await session.projectIncrementalChanges(
        from: turn2WorkingListing, in: opened)
    #expect(incremental.files.map(\.path) == ["CleanThenEdited.swift", "Iterated.swift"])

    // Baseline for Iterated.swift is Turn 1's snapshot (`let step = 1`), not HEAD (`let step = 0`)!
    let iteratedInput = try await session.baseline(
        for: "Iterated.swift", workingText: "let step = 2\n", in: opened.url)
    #expect(iteratedInput.before == "let step = 1\n")

    // Baseline for CleanThenEdited.swift falls back to checkpoint.headRevision (`let clean = true`).
    let cleanInput = try await session.baseline(
        for: "CleanThenEdited.swift", workingText: "let clean = false\n", in: opened.url)
    #expect(cleanInput.before == "let clean = true\n")

    // Clearing releases all checkpoint bytes and leaves zero extra artifacts in the repository.
    session.clear()
    for _ in 0..<50 where await ledger.estimatedBytes(in: .checkpoint) != 0 {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await ledger.estimatedBytes(in: .checkpoint) == 0)
    let repoEntries = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
    #expect(
        repoEntries == [
            ".git", "CleanThenEdited.swift", "Iterated.swift", "RoundOneOnly.swift",
            "TurnOneHelper.swift",
        ])
}

@Test func mermaidParserAndLayoutsSupportFlowchartCyclesStateAndSequenceDiagrams() {
    let flowchartSource = """
        graph TD
            subgraph Pipeline["Syntax Engine"]
                A["Read Snapshot (UTF-8)"] --> B{Valid UTF-8?}
                B -->|Yes| C(["Tree-sitter Parse"])
                C --> D["Viewport UTF-16 Spans"]
                D -.->|Edit event| A
            end
            B -->|No| E["Explicit Error State"]
        """
    let parsedFlow = MermaidDiagramParser.parse(flowchartSource)
    guard case .flowchart(let flow) = parsedFlow else {
        Issue.record("Expected flowchart diagram, got \(String(describing: parsedFlow))")
        return
    }
    #expect(flow.nodes.count == 5)
    #expect(flow.edges.count == 5)
    #expect(flow.subgraphs.first?.title == "Syntax Engine")
    #expect(flow.nodes.first(where: { $0.id == "B" })?.shape == .diamond)
    #expect(flow.nodes.first(where: { $0.id == "C" })?.shape == .stadium)

    let flowLayout = MermaidFlowLayout.compute(flow)
    #expect(flowLayout.nodes.count == 5)
    #expect(flowLayout.canvasSize.width > 100 && flowLayout.canvasSize.height > 100)
    for node in flowLayout.nodes {
        #expect(!node.frame.minX.isNaN && !node.frame.minY.isNaN)
    }

    let stateSource = """
        stateDiagram-v2
            [*] --> Idle
            Idle --> Scanning : FSEvents
            Scanning --> Idle : Completed
        """
    guard case .flowchart(let stateFlow) = MermaidDiagramParser.parse(stateSource) else {
        Issue.record("Expected state diagram to lower into flowchart")
        return
    }
    #expect(stateFlow.edges.count == 3)

    let sequenceSource = """
        sequenceDiagram
            participant UI as WorkspaceView
            participant WS as LocalWorkspace
            UI->>WS: openRoot(url)
            Note over WS: Bounded WorkAdmission
            loop Watch Events
                WS-->>UI: FileListing
            end
        """
    guard case .sequence(let seq) = MermaidDiagramParser.parse(sequenceSource) else {
        Issue.record("Expected sequence diagram")
        return
    }
    #expect(seq.participants.map(\.label) == ["WorkspaceView", "LocalWorkspace"])
    let seqLayout = MermaidSequenceLayout.compute(seq)
    #expect(seqLayout.columns.count == 2)
    #expect(seqLayout.messages.count == 2)
    #expect(seqLayout.notes.count == 1)
    #expect(seqLayout.groups.count == 1)
}

@Test func imageComparisonObservationsLoadModifiedAddedAndDeletedPNGs() async throws {
    func makePNGData(width: Int, height: Int, color: NSColor) throws -> Data {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    let fixture = try GitFixture()
    let root = fixture.folder.url
    try makePNGData(width: 4, height: 4, color: .systemBlue)
        .write(to: root.appendingPathComponent("icon.png"))
    try makePNGData(width: 6, height: 6, color: .systemRed)
        .write(to: root.appendingPathComponent("removed.png"))
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-m", "Add PNG assets"])

    // Modify icon.png, delete removed.png, add added.png
    try makePNGData(width: 12, height: 8, color: .systemGreen)
        .write(to: root.appendingPathComponent("icon.png"))
    try FileManager.default.removeItem(at: root.appendingPathComponent("removed.png"))
    try makePNGData(width: 10, height: 10, color: .systemOrange)
        .write(to: root.appendingPathComponent("added.png"))

    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let opened = try await workspace.openRoot(at: root)
    let changes = try await workspace.changes(in: opened.url)
    let headRev = try #require(changes.revision)

    let beforeIcon = try await workspace.baselineImageObservation(
        in: opened.url, path: "icon.png", revision: headRev)
    let afterIcon = try await workspace.workingImageObservation(
        in: opened.url, path: "icon.png", allowMissing: true,
        expectedRootIdentity: opened.identity)
    #expect(beforeIcon.observation?.preview.pixelWidth == 4)
    #expect(beforeIcon.observation?.preview.pixelHeight == 4)
    #expect(afterIcon?.preview.pixelWidth == 12)
    #expect(afterIcon?.preview.pixelHeight == 8)

    let beforeAdded = try await workspace.baselineImageObservation(
        in: opened.url, path: "added.png", revision: headRev)
    let afterAdded = try await workspace.workingImageObservation(
        in: opened.url, path: "added.png", allowMissing: true,
        expectedRootIdentity: opened.identity)
    #expect(beforeAdded.observation == nil)
    #expect(afterAdded?.preview.pixelWidth == 10)

    let beforeRemoved = try await workspace.baselineImageObservation(
        in: opened.url, path: "removed.png", revision: headRev)
    let afterRemoved = try await workspace.workingImageObservation(
        in: opened.url, path: "removed.png", allowMissing: true,
        expectedRootIdentity: opened.identity)
    #expect(beforeRemoved.observation?.preview.pixelWidth == 6)
    #expect(afterRemoved == nil)
}

@Test @MainActor
func reviewNotesSandboxPersistenceQuarantinesCorruptPayloadsAndFormatsUnreviewedExport() throws {
    let sandboxDir = try TemporaryFolder()
    let repoDir = try TemporaryFolder()
    let store = ReviewNotesStore(directoryURL: sandboxDir.url)
    let canonical = repoDir.url.standardizedFileURL.path

    do {
        let session = ReviewNotesSession(store: store)
        session.bindWorkspace(canonicalPath: canonical)
        session.beginDraft(
            path: "Sources/Engine.swift",
            startLine: 24,
            endLine: 28,
            isDiff: true,
            opensInComparison: true,
            preferBefore: true,
            codeExcerpt: "- oldCall()")
        _ = session.commitDraft("Verify cancellation safety when task exits.")
        #expect(session.notes.count == 1)
    }
    store.flush()

    // Zero files written inside the user's repository!
    let repoContents = try FileManager.default.contentsOfDirectory(atPath: repoDir.url.path)
    #expect(repoContents.isEmpty)

    // Reloading in a fresh session restores the saved note and its navigation metadata.
    let reloaded = ReviewNotesSession(store: store)
    reloaded.bindWorkspace(canonicalPath: canonical)
    #expect(reloaded.notes.count == 1)
    #expect(reloaded.notes.first?.opensInComparison == true)
    #expect(reloaded.notes.first?.preferBefore == true)

    // Corrupting the stored JSON quarantines the corrupt file cleanly without crashing.
    let jsonFiles = try FileManager.default.contentsOfDirectory(
        at: sandboxDir.url, includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "json" }
    #expect(jsonFiles.count == 1)
    try Data("{corrupt-json".utf8).write(to: jsonFiles[0])
    let afterCorrupt = store.load(forCanonicalWorkspacePath: canonical)
    #expect(afterCorrupt.isEmpty)
    let sandboxEntries = try FileManager.default.contentsOfDirectory(atPath: sandboxDir.url.path)
    #expect(sandboxEntries.contains { $0.hasSuffix(".json.corrupt") })

    // Unreviewed diffs batch formatter includes scope metadata and omitted-files notice.
    let formatted = AIContextFormatter.formatUnreviewedDiffsPrompt(
        entries: [(path: "Sources/File1.swift", changeKind: .modified, patch: "+ let ok = true")],
        omittedPaths: ["Sources/File2.swift", "Sources/File3.swift"],
        projectName: "Loffo",
        branch: "main",
        scopeLabel: "Checkpoint (11:20) → Working Tree")
    #expect(formatted.contains("[scope: Checkpoint (11:20) → Working Tree]"))
    #expect(formatted.contains("`Sources/File1.swift` (M)"))
    #expect(formatted.contains("Omitted 2 additional unreviewed file(s)"))
}

@Test func sourcePathLinkResolverMarkdownRelativeLinksAndLocalizationWorkDeterministically()
    async throws
{
    let catalog = [
        "README.md",
        "docs/core-contracts.md",
        "Sources/App/MainView.tsx",
        "Sources/Utils/Format.ts",
        "Sources/Utils/index.ts",
    ]

    // Relative import without extension resolves `.ts` sibling and directory `index.ts`.
    let lineText = "import { format } from '../Utils/Format'"
    let col = (lineText as NSString).range(of: "../Utils/Format").location + 4
    let hit = try #require(
        SourcePathLinkResolver.resolveCommandClick(
            lineText: lineText,
            columnUTF16: col,
            currentFilePath: "Sources/App/MainView.tsx",
            catalogPaths: catalog))
    #expect(hit == ResolvedWorkspaceLink(path: "Sources/Utils/Format.ts", line: nil))

    let dirHit = try #require(
        SourcePathLinkResolver.resolve(
            rawReference: "../Utils",
            currentFilePath: "Sources/App/MainView.tsx",
            catalogPaths: catalog))
    #expect(dirHit.path == "Sources/Utils/index.ts")

    // Path:line and `#L42` anchors extract line numbers while parent-directory escapes return nil.
    let anchored = try #require(
        SourcePathLinkResolver.resolve(
            rawReference: "docs/core-contracts.md#L48",
            currentFilePath: "README.md",
            catalogPaths: catalog))
    #expect(anchored == ResolvedWorkspaceLink(path: "docs/core-contracts.md", line: 48))
    #expect(
        SourcePathLinkResolver.resolve(
            rawReference: "../../../etc/passwd",
            currentFilePath: "README.md",
            catalogPaths: catalog) == nil)

    // Markdown parser keeps destination nil for local relative targets while exposing relativeTarget.
    let md = try await MarkdownPreviewParser().parse(
        "[Docs](docs/core-contracts.md#L12) and [Web](https://loffo.app)")
    guard case .paragraph(let inlines) = md.rows.first?.block else {
        Issue.record("Expected paragraph")
        return
    }
    let localInline = try #require(inlines.first(where: { $0.text == "Docs" }))
    #expect(localInline.destination == nil)
    #expect(localInline.relativeTarget == "docs/core-contracts.md#L12")
    let webInline = try #require(inlines.first(where: { $0.text == "Web" }))
    #expect(webInline.destination?.host == "loffo.app")
    #expect(webInline.relativeTarget == nil)

    // Automated test environment defaults to English, while zh-Hans lookup returns Chinese strings.
    #expect(LoffoLocalization.resolvedLanguageCode() == "en")
    #expect(
        LoffoLocalization.resolvedLanguageCode(
            for: .system, preferredLanguages: ["zh-Hans-CN", "en-US"]) == "zh-Hans")
    #expect(
        DomainStrings.text(
            "No active working-tree checkpoint.", languageOverride: "zh-Hans")
            == "当前没有活动的工作区检查点。")
    #expect(
        L10n.text("Pin Working Tree Checkpoint", languageOverride: "zh-Hans")
            == "设为检查点")
    #expect(
        L10n.text("%ld results in %ld files", languageOverride: "zh-Hans")
            == "%ld 条结果，分布于 %ld 个文件")
    #expect(
        L10n.text("%ld+ results in %ld files", languageOverride: "zh-Hans")
            == "%ld+ 条结果，分布于 %ld 个文件")
    #expect(
        L10n.text("Review notes could not be saved locally.", languageOverride: "zh-Hans")
            == "审阅批注无法保存到本地。")
}

@Test @MainActor
func workingTreeCheckpointAcrossCommitPreservesBinaryAndEmptyFileFidelity() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let binaryBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01, 0x02, 0x03])
    try binaryBytes.write(to: root.appendingPathComponent("logo.png"))
    try Data().write(to: root.appendingPathComponent("empty.txt"))
    try "let v = 1\n".write(
        to: root.appendingPathComponent("Code.swift"), atomically: true, encoding: .utf8)
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-m", "Initial with binary and empty file"])

    // Dirty only Code.swift before pinning checkpoint; logo.png and empty.txt are clean at pin time.
    try "let v = 2\n".write(
        to: root.appendingPathComponent("Code.swift"), atomically: true, encoding: .utf8)
    let ledger = RetainedByteLedger()
    let workspace = LocalWorkspace(gitExecutable: fixture.git, retainedBytes: ledger)
    let opened = try await workspace.openRoot(at: root)
    let preCommitChanges = try await workspace.changes(in: opened.url)

    let session = WorkingTreeCheckpointSession(workspace: workspace, retainedBytes: ledger)
    var activated = false
    session.pin(
        in: opened,
        gitChanges: preCommitChanges,
        validateCurrent: { true },
        onActivated: { activated = true })
    for _ in 0..<100 where !activated {
        try await Task.sleep(for: .milliseconds(10))
    }

    // Commit another file so HEAD advances past checkpoint.headRevision, plus touch logo.png/empty.txt
    // in a commit and revert them back to pin bytes, and delete empty.txt after commit.
    try "let committed = true\n".write(
        to: root.appendingPathComponent("CommittedAfterPin.swift"), atomically: true, encoding: .utf8)
    let modifiedBinary = Data([0x89, 0x50, 0x4E, 0x47, 0xFF, 0xEE, 0xDD])
    try modifiedBinary.write(to: root.appendingPathComponent("logo.png"))
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-m", "Post-pin commit"])

    // Restore logo.png on disk back to its exact pin-time bytes and delete empty.txt.
    try binaryBytes.write(to: root.appendingPathComponent("logo.png"))
    try FileManager.default.removeItem(at: root.appendingPathComponent("empty.txt"))

    let postCommitChanges = try await workspace.changes(in: opened.url)
    let incremental = try await session.projectIncrementalChanges(
        from: postCommitChanges, in: opened)
    let byPath = Dictionary(uniqueKeysWithValues: incremental.files.map { ($0.path, $0.changeKind) })

    // logo.png matches pin-time Git blob bytes -> MUST NOT be falsely flagged as `.added` or `.modified`.
    #expect(byPath["logo.png"] == nil)
    // empty.txt existed as 0-byte blob at pin time and is now missing -> MUST be reported as `.deleted`.
    #expect(byPath["empty.txt"] == .deleted)
    // CommittedAfterPin.swift was newly created after pin -> MUST be `.added`.
    #expect(byPath["CommittedAfterPin.swift"] == .added)
}

@Test @MainActor
func reviewNotesStoreSynchronizesAcrossWindowsAndSurfacesPersistenceErrors() async throws {
    let sandboxDir = try TemporaryFolder()
    let repoDir = try TemporaryFolder()
    let store = ReviewNotesStore(directoryURL: sandboxDir.url)
    let canonical = repoDir.url.standardizedFileURL.path

    let windowA = ReviewNotesSession(store: store)
    let windowB = ReviewNotesSession(store: store)
    windowA.bindWorkspace(canonicalPath: canonical)
    windowB.bindWorkspace(canonicalPath: canonical)

    windowA.beginDraft(
        path: "Sources/A.swift", startLine: 10, endLine: 12, isDiff: false, codeExcerpt: "let x = 1")
    _ = windowA.commitDraft("Sync across windows")
    store.flush()

    // Window B immediately mirrors Window A's newly committed note via syncPublisher.
    #expect(windowB.notes.count == 1)
    #expect(windowB.notes.first?.comment == "Sync across windows")
    #expect(windowA.persistenceError == nil)

    // Blocking the target directory with a regular file surfaces an explicit persistence error.
    let blockingFile = sandboxDir.url.appendingPathComponent("not-a-directory")
    try Data("block".utf8).write(to: blockingFile)
    let failingStore = ReviewNotesStore(directoryURL: blockingFile)
    let failingSession = ReviewNotesSession(store: failingStore)
    failingSession.bindWorkspace(canonicalPath: canonical)
    failingSession.beginDraft(
        path: "Sources/B.swift", startLine: 1, endLine: 1, isDiff: false, codeExcerpt: "x")
    _ = failingSession.commitDraft("Should report error")
    failingStore.flush()
    for _ in 0..<50 where failingSession.persistenceError == nil {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(failingSession.persistenceError != nil)
}

@Test func aiContextFormatterTruncatesUTF8SafelyAndSeparatesSkippedUnsupportedPaths() {
    let cjk = String(repeating: "代码审阅🚀", count: 40)
    let truncated = AIContextFormatter.truncateUTF8(cjk, maxBytes: 48, suffix: "\n…")
    #expect(truncated.utf8.count <= 48)
    #expect(truncated.hasSuffix("\n…"))
    #expect(String(data: Data(truncated.utf8), encoding: .utf8) == truncated)

    let formatted = AIContextFormatter.formatUnreviewedDiffsPrompt(
        entries: [(path: "Sources/Main.swift", changeKind: .modified, patch: "+ ok")],
        omittedPaths: ["Sources/Large.swift"],
        skippedUnsupportedPaths: ["Assets/Logo.png"],
        projectName: "Loffo",
        branch: "Local folder")
    // Canonical "Local folder" omits branch metadata regardless of UI language.
    #expect(!formatted.contains("(branch 'Local folder')"))
    #expect(formatted.contains("Omitted 1 additional unreviewed file(s)"))
    #expect(formatted.contains("Skipped 1 non-text, CRLF, oversized, or unreadable file(s)"))
    #expect(formatted.contains("`Assets/Logo.png`"))
}

@Test @MainActor
func openWindowTrackerUsesSurvivingWindowSpawnerAfterLastWindowCloses() {
    let tracker = OpenWindowTracker()
    let modelA = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    let modelB = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    defer {
        modelA.close()
        modelB.close()
    }
    let idA = UUID()
    let idB = UUID()
    var spawnedFromA = 0
    var spawnedFromB = 0

    let rootA = URL(fileURLWithPath: "/tmp/loffo-win-a", isDirectory: true)
    let rootB = URL(fileURLWithPath: "/tmp/loffo-win-b", isDirectory: true)
    let rootC = URL(fileURLWithPath: "/tmp/loffo-win-c", isDirectory: true)

    tracker.register(id: idA, window: nil, model: modelA, root: rootA) { spawnedFromA += 1 }
    tracker.register(id: idB, window: nil, model: modelB, root: rootB) { spawnedFromB += 1 }

    // Closing window B must NOT leave a dead spawner; opening C falls back to live window A's spawner.
    tracker.unregister(id: idB)
    tracker.openOrFocus(PendingWindowRequest(projectURL: rootC), preferNewWindow: true)
    #expect(spawnedFromA == 1)
    #expect(spawnedFromB == 0)
    #expect(tracker.dequeuePendingRequest()?.projectURL == rootC)
}

@Test func projectSearchTrigramCacheReclaimsRetainedBytesOnWorkspaceRelease() async throws {
    let ledger = RetainedByteLedger()
    let cache = ProjectSearchTrigramCache(retainedBytes: ledger)
    let rootPath = "/tmp/loffo-trigram-release-test"
    let stat = ProjectSearchTrigramCache.FileStatKey(
        device: 1, inode: 42, size: 128, mtimeSec: 1_700_000_000, mtimeNsec: 0)
    let bloom = TrigramBloom256.build(from: Data("func releaseSearchCache() {}".utf8))

    await cache.record(
        canonicalRootPath: rootPath, relativePath: "Sources/Cache.swift",
        statKey: stat, isBinary: false, bloom: bloom)
    #expect(await ledger.estimatedBytes(in: .searchIndex) > 0)

    cache.releaseWorkspace(canonicalRootPath: rootPath)
    for _ in 0..<50 where await ledger.estimatedBytes(in: .searchIndex) != 0 {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await ledger.estimatedBytes(in: .searchIndex) == 0)
}

@Test func scrollAnchorCaptureWrappedPreservesLogicalLineAcrossExternalInsertions() throws {
    func utf16LineStarts(_ text: String) -> [Int] {
        var starts = [0]
        var offset = 0
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A { starts.append(offset) }
        }
        return starts
    }
    let oldText = (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let newText = "inserted 1\ninserted 2\ninserted 3\n" + oldText
    let oldStarts = utf16LineStarts(oldText)
    let newStarts = utf16LineStarts(newText)

    let anchor = ScrollAnchor.captureWrapped(line: 9, lineStarts: oldStarts, intraLine: 6.5)
    let patch = try TextPatch.between(oldText, newText)
    let restored = anchor.restoredLine(lineStarts: newStarts, patch: patch)
    #expect(restored == 12)
    #expect(anchor.intraLine == 6.5)
}

@Test func worktreeLabelsLocalizeForSimplifiedChinese() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let justNow = WorktreeActivitySummary(
        changedFileCount: 1, latestModificationAt: now.addingTimeInterval(-2))
    let twoMinAgo = WorktreeActivitySummary(
        changedFileCount: 1, latestModificationAt: now.addingTimeInterval(-125))
    #expect(justNow.relativeAgeLabel(now: now) == "now")
    #expect(twoMinAgo.relativeAgeLabel(now: now) == "2m")

    let detached = RepositoryWorktree(
        url: URL(fileURLWithPath: "/tmp/wt"), standardizedPath: "/tmp/wt", isDetached: true)
    #expect(detached.displayBranch == "Detached HEAD")

    #expect(DomainStrings.text("now", languageOverride: "zh-Hans") == "刚刚")
    #expect(DomainStrings.text("%ldm", languageOverride: "zh-Hans") == "%ld分")
    #expect(DomainStrings.text("Detached HEAD", languageOverride: "zh-Hans") == "游离 HEAD")
    #expect(DomainStrings.text("bare", languageOverride: "zh-Hans") == "裸仓库")
}

@Test func lowercasedLprojBundleResolvesSimplifiedChineseAcrossSwiftPMBackends() throws {
    let temp = try TemporaryFolder()
    let bundleDir = temp.url.appendingPathComponent("LowercasedLprojFixture.bundle", isDirectory: true)
    let zhDir = bundleDir.appendingPathComponent("zh-hans.lproj", isDirectory: true)
    let enDir = bundleDir.appendingPathComponent("en.lproj", isDirectory: true)
    try FileManager.default.createDirectory(at: zhDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: enDir, withIntermediateDirectories: true)
    try "\"Pin Working Tree Checkpoint\" = \"设为检查点\";\n".write(
        to: zhDir.appendingPathComponent("Localizable.strings"),
        atomically: true,
        encoding: .utf8)
    try "\"Pin Working Tree Checkpoint\" = \"Set Checkpoint\";\n".write(
        to: enDir.appendingPathComponent("Localizable.strings"),
        atomically: true,
        encoding: .utf8)
    let bundle = try #require(Bundle(url: bundleDir))
    #expect(
        LoffoPackageResources.localizedText(
            "Pin Working Tree Checkpoint", in: bundle, languageOverride: "zh-Hans")
            == "设为检查点")
    #expect(
        LoffoPackageResources.localizedText(
            "Pin Working Tree Checkpoint", in: bundle, languageOverride: "en")
            == "Set Checkpoint")
}

@Test func settingsSectionsAndKeyboardShortcutCatalogHaveCompleteBilingualEntries() {
    #expect(WorkspaceSettingsSection.allCases.count == 5)
    for section in WorkspaceSettingsSection.allCases {
        let zh = L10n.text(section.titleKey, languageOverride: "zh-Hans")
        #expect(!zh.isEmpty && zh != section.titleKey)
    }
    #expect(KeyboardShortcutCatalog.all.count >= 25)
    for category in ShortcutCategory.allCases {
        let zh = L10n.text(category.titleKey, languageOverride: "zh-Hans")
        #expect(!zh.isEmpty && zh != category.titleKey)
    }
    for entry in KeyboardShortcutCatalog.all {
        let zhTitle = L10n.text(entry.titleKey, languageOverride: "zh-Hans")
        let zhSub = L10n.text(entry.subtitleKey, languageOverride: "zh-Hans")
        #expect(!zhTitle.isEmpty && zhTitle != entry.titleKey)
        #expect(!zhSub.isEmpty && zhSub != entry.subtitleKey)
        #expect(!entry.keys.isEmpty)
    }
}

@Test func worktreeDiscoveryExcludesDeletedPrunableLinkedWorktrees() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    try "let main = 1\n".write(
        to: root.appendingPathComponent("App.swift"), atomically: true, encoding: .utf8)
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-m", "Init"])

    let linkedParent = try TemporaryFolder()
    let liveDir = linkedParent.url.appendingPathComponent("wt-live")
    let deletedDir = linkedParent.url.appendingPathComponent("wt-deleted")
    try fixture.run(["worktree", "add", "-b", "feature/live", liveDir.path])
    try fixture.run(["worktree", "add", "-b", "feature/deleted", deletedDir.path])

    // Simulate a linked worktree deleted on disk without `git worktree prune`.
    try FileManager.default.removeItem(at: deletedDir)

    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let worktrees = try await workspace.worktrees(in: root)
    let branches = Set(worktrees.compactMap(\.branch))
    #expect(branches.contains("feature/live"))
    #expect(!branches.contains("feature/deleted"))
}

@Test @MainActor
func markingFileReviewedSurvivesSwitchingToAnotherFileWithRealFileWatchHub() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let fileA = root.appendingPathComponent("Alpha.swift")
    let fileB = root.appendingPathComponent("Beta.swift")
    try "let alpha = 1\n".write(to: fileA, atomically: true, encoding: .utf8)
    try "let beta = 1\n".write(to: fileB, atomically: true, encoding: .utf8)
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-m", "Base"])

    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: fixture.git),
        syntax: TreeSyntax(),
        diff: LineDiff(),
        observer: FileWatchHub())
    defer { model.close() }
    await model.open(root)
    model.setDiff(true)
    for _ in 0..<400 where model.changesIndicator != .clean {
        try await Task.sleep(for: .milliseconds(10))
    }

    try "let alpha = 2\n".write(to: fileA, atomically: true, encoding: .utf8)
    try "let beta = 2\n".write(to: fileB, atomically: true, encoding: .utf8)
    for _ in 0..<400 where model.changedFiles.count < 2 {
        try await Task.sleep(for: .milliseconds(10))
    }

    let owner = UUID()
    model.select("Alpha.swift")
    for _ in 0..<400
    where model.presentation?.diff == nil || !model.monitoringAvailable || model.isUpdating
        || model.isRefreshingFiles || model.changedFiles.isEmpty
    {
        try await Task.sleep(for: .milliseconds(10))
    }
    if let id = model.presentation?.id {
        model.columnDisplayChanged(nil, owner: owner, presentation: id)
    }
    try #require(model.canReview)
    model.markReviewed()
    #expect(model.isReviewed("Alpha.swift"))
    #expect(model.reviewedChangesCount == 1)

    // Switching to Beta.swift starts a fresh async FileWatchHub lease for Beta.swift —
    // Alpha.swift's review mark MUST survive and the Changes badge MUST NOT flicker to `.unavailable`!
    model.select("Beta.swift")
    #expect(model.isReviewed("Alpha.swift"))
    #expect(model.changesIndicator == .count(2))
    for _ in 0..<400
    where model.presentation?.diff == nil || !model.monitoringAvailable || model.isUpdating
        || model.isRefreshingFiles
    {
        try await Task.sleep(for: .milliseconds(10))
    }
    if let id = model.presentation?.id {
        model.columnDisplayChanged(nil, owner: owner, presentation: id)
    }
    #expect(model.isReviewed("Alpha.swift"))
    try #require(model.canReview)
    model.markReviewed()
    #expect(model.isReviewed("Alpha.swift"))
    #expect(model.isReviewed("Beta.swift"))
    #expect(model.reviewedChangesCount == 2)

    // Editing Alpha.swift externally invalidates ONLY Alpha.swift, leaving Beta.swift reviewed.
    try "let alpha = 3\n".write(to: fileA, atomically: false, encoding: .utf8)
    for _ in 0..<400 where model.isReviewed("Alpha.swift") {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(!model.isReviewed("Alpha.swift"))
    #expect(model.isReviewed("Beta.swift"))
}

@Test @MainActor
func toggleReviewedUnmarksCleanlyAndSideBySideTitlesAndTreeStatusMatchScope() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let file = root.appendingPathComponent("Sample.swift")
    try "let value = 1\n".write(to: file, atomically: true, encoding: .utf8)
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-m", "Base"])

    try "let value = 2\n".write(to: file, atomically: true, encoding: .utf8)

    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: fixture.git),
        syntax: TreeSyntax(),
        diff: LineDiff(),
        observer: FileWatchHub())
    defer { model.close() }
    await model.open(root)
    model.setDiff(true)

    let owner = UUID()
    model.select("Sample.swift")
    for _ in 0..<400
    where model.presentation?.diff == nil || !model.monitoringAvailable || model.isUpdating
        || model.isRefreshingFiles || model.changedFiles.isEmpty
    {
        try await Task.sleep(for: .milliseconds(10))
    }
    if let id = model.presentation?.id {
        model.columnDisplayChanged(nil, owner: owner, presentation: id)
    }

    // File tree change status lookup matches modified state in O(1).
    #expect(model.changeKind(forPath: "Sample.swift") == .modified)
    #expect(model.changeKind(forPath: "Nonexistent.swift") == nil)

    // Side-by-side titles identify HEAD vs Working Tree.
    let headTitles = model.sideBySideColumnTitles
    #expect(headTitles.before.contains("HEAD"))
    #expect(!headTitles.after.isEmpty)

    // Toggle reviewed marks AND unmarks cleanly without locking the user out.
    try #require(model.canReview)
    model.toggleReviewed()
    #expect(model.reviewed && model.isReviewed("Sample.swift"))
    model.toggleReviewed()
    #expect(!model.reviewed && !model.isReviewed("Sample.swift"))
}
