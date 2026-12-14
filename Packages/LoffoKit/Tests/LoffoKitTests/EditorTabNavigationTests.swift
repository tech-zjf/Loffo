import Foundation
import LoffoDiff
import LoffoInfrastructure
import LoffoSyntax
import Testing

@testable import LoffoFeatures

@MainActor struct EditorTabNavigationTests {
    private let first = EditorDestination(path: "first.txt", kind: .changes)
    private let last = EditorDestination(path: "last.txt", kind: .changes)

    private func open(_ repo: GitFixture) async -> WorkspaceModel {
        let model = WorkspaceModel(
            workspace: LocalWorkspace(gitExecutable: repo.git), syntax: TreeSyntax(), diff: LineDiff(),
            observer: FileWatchHub())
        await model.open(repo.folder.url)
        return model
    }

    private func repository() throws -> GitFixture {
        let repo = try GitFixture()
        for path in [first.path, last.path] {
            try Data(path.utf8).write(to: repo.folder.url.appendingPathComponent(path))
        }
        try repo.run(["add", "."])
        try repo.run(["commit", "-qm", "base"])
        return repo
    }

    @Test func repeatedShortcutsWrapAcrossGraphWithoutReplacingThePreview() async throws {
        let repo = try repository()
        let model = await open(repo)
        defer { model.close() }
        model.openEditor(first)
        model.tabs.pin(first)
        model.openEditor(last)
        let preview = try #require(model.tabs.current?.bookmark)
        model.setGitLogPresented(true)
        let cycle = try #require(model.tabCycleAction)
        cycle(.previous)
        #expect(model.tabs.active == last && model.historyTab == .background)
        cycle(.previous)
        #expect(model.tabs.active == first)
        cycle(.previous)
        #expect(model.graphVisible(side: false))
        cycle(.next)
        #expect(model.tabs.active == first && model.historyTab == .background)
        cycle(.next)
        #expect(model.tabs.current?.bookmark === preview && model.tabs.current?.pinned == false)
        cycle(.next)
        #expect(model.graphVisible(side: false))
        #expect(model.tabs.items.map(\.id) == [first, last])
    }

    @Test func emptyAndSingleTabsDisableTheCommandsButStagingCanEnterTheStrip() async throws {
        let repo = try repository()
        let model = await open(repo)
        defer { model.close() }
        #expect(model.tabCycleAction == nil)
        model.openEditor(first)
        #expect(model.tabCycleAction == nil)
        model.setComparisonScope(.staged)
        try #require(model.staging.active)
        let cycle = try #require(model.tabCycleAction)
        cycle(.next)
        #expect(!model.staging.active && model.tabs.active == first)
        model.tabs.pin(first)
        model.openEditor(last)
        model.setComparisonScope(.unstaged)
        cycle(.next)
        #expect(!model.staging.active && model.tabs.active == first)
        model.setComparisonScope(.staged)
        cycle(.previous)
        #expect(!model.staging.active && model.tabs.active == last)
        model.close()
        cycle(.next)
        #expect(model.tabs.items.isEmpty && model.tabCycleAction == nil)
    }

    @Test func commandsResolveTheFocusedPaneAtInvocationAndStayInTheirScene() async throws {
        let repo = try repository()
        let model = await open(repo)
        let other = await open(repo)
        defer {
            other.close()
            model.close()
        }
        for scene in [model, other] {
            scene.openEditor(first)
            scene.tabs.pin(first)
            scene.openEditor(last)
        }
        let cycle = try #require(model.tabCycleAction)
        let otherCycle = try #require(other.tabCycleAction)
        let source = EditorDestination(path: first.path, kind: .source)
        model.openEditor(source, toSide: true)
        model.sideLeads = true
        #expect(model.tabCycleAction == nil)
        cycle(.previous)
        #expect(model.sideTabs.active == source && model.tabs.active == last)
        model.setGitLogPresented(true)
        try #require(model.graphVisible(side: true))
        cycle(.next)
        #expect(model.focusesSideEditor && model.sideTabs.active == source && model.historyTab == .background)
        cycle(.previous)
        #expect(model.graphVisible(side: true) && model.sideLeads)
        model.openEditor(last)
        cycle(.next)
        #expect(model.tabs.active == first && model.graphVisible(side: true))
        #expect(!model.focusesSideEditor && other.tabs.active == last)
        model.closeSideEditor()
        cycle(.previous)
        otherCycle(.next)
        #expect(model.tabs.active == last && other.tabs.active == first)
    }
}
