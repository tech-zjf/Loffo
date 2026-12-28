import AppKit
import Foundation
import LoffoDesignSystem
import LoffoDomain
import LoffoInfrastructure
import LoffoProcessing
import LoffoSyntax
import SwiftUI
import Testing

@testable import LoffoEditorUI
@testable import LoffoFeatures
@testable import LoffoInfrastructure

@Test func lexicalLanguagesHighlightAndExtractOutlinesWithExactUTF16Spans() async throws {
    let pool = TreeSyntax()
    let samples: [(name: String, code: String, expectedSymbol: String)] = [
        (
            "deploy.sh",
            """
            #!/bin/bash
            # 部署脚本 🚀
            APP_ENV="production"
            deploy_app() {
                if [ -n "$APP_ENV" ]; then
                    echo --verbose 42
                fi
            }
            """,
            "deploy_app"
        ),
        (
            "Dockerfile",
            """
            # Build container 🐳
            FROM swift:6.0 AS builder
            ARG BUILD_MODE=release
            WORKDIR /workspace
            RUN swift build -c $BUILD_MODE
            EXPOSE 8080
            """,
            "FROM swift:6.0 AS builder"
        ),
        (
            "schema.sql",
            """
            -- 用户表 👩🏽‍💻
            CREATE TABLE IF NOT EXISTS users (
                id UUID PRIMARY KEY,
                email VARCHAR(255) NOT NULL,
                active BOOLEAN DEFAULT TRUE
            );
            SELECT COUNT(*) FROM users WHERE active = TRUE;
            """,
            "users"
        ),
        (
            "engine.cpp",
            """
            #include <vector>
            // 核心计算 ⚡️
            struct FastBuffer {
                uint32_t capacity = 1024;
            };
            int computeTotal(int count) {
                return count * 2;
            }
            """,
            "FastBuffer"
        ),
        (
            "Service.kt",
            """
            package app.loffo
            /* Nested /* Kotlin */ comment 🎯 */
            @Deprecated("legacy")
            data class ReviewItem(val path: String, val line: Int)
            suspend fun loadItems(): List<ReviewItem> {
                val raw = \"\"\"multiline 🚀\"\"\"
                return emptyList()
            }
            """,
            "ReviewItem"
        ),
    ]

    for sample in samples {
        let url = URL(fileURLWithPath: "/tmp/\(sample.name)")
        let snapshot = TextSnapshot(url: url, version: 1, text: sample.code)
        let result = await pool.highlightsWithStatus(for: snapshot)
        #expect(!result.isLimited, "Unexpected limit for \(sample.name)")
        #expect(result.spans.count >= 5, "Expected rich spans for \(sample.name)")
        let utf16Len = (sample.code as NSString).length
        for span in result.spans {
            #expect(span.range.location >= 0)
            #expect(span.range.length > 0)
            #expect(NSMaxRange(span.range) <= utf16Len)
        }
        let kinds = Set(result.spans.map(\.kind))
        #expect(kinds.contains(.comment), "Missing comment highlight in \(sample.name)")
        #expect(kinds.contains(.keyword), "Missing keyword highlight in \(sample.name)")

        let outline = try SyntaxOutline.extract(sample.code, url)
        if case .declarations(let symbols, _) = outline {
            #expect(
                symbols.contains { $0.name == sample.expectedSymbol },
                "Missing symbol \(sample.expectedSymbol) in \(sample.name): \(symbols.map(\.name))")
        } else {
            Issue.record("Outline unsupported for \(sample.name)")
        }
    }
}

@Test func boundedProjectTextSearchHonorsCaseWholeWordRegexPathFiltersAndBinarySkip() async throws {
    let folder = try TemporaryFolder()
    let srcDir = folder.url.appendingPathComponent("Sources")
    let docsDir = folder.url.appendingPathComponent("Docs")
    try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

    try """
    // Search fixture 👩🏽‍💻
    func reviewToken(reviewTokenCount: Int) -> Int {
        let REVIEWTOKEN = reviewTokenCount + 1
        return REVIEWTOKEN
    }
    """.write(to: srcDir.appendingPathComponent("Engine.swift"), atomically: true, encoding: .utf8)

    try "Review notes mention reviewToken in Markdown.\n"
        .write(to: docsDir.appendingPathComponent("guide.md"), atomically: true, encoding: .utf8)

    // Binary file with NUL bytes must be skipped safely even if given a text-like extension.
    try Data([0x72, 0x65, 0x76, 0x00, 0xFF, 0x00])
        .write(to: srcDir.appendingPathComponent("corrupt.txt"))

    let workspace = LocalWorkspace(gitExecutable: nil)
    let opened = try await workspace.openRoot(at: folder.url)
    let paths = ["Sources/Engine.swift", "Docs/guide.md", "Sources/corrupt.txt"]

    let defaultHits = try await workspace.searchText(
        ProjectSearchQuery(text: "reviewToken"),
        in: opened.url, paths: paths, expectedRootIdentity: opened.identity)
    #expect(defaultHits.files.count == 2)
    #expect(defaultHits.totalMatches == 6)
    #expect(defaultHits.skippedFileCount == 1)

    let exactWholeWord = try await workspace.searchText(
        ProjectSearchQuery(text: "reviewToken", isCaseSensitive: true, isWholeWord: true),
        in: opened.url, paths: paths, expectedRootIdentity: opened.identity)
    #expect(exactWholeWord.totalMatches == 2)

    let swiftOnlyRegex = try await workspace.searchText(
        ProjectSearchQuery(
            text: "let\\s+REVIEW[A-Z]+", isCaseSensitive: true, isRegex: true, pathFilter: "*.swift"),
        in: opened.url, paths: paths, expectedRootIdentity: opened.identity)
    #expect(swiftOnlyRegex.files.map(\.path) == ["Sources/Engine.swift"])
    #expect(swiftOnlyRegex.totalMatches == 1)
    let previewMatch = try #require(swiftOnlyRegex.files.first?.matches.first)
    #expect(previewMatch.line == 3)
    #expect((previewMatch.preview as NSString).substring(with: previewMatch.matchRange) == "let REVIEWTOKEN")
}

@Test func gitWorktreeDiscoveryListsMainAndLinkedWorktreesReadOnly() async throws {
    let fixture = try GitFixture()
    try "let v = 1\n".write(
        to: fixture.folder.url.appendingPathComponent("App.swift"), atomically: true, encoding: .utf8)
    try fixture.run(["add", "App.swift"])
    try fixture.run(["commit", "-m", "Initial"])

    let siblingParent = try TemporaryFolder()
    let linkedURL = siblingParent.url.appendingPathComponent("agent-feature-wt")
    try fixture.run(["worktree", "add", "-b", "feat/parallel-agent", linkedURL.path])

    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let worktrees = try await workspace.worktrees(in: fixture.folder.url)
    #expect(worktrees.count == 2)
    #expect(worktrees.first?.isMain == true)
    #expect(worktrees.contains { $0.branch == "feat/parallel-agent" && !$0.isMain })
}

@Test @MainActor func aiContextFormatterAndReviewNotesMarkStaleOnExternalEdits() {
    let snippet = AIContextFormatter.formatSnippetForAI(
        path: "Sources/App.swift", startLine: 12, endLine: 14,
        snippet: "let a = 1\nlet b = 2", isDiff: false)
    #expect(snippet.contains("`Sources/App.swift:L12-L14`"))
    #expect(snippet.contains("```swift\nlet a = 1\nlet b = 2\n```"))

    let session = ReviewNotesSession()
    session.beginDraft(
        path: "Sources/App.swift", startLine: 10, endLine: 12,
        isDiff: true, codeExcerpt: "- old\n+ new")
    let saved = session.commitDraft("Check integer overflow before multiplying.")
    #expect(saved != nil)
    #expect(session.annotatedLines(forPath: "Sources/App.swift") == [10, 11, 12])
    #expect(session.notes.first?.isStale == false)

    session.markStale(forPath: "Sources/App.swift")
    #expect(session.notes.first?.isStale == true)

    let prompt = session.formattedPrompt(projectName: "Loffo", branch: "main")
    #expect(prompt.contains("`Sources/App.swift:L10-L12`"))
    #expect(prompt.contains("file updated since note was recorded"))
    #expect(prompt.contains("> Check integer overflow before multiplying."))
}

@Test @MainActor func recentProjectsCLIParserAndDocumentFindBehaveDeterministically() async throws {
    let suite = "app.loffo.tests.recent.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = RecentProjectsStore(defaults: defaults)
    let folder = try TemporaryFolder()
    let projA = folder.url.appendingPathComponent("Alpha")
    let projB = folder.url.appendingPathComponent("Beta")
    try FileManager.default.createDirectory(at: projA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: projB, withIntermediateDirectories: true)

    store.record(projA)
    store.record(projB)
    store.record(projA)
    #expect(store.entries.count == 2)
    #expect(store.entries.first?.displayName == "Alpha")

    let reloaded = RecentProjectsStore(defaults: defaults)
    #expect(reloaded.entries.map(\.displayName) == ["Alpha", "Beta"])

    // CLI parser resolves `file.swift:42` back to its enclosing `.git` root.
    let gitDir = projA.appendingPathComponent(".git")
    let subDir = projA.appendingPathComponent("Sources")
    try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    let fileURL = subDir.appendingPathComponent("Main.swift")
    try "line1\nline2\n".write(to: fileURL, atomically: true, encoding: .utf8)

    let parsed = try #require(
        CLIInvocationParser.resolveFilesystemTarget(
            rawTarget: "Sources/Main.swift:42", cwd: projA.path, openInDiff: true))
    #expect(parsed.projectURL.resolvingSymlinksInPath().path == projA.resolvingSymlinksInPath().path)
    #expect(parsed.relativeFile == "Sources/Main.swift")
    #expect(parsed.line == 42)
    #expect(parsed.openInDiff == true)

    #expect(QuickOpenPanel.splitQueryAndLine("LineDiff.swift:L128").fileQuery == "LineDiff.swift")
    #expect(QuickOpenPanel.splitQueryAndLine("LineDiff.swift:L128").line == 128)
    #expect(GoToLinePanel.parseLine("L95:12", maximumLine: 80) == 80)

    // In-file Find session
    let find = DocumentFindSession()
    find.open(seeding: "token")
    let presentation = CodePresentation(text: "first token\nsecond TOKEN\nthird token\n")
    find.updateSearch(presentation: presentation, admission: WorkAdmission())
    for _ in 0..<100 where find.matches.isEmpty {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(find.matches.count == 3)
    #expect(find.activeIndex == 0)
    find.step(1)
    #expect(find.activeIndex == 1)
    find.step(-2)
    #expect(find.activeIndex == 2)
}

@Test @MainActor func codeEditorSupportsSoftWrapFontZoomAndDarkAppearanceWithoutGutterDrift() async throws {
    _ = NSApplication.shared
    let longWrapped = String(repeating: "wrappedToken ", count: 14)
    let source = "short first 🚀👩🏽‍💻\n\(longWrapped)\nshort third\n"
    let presentation = CodePresentation(text: source)
    let host = NSHostingView(
        rootView: CodeEditor(presentation: presentation)
            .environment(\.loffoEditorSoftWrap, true)
            .environment(\.loffoEditorFontSize, 15)
            .environment(\.loffoEditorAnnotatedLines, [2]))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 420, height: 280),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }

    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    for _ in 0..<100 {
        host.layoutSubtreeIfNeeded()
        if descendants(host).compactMap({ $0 as? NSTextView }).first?.string == source { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let surface = try #require(descendants(host).compactMap({ $0 as? EditorSurface }).first)
    host.layoutSubtreeIfNeeded()
    #expect(surface.wrapsLines == true)
    #expect(surface.scroll.hasHorizontalScroller == false)
    #expect(surface.typography.fontSize == 15)
    let slices = try #require(surface.visibleWrappedRows())
    #expect(slices.map(\.index) == [0, 1, 2])
    // Line 2 wrapped into multiple visual rows, shifting line 3's gutter y down proportionally.
    #expect(slices[1].height > surface.typography.lineHeight * 1.5)
    #expect(slices[2].minY >= slices[1].minY + slices[1].height - 1)
}

@Test func trigramSearchCachePrunesWarmQueriesTracksEditsAndReleasesLedgerOnDiscard() async throws {
    let folder = try TemporaryFolder()
    let ledger = RetainedByteLedger()
    let workspace = LocalWorkspace(gitExecutable: nil, retainedBytes: ledger)

    let alpha = folder.url.appendingPathComponent("Alpha.swift")
    let beta = folder.url.appendingPathComponent("Beta.swift")
    try "let uniqueNeedleAlpha = \"colour\"\n".write(to: alpha, atomically: true, encoding: .utf8)
    try "let unrelatedBetaSymbol = 42\n".write(to: beta, atomically: true, encoding: .utf8)

    let opened = try await workspace.openRoot(at: folder.url)
    let paths = ["Alpha.swift", "Beta.swift"]

    // Cold search populates the 256-bit trigram signatures and reserves `.searchIndex` bytes.
    let first = try await workspace.searchText(
        ProjectSearchQuery(text: "uniqueNeedleAlpha"),
        in: opened.url, paths: paths, expectedRootIdentity: opened.identity)
    #expect(first.totalMatches == 1)
    #expect(await ledger.estimatedBytes(in: .searchIndex) > 0)

    // Warm search with optional regex quantifier (`colou?r`) and alternation (`unrelatedBeta|missing`)
    // must never produce false negatives.
    let optionalRegex = try await workspace.searchText(
        ProjectSearchQuery(text: "colou?r", isRegex: true),
        in: opened.url, paths: paths, expectedRootIdentity: opened.identity)
    #expect(optionalRegex.files.map(\.path) == ["Alpha.swift"])

    let alternationRegex = try await workspace.searchText(
        ProjectSearchQuery(text: "missingToken|unrelatedBetaSymbol", isRegex: true),
        in: opened.url, paths: paths, expectedRootIdentity: opened.identity)
    #expect(alternationRegex.files.map(\.path) == ["Beta.swift"])

    // External atomic edit invalidates the lstat key and surfaces the newly written token immediately.
    try "let unrelatedBetaSymbol = 42\nlet newlyAddedToken = true\n"
        .write(to: beta, atomically: true, encoding: .utf8)
    let afterEdit = try await workspace.searchText(
        ProjectSearchQuery(text: "newlyAddedToken"),
        in: opened.url, paths: paths, expectedRootIdentity: opened.identity)
    #expect(afterEdit.files.map(\.path) == ["Beta.swift"])

    // Simulated OS memory pressure releases all search-index reservations from RetainedByteLedger.
    await workspace.discardCachedSnapshots()
    #expect(await ledger.estimatedBytes(in: .searchIndex) == 0)
    #expect(await ledger.reservationCount(in: .searchIndex) == 0)
}

@Test @MainActor func paneResizeHandleUsesAdaptiveBorderAcrossLightAndDarkAppearances() throws {
    _ = NSApplication.shared
    let handle = PaneResizeHandleView()
    handle.frame = NSRect(x: 0, y: 0, width: 5, height: 40)

    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 20, height: 40),
        styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = handle
    defer { window.close() }

    func sampleDividerLuma(appearance: NSAppearance.Name) throws -> Double {
        window.appearance = NSAppearance(named: appearance)
        handle.needsDisplay = true
        let rep = try #require(handle.bitmapImageRepForCachingDisplay(in: handle.bounds))
        handle.cacheDisplay(in: handle.bounds, to: rep)
        let scaleX = Double(rep.pixelsWide) / Double(handle.bounds.width)
        let scaleY = Double(rep.pixelsHigh) / Double(handle.bounds.height)
        let px = Int(floor(handle.bounds.midX) * scaleX)
        let py = Int(20.0 * scaleY)
        let color = try #require(rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB))
        #expect(color.alphaComponent > 0.9)
        return 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
    }

    let lightLuma = try sampleDividerLuma(appearance: .aqua)
    let darkLuma = try sampleDividerLuma(appearance: .darkAqua)
    #expect(lightLuma > 0.85)
    #expect(darkLuma < 0.30)
}

@Test func workingTreeCheckpointIsolatesPostPinAgentEditsAndReleasesLedgerMemory() async throws {
    let fixture = try GitFixture()
    let rootURL = fixture.folder.url
    try "let round = 0\n".write(
        to: rootURL.appendingPathComponent("Engine.swift"), atomically: true, encoding: .utf8)
    try "let untouched = true\n".write(
        to: rootURL.appendingPathComponent("Stable.swift"), atomically: true, encoding: .utf8)
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-m", "baseline"])

    // Agent Turn 1 modifies Engine.swift and adds Turn1Helper.swift without committing.
    try "let round = 1\n".write(
        to: rootURL.appendingPathComponent("Engine.swift"), atomically: true, encoding: .utf8)
    try "let helper = 1\n".write(
        to: rootURL.appendingPathComponent("Turn1Helper.swift"), atomically: true, encoding: .utf8)

    let ledger = RetainedByteLedger()
    let workspace = LocalWorkspace(gitExecutable: fixture.git, retainedBytes: ledger)
    let opened = try await workspace.openRoot(at: rootURL)
    let turn1Changes = try await workspace.changes(in: rootURL)
    #expect(turn1Changes.files.count == 2)

    let session = await MainActor.run {
        WorkingTreeCheckpointSession(workspace: workspace, retainedBytes: ledger)
    }
    await MainActor.run {
        session.pin(
            in: opened, gitChanges: turn1Changes,
            validateCurrent: { true }, onActivated: {})
    }
    for _ in 0..<200 {
        let ready = await MainActor.run { session.activeCheckpoint != nil && !session.isCapturing }
        if ready { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await MainActor.run { session.activeCheckpoint?.capturedFileCount } == 2)
    #expect(await ledger.estimatedBytes(in: .checkpoint) > 0)

    // Agent Turn 2 edits Engine.swift again and creates Turn2Feature.swift, leaving Turn1Helper.swift untouched.
    try "let round = 2\n".write(
        to: rootURL.appendingPathComponent("Engine.swift"), atomically: true, encoding: .utf8)
    try "let feature = 2\n".write(
        to: rootURL.appendingPathComponent("Turn2Feature.swift"), atomically: true, encoding: .utf8)

    let turn2RawChanges = try await workspace.changes(in: rootURL)
    let projected = try await session.projectIncrementalChanges(from: turn2RawChanges, in: opened)
    #expect(projected.files.map(\.path) == ["Engine.swift", "Turn2Feature.swift"])

    let incrementalBaseline = try await session.baseline(
        for: "Engine.swift", workingText: "let round = 2\n", in: rootURL)
    #expect(incrementalBaseline.before == "let round = 1\n")
    #expect(incrementalBaseline.after == "let round = 2\n")

    await MainActor.run { session.clear() }
    #expect(await ledger.estimatedBytes(in: .checkpoint) == 0)
}

@Test func worktreeDiscoveryReportsLiveDirtyActivityWithoutLockingGitIndex() async throws {
    let fixture = try GitFixture()
    try "let mainVal = 1\n".write(
        to: fixture.folder.url.appendingPathComponent("Main.swift"), atomically: true, encoding: .utf8)
    try fixture.run(["add", "Main.swift"])
    try fixture.run(["commit", "-m", "initial"])

    let siblingParent = try TemporaryFolder()
    let linkedURL = siblingParent.url.appendingPathComponent("parallel-agent-wt")
    try fixture.run(["worktree", "add", "-b", "feat/agent-stream", linkedURL.path])

    // Simulate an active AI agent writing modified + untracked files in the linked worktree.
    try "let mainVal = 2\n".write(
        to: linkedURL.appendingPathComponent("Main.swift"), atomically: true, encoding: .utf8)
    try "let extra = true\n".write(
        to: linkedURL.appendingPathComponent("AgentOutput.swift"), atomically: true, encoding: .utf8)

    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let worktrees = try await workspace.worktrees(in: fixture.folder.url)
    #expect(worktrees.count == 2)

    let mainWT = try #require(worktrees.first { $0.isMain })
    let agentWT = try #require(worktrees.first { !$0.isMain })
    #expect(mainWT.activity?.isClean == true)
    #expect(agentWT.activity?.changedFileCount == 2)
    #expect(agentWT.activity?.untrackedFileCount == 1)
    #expect(agentWT.activity?.isActivelyWriting() == true)
}

@Test func zeroLSPSymbolResolverTriageClassifierAndMermaidParserWorkEndToEnd() async throws {
    // 1. ChangeTriageCategory blast-radius classification
    #expect(ChangeTriageCategory.classify(path: "Package.swift") == .config)
    #expect(ChangeTriageCategory.classify(path: ".github/workflows/distribution.yml") == .config)
    #expect(ChangeTriageCategory.classify(path: "db/migrations/001_init.sql") == .config)
    #expect(ChangeTriageCategory.classify(path: "Packages/LoffoKit/Tests/CoreTests.swift") == .tests)
    #expect(ChangeTriageCategory.classify(path: "docs/architecture.md") == .docs)
    #expect(ChangeTriageCategory.classify(path: "designs/brand/icon.png") == .assets)
    #expect(ChangeTriageCategory.classify(path: "Sources/LoffoFeatures/WorkspaceModel.swift") == .core)

    // 2. Zero-LSP cross-file symbol jump-to-definition
    let folder = try TemporaryFolder()
    try """
    public actor QuantumCoordinator {
        public func reconcileBudget(bytes: Int) -> Bool { true }
    }
    """.write(
        to: folder.url.appendingPathComponent("Coordinator.swift"), atomically: true, encoding: .utf8)
    try """
    func caller(coord: QuantumCoordinator) {
        _ = coord.reconcileBudget(bytes: 64)
    }
    """.write(
        to: folder.url.appendingPathComponent("Caller.swift"), atomically: true, encoding: .utf8)

    let callLine = "    _ = coord.reconcileBudget(bytes: 64)"
    let extracted = SymbolDeclarationMatcher.extractIdentifier(from: callLine, columnUTF16: 18)
    #expect(extracted == "reconcileBudget")
    #expect(SymbolDeclarationMatcher.extractIdentifier(from: "    return true", columnUTF16: 6) == nil)

    let workspace = LocalWorkspace(gitExecutable: nil)
    let opened = try await workspace.openRoot(at: folder.url)
    let defs = await SymbolDefinitionResolver.resolve(
        symbol: "reconcileBudget",
        currentPath: "Caller.swift",
        currentLine: 2,
        currentPresentation: nil,
        outlineCache: nil,
        searcher: workspace,
        root: opened.url,
        catalogPaths: ["Coordinator.swift", "Caller.swift"],
        expectedRootIdentity: opened.identity)
    #expect(defs.count == 1)
    #expect(defs.first?.path == "Coordinator.swift")
    #expect(defs.first?.line == 2)
    #expect(defs.first?.kindLabel == "func")

    // 3. Offline Mermaid flowchart & sequence diagram parser
    let mermaidFlow = try #require(
        MermaidDiagramParser.parse(
            """
            flowchart LR
                A["Agent Edit"] --> B{"Review in Loffo"}
                B -->|Notes| A
                B -->|Approved| C(["Ship Release"])
            """))
    if case .flowchart(let graph) = mermaidFlow {
        #expect(graph.nodes.count == 3)
        #expect(graph.edges.count == 3)
    } else {
        Issue.record("Expected flowchart AST")
    }
}
