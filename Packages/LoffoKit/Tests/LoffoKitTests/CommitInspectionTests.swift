import Foundation
import LoffoDiff
import LoffoDomain
import LoffoInfrastructure
import LoffoSyntax
import Testing

@testable import LoffoFeatures

@Test func inspectorComparesTwoIndependentTipsWithoutChangingCheckout() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let file = "分支对比 [a].swift"
    let url = root.appendingPathComponent(file)
    try Data("base\n".utf8).write(to: url)
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-qm", "base"])
    try fixture.run(["branch", "-M", "main"])
    try fixture.run(["switch", "-c", "feature"])
    try Data("feature\n".utf8).write(to: url)
    try fixture.run(["commit", "-qam", "feature"])
    try fixture.run(["switch", "main"])
    try Data("main\n".utf8).write(to: url)
    try Data("unrelated\n".utf8).write(to: root.appendingPathComponent("another.txt"))
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-qm", "main"])
    try Data("working\n".utf8).write(to: url)
    let service = LocalWorkspace(gitExecutable: fixture.git)
    let page = try await service.repositoryHistory(in: root, revision: nil, offset: 0, limit: 30)
    let base = try #require(page.commits.first { $0.subject == "feature" })
    let tip = try #require(page.commits.first { $0.subject == "main" })
    #expect(!tip.parents.contains(base.id))
    let details = try await service.compareCommits(in: root, from: base.id, to: tip.id)
    #expect(Set(details.files.map(\.path)) == [file, "another.txt"])
    #expect(details.message == tip.subject)
    #expect(details.files.first(where: { $0.path == "another.txt" })?.added == 1)
    let reverse = try await service.compareCommits(in: root, from: tip.id, to: base.id)
    #expect(reverse.files.first(where: { $0.path == "another.txt" })?.removed == 1)
    // Patch destinations persist two immutable endpoint IDs, as in EditorPaneSession.
    let endpoint = FileCommit(id: tip.id, subject: "", parents: [base.id])
    let patch = try await service.commitPatch(in: root, commit: endpoint, parent: base.id, path: file)
    #expect(patch.contains("-feature\n+main\n"))
    #expect(!patch.contains("working") && !patch.contains("another.txt"))
    #expect(try await service.branch(in: root) == "main")
    #expect(try String(contentsOf: url, encoding: .utf8) == "working\n")
    await #expect(throws: WorkspaceFailure.self) {
        try await service.inspectCommit(in: root, commit: tip, parent: base.id)
    }
    for invalid in ["HEAD", "", tip.id, "--all", String(repeating: "z", count: 40)] {
        await #expect(throws: WorkspaceFailure.self) {
            try await service.compareCommits(in: root, from: invalid, to: tip.id)
        }
    }
}

@Test func inspectorUsesCommittedObjectsAndTheChosenMergeParent() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let path = "改动 [x]\t.swift"
    let file = root.appendingPathComponent(path)
    try "base\n".write(to: file, atomically: true, encoding: .utf8)
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-qm", "root"])
    try fixture.run(["branch", "-M", "main"])
    try fixture.run(["switch", "-c", "topic"])
    try "topic\n".write(to: file, atomically: true, encoding: .utf8)
    try fixture.run(["commit", "-qam", "topic"])
    try fixture.run(["switch", "main"])
    try Data([0, 1, 0, 2]).write(to: root.appendingPathComponent("image.bin"))
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-qm", "binary"])
    try fixture.run(["merge", "--no-ff", "-m", "merge topic", "topic"])
    try "dirty\n".write(to: file, atomically: true, encoding: .utf8)
    let page = try await workspace.repositoryHistory(in: root, revision: nil, offset: 0, limit: 20)
    let merge = try #require(page.commits.first { $0.subject == "merge topic" })
    try #require(merge.parents.count == 2)
    let first = try await workspace.inspectCommit(in: root, commit: merge, parent: merge.parents[0])
    #expect(first.files.map(\.path) == [path])
    #expect(first.files.first?.added == 1 && first.files.first?.removed == 1)
    #expect(first.author.contains("Loffo Test") && first.message == "merge topic")
    let other = try await workspace.inspectCommit(in: root, commit: merge, parent: merge.parents[1])
    #expect(other.files.map(\.path) == ["image.bin"] && other.files.first?.added == nil)
    let patch = try await workspace.commitPatch(in: root, commit: merge, parent: merge.parents[0], path: path)
    #expect(patch.contains("-base\n+topic\n") && !patch.contains("dirty"))
    let display = try CommitPatchPresentation.make(patch)
    #expect(display.rows?.contains { $0.line?.kind == .added && $0.line?.newNumber == 1 } == true)
    let oldest = try #require(page.commits.first { $0.parents.isEmpty })
    let initial = try await workspace.inspectCommit(in: root, commit: oldest, parent: nil)
    #expect(initial.files.first?.added == 1 && initial.files.first?.removed == 0)
}

@Test func inspectorCountsUnprefixedBlankContextLines() async throws {
    let repo = try GitFixture()
    let root = repo.folder.url
    let name = "example.swift"
    let url = root.appendingPathComponent(name)
    try repo.run(["config", "diff.suppressBlankEmpty", "true"])
    try Data("line 1\n\n\nbefore\n".utf8).write(to: url)
    try repo.run(["add", "."])
    try repo.run(["commit", "-qm", "before"])
    try Data("line 1\n\n\nafter\n".utf8).write(to: url)
    try repo.run(["commit", "-qam", "after"])
    let git = LocalWorkspace(gitExecutable: repo.git)
    let commits = try await git.history(in: root, path: name)
    let target = try #require(commits.first)
    let patch = try await git.commitPatch(in: root, commit: target, parent: target.parents.first, path: name)
    let presentation = try CommitPatchPresentation.make(patch)
    let rows = try #require(presentation.rows)
    #expect(presentation.text.utf8.elementsEqual(patch.utf8))
    #expect(rows.first { $0.line?.kind == .removed }?.line?.oldNumber == 4)
    #expect(rows.first { $0.line?.kind == .added }?.line?.newNumber == 4)
}

@Test func graphSeparatesIncomingAndOutgoingUsingTheConfiguredUpstream() async throws {
    let fixture = try GitFixture()
    try fixture.run(["commit", "--allow-empty", "-qm", "common"])
    try fixture.run(["branch", "-M", "topic"])
    try fixture.run(["switch", "-c", "server"])
    try fixture.run(["commit", "--allow-empty", "-qm", "incoming"])
    try fixture.run(["update-ref", "refs/remotes/origin/review", "HEAD"])
    try fixture.run(["remote", "add", "origin", "."])
    try fixture.run(["switch", "topic"])
    try fixture.run(["branch", "--set-upstream-to", "origin/review"])
    try fixture.run(["commit", "--allow-empty", "-qm", "outgoing"])
    let service = LocalWorkspace(gitExecutable: fixture.git)
    func page(_ direction: TrackingDirection?) async throws -> RepositoryHistoryPage {
        try await service.repositoryHistory(
            in: fixture.folder.url, revision: nil, offset: 0, limit: 10,
            filter: RepositoryHistoryFilter(direction: direction))
    }
    let all = try await page(nil)
    #expect(all.tracking?.name == "origin/review" && all.tracking?.ahead == 1 && all.tracking?.behind == 1)
    let incoming = try await page(.incoming)
    let outgoing = try await page(.outgoing)
    #expect(incoming.commits.map(\.subject) == ["incoming"])
    #expect(outgoing.commits.map(\.subject) == ["outgoing"])
    try fixture.run(["switch", "--detach"])
    let detached = try await page(nil)
    #expect(detached.tracking == nil)
}

@Test func graphCarriesExclusiveAncestryAcrossPagesAndStopsAtCommonParents() throws {
    var graph = CommitGraphLayout(head: "local", upstream: "remote")
    try graph.append([
        FileCommit(id: "other", subject: "", parents: ["base"]),
        FileCommit(id: "remote", subject: "", parents: ["incoming", "base"]),
    ])
    try graph.append([
        FileCommit(id: "local", subject: "", parents: ["base"]),
        FileCommit(id: "incoming", subject: "", parents: ["base"]), FileCommit(id: "base", subject: ""),
    ])
    #expect(graph.rows["local"]?.direction == .outgoing)
    #expect(graph.rows["remote"]?.direction == .incoming)
    #expect(graph.rows["incoming"]?.direction == .incoming)
    #expect(graph.rows["base"]?.direction == nil && graph.rows["other"]?.direction == nil)
}

@Test func shallowBoundaryIsNotComparedAgainstAnEmptyTree() async throws {
    let repo = try GitFixture()
    let root = repo.folder.url
    try Data("original".utf8).write(to: root.appendingPathComponent("untouched"))
    try repo.run(["add", "."])
    try repo.run(["commit", "-qm", "root"])
    try repo.run(["commit", "--allow-empty", "-qm", "boundary"])
    let clone = try TemporaryFolder()
    try repo.run(["clone", "-q", "--depth=1", root.absoluteString, clone.url.path])
    let service = LocalWorkspace(gitExecutable: repo.git)
    let page = try await service.repositoryHistory(in: clone.url, revision: nil, offset: 0, limit: 10)
    let boundary = try #require(page.commits.first)
    #expect(page.commits.count == 1)
    let missing = "The parent of this commit is unavailable in this history."
    await #expect {
        try await service.inspectCommit(in: clone.url, commit: boundary, parent: nil)
    } throws: { $0.localizedDescription == missing }
    await #expect {
        try await service.commitPatch(in: clone.url, commit: boundary, parent: nil, path: "untouched")
    } throws: { $0.localizedDescription == missing }
}

@Test func historicalPatchSelectsOnlyTheExactFileAcrossTreeReplacements() async throws {
    let repo = try GitFixture()
    let root = repo.folder.url
    let path = "module[1]*"
    let module = root.appendingPathComponent(path)
    try Data("plain\n".utf8).write(to: module)
    try repo.run(["add", "."])
    try repo.run(["commit", "-qm", "file"])
    try FileManager.default.removeItem(at: module)
    try FileManager.default.createDirectory(at: module, withIntermediateDirectories: true)
    try Data("nested\n".utf8).write(to: module.appendingPathComponent("prior"))
    try repo.run(["add", "-A"])
    try repo.run(["commit", "-qm", "tree"])
    try repo.run(["revert", "--no-edit", "HEAD"])
    let service = LocalWorkspace(gitExecutable: repo.git)
    let page = try await service.repositoryHistory(in: root, revision: nil, offset: 0, limit: 10)
    for commit in page.commits.prefix(2) {
        let patch = try await service.commitPatch(
            in: root, commit: commit, parent: commit.parents.first, path: path)
        #expect(patch.contains("plain") && !patch.contains("prior") && !patch.contains("nested"))
        let child = try await service.commitPatch(
            in: root, commit: commit, parent: commit.parents.first, path: path + "/prior")
        #expect(child.contains("nested") && !child.contains("plain"))
    }
}

@Test func unicodeReferenceIdentitySurvivesFilteringAndPaging() async throws {
    let repo = try GitFixture()
    try repo.run(["commit", "--allow-empty", "-qm", "first"])
    try repo.run(["commit", "--allow-empty", "-qm", "second"])
    let names = ["refs/heads/caf\u{e9}", "refs/heads/cafe\u{301}"]
    // A packed ref store can preserve both names even on normalization-insensitive APFS.
    var packed = Data("# pack-refs with: sorted\n".utf8)
    for (name, target) in zip(names.reversed(), ["HEAD", "HEAD^"]) {
        let oid = try repo.runCapture(["rev-parse", target]).dropLast()
        packed.append(contentsOf: oid)
        packed.append(contentsOf: (" " + name + "\n").utf8)
    }
    try packed.write(to: repo.folder.url.appendingPathComponent(".git/packed-refs"))
    let service = LocalWorkspace(gitExecutable: repo.git)
    let a = RepositoryHistoryFilter(referenceName: names[0])
    let b = RepositoryHistoryFilter(referenceName: names[1])
    #expect(a != b)
    let first = try await service.repositoryHistory(
        in: repo.folder.url, revision: nil, offset: 0, limit: 1, filter: a)
    let second = try await service.repositoryHistory(
        in: repo.folder.url, revision: nil, offset: 0, limit: 1, filter: b)
    #expect(first.commits.first?.subject == "first" && second.commits.first?.subject == "second")
    #expect(first.revision != second.revision)
    #expect(Set(first.references.filter { $0.name == names[0] }.map(\.id)).count == 2)
}

@Test func limitedReferenceSnapshotRetainsCurrentBranchAndUpstream() async throws {
    let repo = try GitFixture()
    try repo.run(["commit", "--allow-empty", "-qm", "common"])
    try repo.run(["branch", "-M", "topic"])
    try repo.run(["remote", "add", "origin", "."])
    try repo.run(["update-ref", "refs/remotes/origin/topic", "HEAD"])
    try repo.run(["branch", "--set-upstream-to", "origin/topic"])
    let commands = (0..<205).map { "create refs/heads/a\($0) HEAD\n" }.joined()
    try repo.runInput(["update-ref", "--stdin"], data: Data(commands.utf8))
    try repo.run(["commit", "--allow-empty", "-qm", "outgoing"])
    let service = LocalWorkspace(gitExecutable: repo.git)
    let all = try await service.repositoryHistory(in: repo.folder.url, revision: nil, offset: 0, limit: 2)
    #expect(all.referencesAreLimited && all.references.count == RepositoryHistoryPage.maximumReferenceCount)
    #expect(all.references.first?.matches(all.headReference) == true)
    #expect(all.references.prefix(2).contains { $0.matches("refs/remotes/origin/topic") })
    #expect(all.tracking?.ahead == 1 && all.tracking?.behind == 0)
    let outgoing = try await service.repositoryHistory(
        in: repo.folder.url, revision: nil, offset: 0, limit: 2, filter: .init(direction: .outgoing))
    #expect(outgoing.commits.map(\.subject) == ["outgoing"])
}

@Test func patchRowsMatchTextStorageAndCopyRawTerminators() throws {
    let maximumLine = String(repeating: "a", count: 20_000) + "\n"
    #expect(try CommitPatchPresentation.make(maximumLine).text == maximumLine)
    for body in ["+示例\n", "+示例\r\n", "+示例", "+\n\n"] {
        let patch = "@@ -1 +1 @@\n" + body
        let value = try CommitPatchPresentation.make(patch)
        let rows = try #require(value.rows)
        let offsets = UnifiedProjection.rowOffsets(rows, check: {})
        #expect(value.text == rows.map(\.text).joined())
        #expect(offsets.last == value.text.utf16.count)
        #expect(
            UnifiedProjection.copy(
                range: NSRange(location: 0, length: value.text.utf16.count), rows: rows, lineStarts: offsets
            ).utf8.elementsEqual(patch.utf8))
    }
}

@Test @MainActor func unicodePathsPreserveIdentityFromGitTreeThroughPatchAndReview() async throws {
    let repo = try GitFixture()
    let names = ["caf\u{e9}.swift", "cafe\u{301}.swift"]
    try repo.run(["config", "core.precomposeUnicode", "false"])
    try repo.run(["config", "core.ignoreCase", "false"])
    for (i, name) in names.enumerated() {
        let file = repo.folder.url.appendingPathComponent("blob")
        try Data("let value = \(i)\n".utf8).write(to: file)
        let oid = String(decoding: try repo.runCapture(["hash-object", "-w", "blob"]), as: UTF8.self)
            .trimmingCharacters(in: .newlines)
        // Populate the real Git index directly so both spellings survive a normalizing volume.
        try repo.runInput(
            ["update-index", "-z", "--index-info"], data: Data("100644 \(oid)\t\(name)\0".utf8))
    }
    try repo.run(["commit", "-qm", "Unicode names"])
    // Normalization can rewrite argv even for literal pathspecs. Do not allow this to
    // select the other blob when following a spelling obtained from the tree.
    try repo.run(["config", "core.precomposeUnicode", "true"])
    let git = LocalWorkspace(gitExecutable: repo.git)
    let history = try await git.repositoryHistory(in: repo.folder.url, revision: nil, offset: 0, limit: 1)
    let commit = try #require(history.commits.first)
    let details = try await git.inspectCommit(in: repo.folder.url, commit: commit, parent: nil)
    #expect(Set(details.files.map(\.id)) == Set(names.map { Data($0.utf8) }))
    let session = RepositoryChangesSession()
    for (i, name) in names.enumerated() {
        let file = try #require(details.files.first { $0.id == Data(name.utf8) })
        let patch = try await git.commitPatch(
            in: repo.folder.url, commit: commit, parent: nil, path: file.path)
        #expect(patch.contains("+let value = \(i)") && !patch.contains("+let value = \(1-i)"))
        let baseline = try await git.baseline(in: repo.folder.url, path: file.path, workingText: "dirty\n")
        #expect(baseline.before == "let value = \(i)\n")
        session.publish(
            FileListing(
                files: [ProjectFile(path: file.path, changeKind: .modified)], isLimited: false,
                usesGitIgnore: true), filesChanged: true)
        #expect(!session.isReviewed(file.path))
        session.markReviewed(path: file.path, head: commit.id, content: 1)
        #expect(!session.isReviewed(names[1 - i]))
    }
}

@Test @MainActor func graphRevalidatesShallowBoundaryWhenResumingTab() async throws {
    let seed = try GitFixture()
    for i in 1...4 { try seed.run(["commit", "--allow-empty", "-qm", "commit \(i)"]) }
    let clone = try TemporaryFolder()
    try seed.run(["clone", "--depth=1", seed.folder.url.absoluteString, clone.url.path])
    let service = LocalWorkspace(gitExecutable: seed.git)
    let before = try await service.repositoryHistory(in: clone.url, revision: nil, offset: 0, limit: 30)
    let model = WorkspaceModel(
        workspace: service, syntax: TreeSyntax(), diff: LineDiff(), observer: FileWatchHub())
    defer { model.close() }
    await model.open(clone.url)
    model.setDiff(true)
    model.setGitLogPresented(true)
    for _ in 0..<300 where model.repositoryHistory.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try #require(model.repositoryHistory.count == 1)
    model.showDocumentTab()
    try seed.run(["-C", clone.url.path, "fetch", "--deepen=2", "origin"])
    await #expect(throws: WorkspaceFailure.self) {
        try await service.repositoryHistory(in: clone.url, revision: before.revision, offset: 1, limit: 30)
    }
    model.setGitLogPresented(true)
    for _ in 0..<300 where model.repositoryHistory.count != 3 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.repositoryHistory.count == 3)
}
