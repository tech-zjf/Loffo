import CoreGraphics
import LoffoDomain
import LoffoProcessing
import Testing

@testable import LoffoFeatures

@Test func fileFilterPrunesUnrelatedFoldersAndKeepsMatchingAncestors() throws {
    let files = ["README.md", "src/email/send.ts", "src/email/types.ts", "src/ui/view.ts", "tests/mail.ts"]
        .map { ProjectFile(path: $0) }
    let tree = try FileTreeNode.build(files)
    let matches = try FileTreeNode.filteredRows(tree, query: "SEND")
    #expect(matches.map(\.id.value) == ["src", "src/email", "src/email/send.ts"])
    #expect(try FileTreeNode.filteredRows(tree, query: "missing").isEmpty)
    #expect(
        try FileTreeNode.filteredRows(tree, query: "src/email").map(\.id.value) == [
            "src", "src/email", "src/email/send.ts", "src/email/types.ts",
        ])
    #expect(
        try FileTreeNode.matching(files, query: "email").map(\.path) == [
            "src/email/send.ts", "src/email/types.ts",
        ])
    #expect(try FileTreeNode.matching(files, query: "") == files)
}

@Test func fileTreeProjectionWorkingSetReservationScalesWithCapturedPaths() {
    let small = FileListing(
        files: [ProjectFile(path: "a.swift"), ProjectFile(path: "b.swift")],
        isLimited: false, usesGitIgnore: true)
    let larger = FileListing(
        files: [ProjectFile(path: "a.swift"), ProjectFile(path: "nested/longer/path/b.swift")],
        isLimited: false, usesGitIgnore: true)
    #expect(
        FileTreeNode.estimatedProjectionWorkingBytes(for: small)
            == 64 * 1_024 + 512 * small.files.count + 2 * small.pathUTF8Bytes)
    #expect(
        FileTreeNode.estimatedProjectionWorkingBytes(for: larger)
            == 64 * 1_024 + 512 * larger.files.count + 2 * larger.pathUTF8Bytes)
    #expect(
        FileTreeNode.estimatedProjectionWorkingBytes(for: larger)
            > FileTreeNode.estimatedProjectionWorkingBytes(for: small))
}

@Test func navigationProjectionsWaitForSharedBytesEvenWithWorkersFree() async throws {
    let capacity = 256 * 1_024
    let admission = WorkAdmission(maximumJobs: 3, maximumBytes: capacity)
    let store = NavigationIndexStore(admission: admission)
    let listing = FileListing(
        files: [ProjectFile(path: "目录/entry.swift"), ProjectFile(path: "README.md")],
        isLimited: false, usesGitIgnore: true)
    #expect(listing.pathUTF8Bytes == "目录/entry.swift".utf8.count + "README.md".utf8.count)
    let admissionPermit = try await admission.acquire(bytes: capacity)
    let tree = Task { try await store.snapshot(for: listing, previous: nil) }
    let search = Task { try await store.quickOpenIndex(for: listing) }
    for _ in 0..<500 where await admission.queuedJobs != 2 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await admission.queuedJobs == 2)
    #expect(await admission.activeJobs == 1)
    await admissionPermit.release()
    #expect(try await tree.value.completePaths == ["目录/entry.swift", "README.md"])
    #expect(try await search.value.matching("目录entry").map(\.path) == ["目录/entry.swift"])
    #expect(await admission.queuedJobs == 0)
    #expect(await admission.admittedBytes == 0)
}

@Test func quickOpenUsesSubsequenceMatchingAndRanksCloseMatchesFirst() {
    let files = [
        ProjectFile(path: "src/Legacy/Panel.swift"),
        ProjectFile(path: "Packages/LoffoKit/Sources/LoffoPopover.swift"),
        ProjectFile(path: "README.md"),
    ]
    let matches = QuickOpenIndex(files: files).matching("lop")
    #expect(matches.map(\.path) == ["Packages/LoffoKit/Sources/LoffoPopover.swift"])
    #expect(QuickOpenIndex(files: files).matching("xyz").isEmpty)
}

@Test func quickOpenKeepsUnicodeGraphemesAndASCIIRanking() {
    let paths = [
        "src/HTTPServer.swift", "src/http_server.swift", "src/otherHTTPServer.swift", "src/有效.swift",
        "src/cafe\u{301}.txt", "src/👩🏽‍💻.txt", "src/line\r\nbreak.txt", "src/kelvin.txt",
    ]
    let index = QuickOpenIndex(files: paths.map { ProjectFile(path: $0) })
    #expect(index.matching("HTTPSE").map(\.path) == [paths[1], paths[0], paths[2]])
    #expect(index.matching("有效").map(\.path) == [paths[3]])
    #expect(index.matching("CAFÉ").map(\.path) == [paths[4]])
    #expect(index.matching("👩🏽‍💻").map(\.path) == [paths[5]])
    #expect(index.matching("\r\n").map(\.path) == [paths[6]])
    #expect(index.matching("\n").isEmpty)
    #expect(index.matching("Kelvin").map(\.path) == [paths[7]])
}

@Test func quickOpenSymbolIdentityPreservesCanonicalASCIIAndWholeGraphemes() {
    let paths = ["界/a\u{037E}b", "界/c\u{1FEF}d", "界/👩🏽‍💻/e", "界/e\r\nf", "界/g\nf"]
    let index = QuickOpenIndex(files: paths.map { ProjectFile(path: $0) })
    #expect(index.matching("界;a").isEmpty)
    #expect(index.matching("a;b").map(\.path) == [paths[0]])
    #expect(index.matching("c`d").map(\.path) == [paths[1]])
    #expect(index.matching("👩").isEmpty)
    #expect(index.matching("界👩🏽‍💻e").map(\.path) == [paths[2]])
    #expect(index.matching("e\nf").isEmpty)
    #expect(index.matching("g\nf").map(\.path) == [paths[4]])
    #expect(index.matching("界未;a").isEmpty)
}

@Test func quickOpenKeepsWideSymbolsDistinctAndRanksByGraphemePosition() {
    let alphabet = (0..<130).compactMap { UnicodeScalar(0x4E00 + $0).map(Character.init) }
    let lastCompact = alphabet[126]
    let firstWide = alphabet[127]
    let secondWide = alphabet[128]
    let paths = [
        "seed/\(String(alphabet)).txt",
        "z/\(firstWide)\(secondWide)/target.txt",
        "a/\(secondWide)\(firstWide)-target.txt",
        "b/\(firstWide)\(firstWide)target.txt",
        "c/\(lastCompact)/target.txt",
        "d/\(lastCompact)\(secondWide)\(lastCompact)tail.txt",
    ]
    let index = QuickOpenIndex(files: paths.map { ProjectFile(path: $0) })

    #expect(index.matching("\(firstWide)\(secondWide)target").map(\.path) == [paths[1]])
    #expect(index.matching("\(secondWide)\(firstWide)target").map(\.path) == [paths[2]])
    #expect(index.matching("\(firstWide)\(firstWide)target").map(\.path) == [paths[3]])
    #expect(index.matching("\(lastCompact)target").map(\.path) == [paths[4]])
    #expect(index.matching("\(lastCompact)\(secondWide)\(lastCompact)tail").map(\.path) == [paths[5]])
    #expect(index.matching("target").map(\.path) == [paths[2], paths[4], paths[1], paths[3]])
}

@Test func quickOpenBoundsBroadResultsAcrossStandardRepositorySize() {
    let files = (0..<10_000).map { ProjectFile(path: String(format: "files/group/file%05d.txt", $0)) }
    let result = QuickOpenIndex(files: files).search("file")

    #expect(result.files.count == QuickOpenIndex.resultLimit)
    #expect(result.hasMore)
    #expect(result.files.first?.path == "files/group/file00000.txt")
    #expect(!QuickOpenIndex(files: files).search("missing").hasMore)
}

@Test func quickOpenCollationOperandPreservesExactPathBytes() {
    let directory = String(repeating: "段/", count: 48)
    let paths = ["\u{FEFF}\(directory)Cafe\u{301}2.swift", "\(directory)Café10.swift", "\(directory)👩🏽‍💻.swift"]
    let operands = paths.map { QuickOpenIndex.collationPath($0, graphemeCount: $0.count) }

    #expect(operands.map { Array($0.utf8) } == paths.map { Array($0.utf8) })
    for left in paths.indices {
        for right in paths.indices {
            #expect(
                operands[left].localizedStandardCompare(operands[right])
                    == paths[left].localizedStandardCompare(paths[right]))
        }
    }
}

@Test func quickOpenReusesOnlyProvenTiesFromTheSameIndex() {
    let paths = (0..<500).map { index in
        ProjectFile(path: String(format: "file%05d%@.swift", index, index.isMultiple(of: 2) ? "-g" : "g"))
    }
    let original = QuickOpenIndex(files: Array(paths[100..<500]))
    var history = QuickOpenTieHistory()
    for query in ["f", "fi", "fileg", "g", "f"] {
        let expected = original.search(query)
        let reused = original.search(query, reusing: &history)
        #expect(reused.files == expected.files)
        #expect(reused.hasMore == expected.hasMore)
    }

    let updated = QuickOpenIndex(files: Array(paths[100..<301]) + paths[0..<100] + paths[301..<400])
    let refreshed = updated.search("f", reusing: &history)
    #expect(refreshed.files.first == paths.first)
    #expect(refreshed.files == updated.search("f").files)
    #expect(refreshed.hasMore)
}

@Test func unsupportedAttributeMessageKeepsItsParameter() {
    let error = WorkspaceFailure.unsupportedAttribute("working-tree-encoding")
    #expect(error.errorDescription?.contains("working-tree-encoding") == true)
    #expect(error.errorDescription?.contains("%@") == false)
}

@Test func initialTreeExpansionIncludesOnlySelectedFileAncestors() {
    #expect(FileTreeNode.ancestors(of: "src/email/send.ts") == ["src", "src/email"])
    #expect(FileTreeNode.ancestors(of: "reading.ts").isEmpty)
    #expect(FileTreeNode.ancestors(of: nil).isEmpty)
    #expect(!FileTreeNode.ancestors(of: "src/email/send.ts").contains("src/ui"))
}

@Test func flattenedRowsHonorExpansionWithoutCreatingNestedContainers() throws {
    let tree = try FileTreeNode.build([
        ProjectFile(path: "src/email/send.ts"), ProjectFile(path: "src/email/types.ts"),
        ProjectFile(path: "src/ui/view.ts"), ProjectFile(path: "README.md"),
    ])
    let collapsed = FileTreeNode.visibleRows(tree, expanded: [])
    #expect(collapsed.map(\.id.value) == ["src", "README.md"])
    let selected = FileTreeNode.visibleRows(
        tree, expanded: FileTreeNode.ancestors(of: "src/email/send.ts"))
    #expect(
        selected.map(\.id.value) == [
            "src", "src/email", "src/email/send.ts", "src/email/types.ts", "src/ui", "README.md",
        ])
    #expect(selected.map(\.depth) == [0, 1, 2, 2, 1, 0])
    #expect(selected.map(\.visibleIndex) == Array(selected.indices))
    #expect(selected.map(\.parentID) == [nil, "src", "src/email", "src/email", "src", nil])
    #expect(selected.map(\.parentIndex) == [nil, 0, 1, 1, 0, nil])
    let filtered = try FileTreeNode.filteredRows(tree, query: "VIEW")
    #expect(filtered.map(\.id.value) == ["src", "src/ui", "src/ui/view.ts"])
    #expect(filtered.map(\.isExpanded) == [true, true, false])
    #expect(filtered.map(\.visibleIndex) == Array(filtered.indices))
    #expect(filtered.map(\.parentID) == [nil, "src", "src/ui"])
    #expect(filtered.map(\.parentIndex) == [nil, 0, 1])
}

@Test func incrementalExpansionMatchesFullTreeIncludingRememberedNestedFolders() throws {
    let nodes = try FileTreeNode.build(
        ["a/inner/last/z", "a/inner/s", "a/end", "b/inner/t", "b/u", "z"].map { ProjectFile(path: $0) })
    var expanded: ExpandedFileTreePaths = ["a/inner", "a/inner/last", "b"]
    var rows = FileTreeNode.visibleRows(nodes, expanded: expanded)
    let paths: [Substring] = ["a", "a/inner", "b", "a", "a", "a/inner", "a/inner/last", "b", "b/inner"]
    for path in paths {
        let index = try #require(rows.firstIndex { $0.id.value == path })
        if !expanded.insert(path) { expanded.remove(path) }
        FileTreeNode.updateExpansion(at: index, expanded: expanded, rows: &rows)
        let full = FileTreeNode.visibleRows(nodes, expanded: expanded)
        #expect(rows.map(\.id.value) == full.map(\.id.value))
        #expect(rows.map(\.depth) == full.map(\.depth))
        #expect(rows.map(\.isExpanded) == full.map(\.isExpanded))
        #expect(rows.map(\.visibleIndex) == Array(rows.indices))
        #expect(rows.map(\.parentIndex) == full.map(\.parentIndex))
    }
}

@Test func expandingAboveViewportPreservesTheVisibleTreeAnchor() {
    let rowHeight: CGFloat = 31
    #expect(
        FileTreeNode.preservedScrollOffset(
            currentOffset: 310, changedRowIndex: 2, oldRowCount: 20, newRowCount: 24,
            rowHeight: rowHeight) == 434)
    #expect(
        FileTreeNode.preservedScrollOffset(
            currentOffset: 310, changedRowIndex: 10, oldRowCount: 20, newRowCount: 24,
            rowHeight: rowHeight) == 310,
        "A folder at or below the viewport anchor must not move the current content")
    #expect(
        FileTreeNode.preservedScrollOffset(
            currentOffset: 310, changedRowIndex: 2, oldRowCount: 24, newRowCount: 20,
            rowHeight: rowHeight) == 186,
        "Collapsing rows above the viewport must keep the same file visible")
}

@Test func keyboardTreeFollowingScrollsOnlyAcrossViewportEdges() {
    let visibleTop: CGFloat = 100
    let visibleHeight: CGFloat = 300

    #expect(
        FileTreeNode.scrollBoundary(
            rowTop: 130, rowHeight: 31, visibleTop: visibleTop, visibleHeight: visibleHeight) == nil,
        "Moving keyboard focus among visible rows must preserve the current scroll position")
    #expect(
        FileTreeNode.scrollBoundary(
            rowTop: 95, rowHeight: 31, visibleTop: visibleTop, visibleHeight: visibleHeight) == .top)
    #expect(
        FileTreeNode.scrollBoundary(
            rowTop: 385, rowHeight: 31, visibleTop: visibleTop, visibleHeight: visibleHeight) == .bottom)
}

@Test func treeBuildPreservesNaturalOrderAndUnicodeComponents() throws {
    let marked = "src/\u{301}name.swift"
    let paths = ["doc10", "src/inner/file", "doc2", marked, "src/inner", marked]
    let tree = try FileTreeNode.build(paths.map { ProjectFile(path: $0) })
    #expect(FileTreeNode.ancestors(of: marked) == ["src"])
    let rows = FileTreeNode.visibleRows(tree, expanded: ["src", "src/inner"])
    #expect(rows.map(\.id.value) == ["src", "src/inner", "src/inner/file", marked[...], "doc2", "doc10"])
    #expect(rows.map(\.depth) == [0, 1, 2, 1, 0, 0])
}

@Test func treePathSlicesKeepOriginalLeafBytesAndScalarBoundaries() throws {
    let first = "cafe\u{301}/\u{301}notes/😀.swift"
    let second = "caf\u{e9}/\u{301}notes/本文.swift"
    let tree = try FileTreeNode.build([first, second].map { ProjectFile(path: $0) })
    let rows = FileTreeNode.visibleRows(tree, expanded: FileTreeNode.ancestors(of: second))
    #expect(rows.map(\.depth) == [0, 0, 1, 2])
    #expect(rows.map(\.isExpanded) == [false, true, true, false])
    #expect(Array(rows[2].node.name.utf8) == Array("\u{301}notes".utf8))
    #expect(Array(rows[2].id.value.utf8) == Array("caf\u{e9}/\u{301}notes".utf8))
    let selected = try #require(rows.first { $0.id.value == second[...] })
    #expect(Array(selected.node.path.utf8) == Array(second.utf8))
    let matching = try FileTreeNode.filteredRows(tree, query: "notes/本文")
    #expect(
        matching.map { Array($0.id.value.utf8) } == [
            Array("caf\u{e9}".utf8), Array("caf\u{e9}/\u{301}notes".utf8), Array(second.utf8),
        ])
}

@Test func treeExpansionDistinguishesCanonicallyEquivalentPathBytes() throws {
    let decomposed = "cafe\u{301}/left/file.swift"
    let composed = "caf\u{e9}/right/file.swift"
    let tree = try FileTreeNode.build([decomposed, composed].map { ProjectFile(path: $0) })
    let rows = FileTreeNode.visibleRows(tree, expanded: FileTreeNode.ancestors(of: composed))
    #expect(Set(rows.map(\.id)).count == rows.count)
    let rowBytes = rows.map { Array($0.id.value.utf8) }

    #expect(rowBytes.contains(Array("cafe\u{301}".utf8)))
    #expect(rowBytes.contains(Array("caf\u{e9}".utf8)))
    #expect(rowBytes.contains(Array("caf\u{e9}/right".utf8)))
    #expect(!rowBytes.contains(Array("cafe\u{301}/left".utf8)))
}

@Test func treeAndSelectionUseTheSameNormalizedSeparators() throws {
    let path = "/src//inner/note/"
    let tree = try FileTreeNode.build([ProjectFile(path: path)])
    let rows = FileTreeNode.visibleRows(tree, expanded: FileTreeNode.ancestors(of: path))
    #expect(rows.map(\.id.value) == ["src", "src/inner", "src/inner/note"])
}

@Test func compressedDirectoryChainsRemainIndividuallyExpandableAfterBranchSplits() throws {
    let paths = [
        "src/core/internal/handlers/action10.swift",
        "src/core/internal/handlers/action2.swift",
        "src/core/internal/models/model.swift",
        "src/core/support/README.md",
        "src/core/internal",
        "src/top.swift",
        "root.swift",
    ]
    let tree = try FileTreeNode.build(paths.map { ProjectFile(path: $0) })
    let matching = try FileTreeNode.filteredRows(tree, query: "src")
    #expect(
        matching.map(\.id.value) == [
            "src", "src/core", "src/core/internal", "src/core/internal/handlers",
            "src/core/internal/handlers/action2.swift", "src/core/internal/handlers/action10.swift",
            "src/core/internal/models", "src/core/internal/models/model.swift",
            "src/core/support", "src/core/support/README.md", "src/top.swift",
        ])
    #expect(matching.map(\.depth) == [0, 1, 2, 3, 4, 4, 3, 4, 2, 3, 1])

    var expanded: ExpandedFileTreePaths = ["src", "src/core", "src/core/internal"]
    var visible = FileTreeNode.visibleRows(tree, expanded: expanded)
    let handlers: Substring = "src/core/internal/handlers"
    let index = try #require(visible.firstIndex { $0.id.value == handlers })
    let didExpand = expanded.insert(handlers)
    #expect(didExpand)
    FileTreeNode.updateExpansion(at: index, expanded: expanded, rows: &visible)
    #expect(visible[index + 1].id.value == "src/core/internal/handlers/action2.swift")
    #expect(visible.map(\.id.value) == FileTreeNode.visibleRows(tree, expanded: expanded).map(\.id.value))
    expanded.remove(handlers)
    FileTreeNode.updateExpansion(at: index, expanded: expanded, rows: &visible)
    #expect(visible[index + 1].id.value == "src/core/internal/models")
}

@Test func fileIndexTracksListingCompletenessEvenWhenPathsDoNotChange() throws {
    let files = [ProjectFile(path: "root/one")]
    let complete = FileListing(files: files, isLimited: false, usesGitIgnore: true)
    let limited = FileListing(files: files, isLimited: true, usesGitIgnore: true)
    let initial = try FileTreeSnapshot(limited, previous: nil)
    #expect(initial.nodes.map(\.id.value) == ["root"])
    #expect(initial.completePaths == nil)
    let promoted = try FileTreeSnapshot(complete, previous: initial)
    #expect(promoted.treeID == initial.treeID)
    #expect(promoted.completePaths == ["root/one"])
    let demoted = try FileTreeSnapshot(limited, previous: promoted)
    #expect(demoted.treeID == promoted.treeID && demoted.completePaths == nil)
}
