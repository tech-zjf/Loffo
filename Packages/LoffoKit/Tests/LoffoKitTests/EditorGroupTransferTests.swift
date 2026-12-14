import Foundation
import LoffoDiff
import LoffoInfrastructure
import LoffoSyntax
import Testing

@testable import LoffoFeatures

@MainActor struct EditorGroupTransferTests {
    private let left = EditorDestination(path: "left.txt", kind: .source)
    private let right = EditorDestination(path: "right.txt", kind: .source)

    private func open(_ repo: GitFixture) async throws -> WorkspaceModel {
        for item in [left, right] {
            try Data(item.path.utf8).write(to: repo.folder.url.appendingPathComponent(item.path))
        }
        try repo.run(["add", "."])
        try repo.run(["commit", "-qm", "base"])
        let model = WorkspaceModel(
            workspace: LocalWorkspace(gitExecutable: repo.git), syntax: TreeSyntax(), diff: LineDiff(),
            observer: FileWatchHub())
        await model.open(repo.folder.url)
        return model
    }

    @Test func splitOnlyAtTheEdgesOfAnUnsplitGroup() {
        for x in [CGFloat(0), 5, 40, 80, 100] {
            for side in [true, false] {
                #expect(
                    EditorDropZone.resolve(x: x, width: 100, tab: false, side: side, split: true) == .group)
            }
            #expect(EditorDropZone.resolve(x: x, width: 100, tab: true, side: false, split: false) == .group)
        }
        #expect(EditorDropZone.resolve(x: 5, width: 100, tab: false, side: false, split: false) == .leading)
        #expect(EditorDropZone.resolve(x: 40, width: 100, tab: false, side: false, split: false) == .group)
        #expect(EditorDropZone.resolve(x: 90, width: 100, tab: false, side: false, split: false) == .trailing)
    }

    @Test(arguments: [true, false])
    func lastSideTabRevealsItsBackgroundGraph(move: Bool) async throws {
        let repo = try GitFixture()
        let model = try await open(repo)
        defer { model.close() }
        model.openEditor(left)
        model.setDiff(true)
        model.setGitLogPresented(true)
        model.placeGraph(toSide: true)
        model.openEditor(right, toSide: true)
        model.sideLeads = true
        try #require(model.historyTab == .background)
        if move {
            model.dropEditor(.tab(right, side: true), side: false)
            #expect(model.tabs.active == right && model.selected == right.path)
            #expect(!model.focusesSideEditor)
        } else {
            model.closeEditor(right, side: true)
            #expect(model.focusesSideEditor)
        }
        #expect(model.sideTabs.active == nil && model.graphVisible(side: true))
        #expect(model.hasSideGroup && model.sideLeads)
        model.setGitLogPresented(false)
        #expect(!model.hasSideGroup && !model.sideLeads)
    }

    @Test func movingLastMainTabKeepsTheWholeDestinationAndItsBookmarks() async throws {
        let repo = try GitFixture()
        let model = try await open(repo)
        defer { model.close() }
        model.openEditor(left)
        model.openEditor(right, toSide: true)
        let leftMark = try #require(model.tabs.current?.bookmark)
        let rightMark = try #require(model.sideTabs.current?.bookmark)
        model.sideLeads = true
        model.dropEditor(.tab(left, side: false), side: true, before: right)
        #expect(!model.hasSideGroup && !model.sideLeads && !model.focusesSideEditor)
        #expect(model.tabs.items.map(\.id) == [left, right])
        #expect(model.tabs.current?.bookmark === leftMark && model.tabs.items.last?.bookmark === rightMark)
        #expect(model.selected == left.path && model.tabs.active == left)
    }

    @Test func closingLastMainTabPromotesSideGraphWithoutLosingDocuments() async throws {
        let repo = try GitFixture()
        let model = try await open(repo)
        defer { model.close() }
        let changes = EditorDestination(path: left.path, kind: .changes)
        model.openEditor(changes)
        model.openEditor(right, toSide: true)
        model.setGitLogPresented(true)
        try #require(model.graphVisible(side: true))
        model.closeEditor(changes, side: false)
        #expect(!model.hasSideGroup && model.graphVisible(side: false))
        #expect(model.tabs.active == right)
        model.setGitLogPresented(false)
        #expect(model.selected == right.path)
    }

    @Test func splittingOnlyDocumentMakesTwoIndependentPanes() async throws {
        let repo = try GitFixture()
        let model = try await open(repo)
        defer { model.close() }
        model.openEditor(left)
        model.dropEditor(.tab(left, side: false), side: true)
        #expect(model.tabs.active == left && model.sideTabs.active == left)
        #expect(model.tabs.current?.bookmark !== model.sideTabs.current?.bookmark)
        model.sideLeads = true
        model.dropEditor(.tab(left, side: true), side: false)
        #expect(!model.hasSideGroup && !model.sideLeads && !model.focusesSideEditor)
        #expect(model.tabs.items.count == 1 && model.selected == left.path)
    }

    @Test func movingLastMainTabRestoresItsGraphThenClosingGraphPromotesTheSide() async throws {
        let repo = try GitFixture()
        let model = try await open(repo)
        defer { model.close() }
        let changes = EditorDestination(path: left.path, kind: .changes)
        model.openEditor(changes)
        model.setGitLogPresented(true)
        model.openEditor(changes)
        model.openEditor(right, toSide: true)
        try #require(model.historyTab == .background && !model.graphOnSide)
        model.dropEditor(.tab(changes, side: false), side: true)
        #expect(model.graphVisible(side: false) && model.tabs.items.isEmpty)
        #expect(model.focusesSideEditor && model.sideTabs.active == changes)
        model.setGitLogPresented(false)
        #expect(!model.hasSideGroup && !model.focusesSideEditor)
        #expect(model.tabs.items.map(\.id) == [right, changes])
        #expect(model.selected == changes.path && model.showsDiff)
    }

    @Test func movingOnlyGraphToExistingSideDoesNotLeaveAnEmptyMainGroup() async throws {
        let repo = try GitFixture()
        let model = try await open(repo)
        defer { model.close() }
        model.setDiff(true)
        model.setGitLogPresented(true)
        model.openEditor(right, toSide: true)
        if let active = model.tabs.active { model.closeEditor(active, side: false) }
        try #require(model.graphVisible(side: false) && model.hasSideGroup)
        model.dropEditor(.graph, side: true)
        #expect(model.graphVisible(side: false) && !model.hasSideGroup)
        #expect(model.tabs.active == right)
        model.setGitLogPresented(false)
        #expect(model.selected == right.path)
    }
}
