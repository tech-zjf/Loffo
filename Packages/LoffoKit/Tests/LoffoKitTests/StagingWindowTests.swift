import Foundation
import LoffoDiff
import LoffoDomain
import LoffoProcessing
import LoffoSyntax
import Testing

@testable import LoffoFeatures
@testable import LoffoInfrastructure

private actor TabStagingReader: WorkspaceStagingReading {
    private(set) var reads = 0
    let alwaysStale: Bool

    init(alwaysStale: Bool) {
        self.alwaysStale = alwaysStale
    }

    func stagingSnapshot(in opened: OpenedWorkspaceRoot) async throws -> StagingSnapshot {
        reads += 1
        if reads == 1 { throw WorkspaceFailure.stagingChanged }
        let version = StagingSnapshot.Version(
            opened: opened, worktree: opened, gitDirectory: opened, commonDirectory: opened,
            prefix: Data(), revision: "fixed", branch: nil, index: nil, generation: UInt64(reads))
        let listing = StagingListing(records: [.untracked(path: Data("file".utf8))], hasFilteredPaths: false)
        return StagingSnapshot(version: version, listing: listing)
    }

    func stagingComparison(_ scope: StagingScope, record: StagingRecord, in snapshot: StagingSnapshot)
        async throws -> ComparisonInput
    {
        #expect(scope == .unstaged && record == .untracked(path: Data("file".utf8)))
        if alwaysStale || snapshot.version.generation == 2 { throw WorkspaceFailure.stagingChanged }
        return ComparisonInput(before: "", after: "new", label: "Index", revision: nil)
    }
}

@Test(arguments: [false, true]) @MainActor
func stagingTabRetriesInvalidatedSnapshotsWithinTheSessionLimit(alwaysStale: Bool) async throws {
    let reader = TabStagingReader(alwaysStale: alwaysStale)
    let session = StagingSession(reader: reader, diff: LineDiff(), admission: WorkAdmission())
    let root = OpenedWorkspaceRoot(url: URL(fileURLWithPath: "/"), identity: nil)
    let row = StagingRow.ID(group: .untracked, path: Data("file".utf8))
    do {
        let input = try await session.comparisonForTab(row, in: root)
        #expect(!alwaysStale && input.after == "new")
    } catch WorkspaceFailure.stagingChanged {
        #expect(alwaysStale)
    }
    let reads = await reader.reads
    #expect(reads == 3)
}

@MainActor private func waitForStagingSnapshot(
    _ message: String, _ condition: () -> Bool
) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    try #require(condition(), Comment(rawValue: message))
}

@Test @MainActor func stagingFileOpenKeepsWorkingScopeAfterUntrackedAndExternalStage() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let partial = "双版本.swift"
    let untracked = "新增.txt"
    let file = root.appendingPathComponent(partial)
    try Data("base\n".utf8).write(to: file)
    try fixture.run(["add", "--", partial])
    try fixture.run(["commit", "-m", "baseline"])
    try Data("index\n".utf8).write(to: file)
    try fixture.run(["add", "--", partial])
    try Data("worktree\n".utf8).write(to: file)
    try Data("new\n".utf8).write(to: root.appendingPathComponent(untracked))
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: fixture.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    defer { model.close() }
    await model.open(root)
    model.setDiff(true)
    model.setComparisonScope(.unstaged)
    let stage = model.staging
    try await waitForStagingSnapshot("Initial working scope") {
        stage.presentation?.text.contains("worktree") == true
    }
    let newFile = try #require(stage.rowForOpening(path: stage.rows.rawPath(untracked)))
    stage.selectFile(newFile)
    try await waitForStagingSnapshot("Untracked file is a working-tree comparison") {
        stage.selection?.group == .untracked && stage.presentation?.text.contains("new") == true
    }
    #expect(model.comparisonScope == .unstaged)
    let id = try #require(stage.rowForOpening(path: stage.rows.rawPath(partial)))
    #expect(id.group == .unstaged)
    #expect(stage.rows.searchResult(partial, group: .untracked) == id)
    stage.selectFile(id)
    try await waitForStagingSnapshot("Open the working version of a partially staged file") {
        stage.presentation?.text.contains("worktree") == true
            && stage.presentation?.text.contains("base") == false
    }
    try fixture.run(["add", "--", partial, untracked])
    try await waitForStagingSnapshot("An external add leaves the working scope empty") {
        !stage.loading && stage.selection == nil && stage.presentation == nil
            && stage.error == nil && stage.rows.sections[.staged]?.count == 2
    }
    #expect(model.comparisonScope == .unstaged)
    model.setComparisonScope(.staged)
    try await waitForStagingSnapshot("Staged comparisons remain available") {
        stage.selection?.group == .staged && stage.presentation != nil
    }
    let staged = try #require(stage.rowForOpening(path: stage.rows.rawPath(partial)))
    stage.selectFile(staged)
    try fixture.run(["restore", "--staged", "--", partial, untracked])
    try await waitForStagingSnapshot("External unstaging must not open the working tree") {
        !stage.loading && stage.selection == nil && stage.presentation == nil
            && stage.error == nil && stage.rows.sections[.staged] == nil
    }
    #expect(model.comparisonScope == .staged)
}

@Test @MainActor func stagingComparisonTabsResolveDeletionAndUntrackedReplacementByRowID() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let folder = root.appendingPathComponent("子目录")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = "保留 文本.txt"
    let file = folder.appendingPathComponent(path)
    let relative = "子目录/" + path
    try Data("committed\n".utf8).write(to: file)
    try fixture.run(["add", "--", relative])
    try fixture.run(["commit", "-m", "original"])
    try fixture.run(["rm", "--cached", "--", relative])
    try Data("replacement\n".utf8).write(to: file)
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: fixture.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    defer { model.close() }
    await model.open(folder)
    model.setDiff(true)
    model.setComparisonScope(.staged)
    let stage = model.staging
    try await waitForStagingSnapshot("Staged deletion in the opened subdirectory") {
        !model.isRefreshingFiles && stage.presentation?.text.contains("committed") == true
    }
    let row = try #require(stage.rows.files.first)
    #expect(stage.rows.files.count == 1 && row.statusLabel == "S+U")
    let deleted = try #require(row.rowsByGroup[.staged])
    let added = try #require(row.rowsByGroup[.untracked])
    #expect(added.path == Data(relative.utf8) && added.path == deleted.path)
    #expect(stage.rowForOpening(path: row.id) == deleted)
    let staged = try await model.tabComparison(EditorDestination(path: path, kind: .index(deleted)))
    #expect(staged.text.contains("committed") && !staged.text.contains("replacement"))
    model.setComparisonScope(.unstaged)
    try await waitForStagingSnapshot("Replacement uses the working-tree side") {
        stage.selection == added && stage.presentation?.text.contains("replacement") == true
    }
    #expect(stage.rowForOpening(path: row.id) == added)
    let working = try await model.tabComparison(EditorDestination(path: path, kind: .index(added)))
    #expect(working.text.contains("replacement") && !working.text.contains("committed"))
    try fixture.run(["add", "--", relative])
    do {
        _ = try await model.tabComparison(EditorDestination(path: path, kind: .index(added)))
        Issue.record("An obsolete untracked row must not bind to the remaining staged record")
    } catch WorkspaceFailure.stagingChanged {
        // The path still exists, but the requested comparison has gone away.
    }
}

@Test @MainActor func stagingWindowDistinguishesScopeAndFollowsExternalIndexAndDiskChanges() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let file = root.appendingPathComponent("example.swift")
    func write(_ value: String) throws { try Data(value.utf8).write(to: file) }
    try write("base\n")
    try fixture.run(["add", "example.swift"])
    try fixture.run(["commit", "-m", "base"])
    try write("index\n")
    try fixture.run(["add", "example.swift"])
    try write("base\n")
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: fixture.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    defer { model.close() }
    await model.open(root)
    model.setDiff(true)
    model.select("example.swift")
    let stage = model.staging
    func waitFor(_ description: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), Comment(rawValue: description + " — " + (stage.error ?? "no error")))
    }
    try await waitFor("Review clean") { !model.isRefreshingFiles && model.changedFiles.isEmpty }
    model.setStagingPresented(true)
    try await waitFor("initial staged diff") { stage.presentation?.diff != nil }
    let staged = try #require(stage.rows.sections[.staged]?.first?.id)
    let unstaged = try #require(stage.rows.sections[.unstaged]?.first?.id)
    #expect(staged.path == unstaged.path && staged != unstaged)
    #expect(model.quickOpenListing?.files.map(\.path) == ["example.swift"])
    #expect(stage.rows.searchResult("example.swift", group: .unstaged) == unstaged)
    func sides() -> [String]? {
        guard let lines = stage.presentation?.diff?.lines else { return nil }
        return lines.filter { $0.kind != .context }.map(\.text)
    }
    let original = try #require(sides())
    #expect(original.joined().contains("base") && original.joined().contains("index"))
    stage.select(unstaged)
    stage.select(staged)
    stage.select(unstaged)
    try await waitFor("last selection wins") { sides() == original.reversed() }
    #expect(!model.canReview)
    model.setSideBySideEnabled(true)
    try await waitFor("split diff") { stage.presentation?.sideBySide?.after.text.contains("base") == true }
    try write("outside editor\n")
    try await waitFor("watch working file") { stage.presentation?.text.contains("outside editor") == true }
    try fixture.run(["add", "example.swift"])
    try await waitFor("follow index") {
        stage.selection == staged && stage.rows.sections[.unstaged] == nil
            && stage.presentation?.text.contains("outside editor") == true
    }
    stage.navigate(1)
    #expect(stage.navigation?.line != nil)
    model.setStagingPresented(false)
    try await waitFor("restore review") { model.presentation?.text.contains("outside editor") == true }
    #expect(stage.selection == nil && stage.presentation == nil && stage.navigation == nil)
    #expect(model.selected == "example.swift")
    model.setStagingPresented(true)
    model.setDiff(false)
    #expect(!stage.active && stage.selection == nil)
}

@Test @MainActor func twoWindowsCanReadOppositeScopesAndCloseIndependently() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let file = root.appendingPathComponent("notes")
    try Data("committed\n".utf8).write(to: file)
    try fixture.run(["add", "notes"])
    try fixture.run(["commit", "-m", "base"])
    try Data("index\n".utf8).write(to: file)
    try fixture.run(["add", "notes"])
    try Data("worktree\n".utf8).write(to: file)
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let watch = FileWatchHub()
    func window() -> WorkspaceModel {
        WorkspaceModel(workspace: workspace, syntax: TreeSyntax(), diff: LineDiff(), observer: watch)
    }
    let reviewer = window()
    let editor = window()
    defer {
        reviewer.close()
        editor.close()
    }
    for model in [reviewer, editor] {
        await model.open(root)
        model.setDiff(true)
    }
    func until(_ description: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let diagnostics = [
            description,
            "reviewer refreshing=\(reviewer.isRefreshingFiles)",
            "editor refreshing=\(editor.isRefreshingFiles)",
            "reviewer error=\(reviewer.error ?? "none")",
            "editor error=\(editor.error ?? "none")",
            "reviewer staging=\(reviewer.staging.error ?? "none")",
            "editor staging=\(editor.staging.error ?? "none")",
        ].joined(separator: "; ")
        try #require(condition(), Comment(rawValue: diagnostics))
    }
    try await until("initial file scans") { !editor.isRefreshingFiles && !reviewer.isRefreshingFiles }
    reviewer.setStagingPresented(true)
    editor.setStagingPresented(true)
    let first = reviewer.staging
    let second = editor.staging
    try await until("initial staged presentations") {
        first.presentation != nil && second.presentation != nil
    }
    let unstaged = try #require(second.rows.sections[.unstaged]?.first?.id)
    second.select(unstaged)
    try await until("unstaged presentation") { second.presentation?.text.contains("worktree") == true }
    #expect(first.selection?.group == .staged && first.presentation?.text.contains("worktree") == false)
    try Data("simultaneous observer\n".utf8).write(to: file)
    try await until("both windows observe external edit") {
        first.presentation?.text.contains("committed") == true
            && second.presentation?.text.contains("simultaneous observer") == true
    }
    reviewer.close()
    try Data("surviving window\n".utf8).write(to: file)
    try await until("surviving window observes next edit") {
        second.presentation?.text.contains("surviving window") == true
    }
    #expect(first.presentation == nil && !first.active && second.selection == unstaged)
}
