import Foundation
import LoffoDiff
import LoffoDomain
import LoffoSyntax
import Testing

@testable import LoffoFeatures
@testable import LoffoInfrastructure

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
