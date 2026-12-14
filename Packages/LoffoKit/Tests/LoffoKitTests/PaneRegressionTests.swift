import AVKit
import Combine
import LoffoDiff
import LoffoDomain
import LoffoInfrastructure
import LoffoSyntax
import SwiftUI
import Testing

@testable import LoffoEditorUI
@testable import LoffoFeatures

@MainActor private func waitForPane(_ ready: () -> Bool) async throws {
    for _ in 0..<500 where !ready() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(ready())
}

@Test @MainActor func paneRegressionMediaDoesNotInheritPriorDocumentScrollState() {
    func pane(_ path: String, kind: EditorDestination.Kind = .source) -> EditorPane {
        EditorPane(
            side: true, route: .tab, item: nil,
            destination: EditorDestination(path: path, kind: kind), presentation: nil)
    }
    var first = pane("a.pdf")
    var second = pane("b.pdf")
    first.preview = .pdf(PDFPreview(pages: [], pageCount: 10))
    second.preview = .pdf(PDFPreview(pages: [], pageCount: 12))
    #expect(first.surfaceIdentity != second.surfaceIdentity)
    #expect(pane("a.swift").surfaceIdentity == pane("b.swift").surfaceIdentity)
    #expect(
        pane("a.swift", kind: .changes).surfaceIdentity != pane("b.swift", kind: .changes).surfaceIdentity)
}

@Test @MainActor func paneRegressionScopeAndNavigationBelongToFocusedGroup() async throws {
    let repo = try GitFixture()
    let path = "选中.swift"
    let url = repo.folder.url.appendingPathComponent(path)
    try Data("let baseValue = 1\n".utf8).write(to: url)
    try repo.run(["add", "."])
    try repo.run(["commit", "-qm", "initial"])
    try Data("let indexValue = 2\n".utf8).write(to: url)
    try repo.run(["add", "."])
    try Data("let workValue = 3\n".utf8).write(to: url)
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: repo.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    await model.open(repo.folder.url)
    defer { model.close() }
    model.setDiff(true)
    model.select(path)
    model.setComparisonScope(.unstaged)
    try await waitForPane { model.staging.presentation != nil }
    let index = EditorDestination(path: path, kind: .index(.init(group: .staged, path: Data(path.utf8))))
    model.openEditor(index, toSide: true)
    await model.companionPane.load(index, model: model)
    // FileWatchHub may deliver the initial Git reconciliation while the second group loads.
    // Wait for that independent reader to settle, then assert both exact versions together.
    try await waitForPane { !model.staging.loading }
    #expect(model.staging.error == nil)
    let reopening = model.stagingRowForOpening(path: Data(path.utf8))
    #expect(reopening?.group == .staged)
    #expect(model.focusedPane.scopeLabel == L10n.text("HEAD → Index"))
    let text = try #require(model.focusedPane.presentation?.text)
    #expect(text.contains("baseValue") && text.contains("indexValue") && !text.contains("workValue"))
    let main = model.pane(side: false)
    #expect(main.scopeLabel == L10n.text("Index → Working Tree"))
    let work = try #require(main.presentation?.text)
    #expect(work.contains("indexValue") && work.contains("workValue") && !work.contains("baseValue"))
    model.navigateHunk(1)
    #expect(model.focusedPane.navigation != nil)
    #expect(model.pane(side: false).navigation?.id == main.navigation?.id)
    #expect(!model.canReview)
}

@Test @MainActor func paneRegressionComparisonPublishesAfterDeletionIsKnown() async throws {
    let repo = try GitFixture()
    let path = "Delete.swift"
    let file = repo.folder.url.appendingPathComponent(path)
    try Data("let oldValue = 0\n".utf8).write(to: file)
    try repo.run(["add", "."])
    try repo.run(["commit", "-qm", "initial"])
    try Data("let newValue = 1\n".utf8).write(to: file)
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: repo.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    await model.open(repo.folder.url)
    defer { model.close() }
    model.setDiff(true)
    let target = EditorDestination(path: path, kind: .changes)
    model.openEditor(target, toSide: true)
    try await waitForPane {
        model.repositoryChangesSession.file(atPath: path)?.changeKind == .modified && !model.isRefreshingFiles
    }
    await model.companionPane.load(target, model: model)
    #expect(model.focusedPane.presentation?.text.contains("newValue") == true)
    var published: [FileChangeKind?] = []
    let subscription = model.$comparisonTabRevision.dropFirst().sink { _ in
        published.append(model.repositoryChangesSession.file(atPath: path)?.changeKind)
    }
    defer { subscription.cancel() }
    try FileManager.default.removeItem(at: file)
    model.refreshFiles(immediate: true)
    try await waitForPane { !published.isEmpty && !model.isRefreshingFiles }
    #expect(published.allSatisfy { $0 == .deleted })
    await model.companionPane.load(target, model: model)
    let value = try #require(model.focusedPane.presentation)
    #expect(value.text.contains("oldValue") && !value.text.contains("newValue"))
    #expect(model.focusedPane.failure == nil)
}

@Test @MainActor func paneRegressionHistoryUsesFocusedNestedPathAndActualParent() async throws {
    let repo = try GitFixture()
    let root = repo.folder.url.appendingPathComponent("子目录")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let path = "文档[1].md"
    let file = root.appendingPathComponent(path)
    try Data("rootVersion\n".utf8).write(to: repo.folder.url.appendingPathComponent(path))
    try Data("firstVersion\n".utf8).write(to: file)
    try Data("unrelated\n".utf8).write(to: root.appendingPathComponent("Other.swift"))
    try repo.run(["add", "."])
    try repo.run(["commit", "-qm", "initial"])
    try Data("secondVersion\n".utf8).write(to: file)
    try Data("wrongFile\n".utf8).write(to: repo.folder.url.appendingPathComponent(path))
    try repo.run(["commit", "-qam", "second"])
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: repo.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    await model.open(root)
    defer { model.close() }
    model.select("Other.swift")
    let source = EditorDestination(path: path, kind: .source)
    model.openEditor(source, toSide: true)
    model.setFileHistoryPresented(true)
    try await waitForPane { model.history.count == 2 || model.historyError != nil }
    let latest = try #require(model.history.first)
    #expect(latest.parents.first == model.history.last?.id)
    #expect(latest.repositoryPath == "子目录/" + path)
    #expect(latest.id.count == 40 || latest.id.count == 64)
    let patch = EditorDestination(
        path: try #require(latest.repositoryPath),
        kind: .patch(commit: latest.id, parent: latest.parents.first))
    model.openEditor(patch, toSide: true)
    await model.companionPane.load(patch, model: model)
    let value = try #require(model.focusedPane.presentation)
    #expect(value.text.contains("firstVersion") && value.text.contains("secondVersion"))
    #expect(!value.text.contains("wrongFile") && !value.hunkStarts.isEmpty)
    #expect(model.selected == "Other.swift" && !model.canReview)
}

@Test @MainActor func paneRegressionBackgroundGraphSuspendsAndRestoresReview() async throws {
    let repo = try GitFixture()
    let path = "Review.swift"
    let file = repo.folder.url.appendingPathComponent(path)
    try Data("before\n".utf8).write(to: file)
    try repo.run(["add", "."])
    try repo.run(["commit", "-qm", "first"])
    try Data("current\n".utf8).write(to: file)
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: repo.git), syntax: TreeSyntax(),
        diff: LineDiff(cellBudget: 1, myersDistanceBudget: 0), observer: FileWatchHub())
    await model.open(repo.folder.url)
    defer { model.close() }
    let target = EditorDestination(path: path, kind: .changes)
    model.openEditor(target)
    try await waitForPane { model.presentation?.text.contains("current") == true && !model.isUpdating }
    let bookmark = try #require(model.tabs.current?.splitBookmarks)
    #expect(bookmark.before !== bookmark.after)
    #expect(!bookmark.before.retainsSourceForMapping && !bookmark.after.retainsSourceForMapping)
    model.setGitLogPresented(true)
    let hidden = model.presentation?.id
    try Data("newer\nmore\nchanges\n".utf8).write(to: file)
    let revision = model.comparisonTabRevision
    model.refresh(immediate: true, selectedFileChanged: true)
    model.refreshFiles(immediate: true)
    try await waitForPane { !model.isRefreshingFiles && model.isGitLogPresented }
    #expect(model.presentation?.id == hidden && !model.isUpdating && !model.canReview)
    #expect(model.comparisonTabRevision == revision)
    model.placeGraph(toSide: true)
    try await waitForPane { model.presentation?.text.contains("newer") == true && !model.isUpdating }
    #expect(model.tabs.current?.splitBookmarks === bookmark)
    #expect(model.presentation?.diff?.isCoarse == true && !model.canReview)
}

@MainActor private final class FullVideoPool: VideoPreviewProviding {
    var active = VideoPreviewLimits.maximumActiveSessions - 1
    var opened = 0
    var rejected = 0
    func open(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> VideoPreviewPlayback {
        guard active < VideoPreviewLimits.maximumActiveSessions else {
            rejected += 1
            throw WorkspaceFailure.unavailable("Video session limit")
        }
        active += 1
        opened += 1
        return VideoPreviewPlayback(
            releaseAsset: { [weak self] in
                await Task.yield()
                await self?.release()
            }, player: AVPlayer())
    }
    private func release() { active -= 1 }
}

@Test @MainActor func paneRegressionVideoReloadReturnsLastSlotBeforeOpeningReplacement() async throws {
    let folder = try TemporaryFolder()
    let file = folder.url.appendingPathComponent("clip.mp4")
    try Data("first".utf8).write(to: file)
    let pool = FullVideoPool()
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub(), videoPreviewProvider: pool)
    await model.open(folder.url)
    defer { model.close() }
    let video = EditorDestination(path: "clip.mp4", kind: .source)
    model.openEditor(video, toSide: true)
    let worker = Task { await model.companionPane.load(video, model: model) }
    defer { worker.cancel() }
    try await waitForPane { pool.opened == 1 }
    try Data("replacement".utf8).write(to: file, options: .atomic)
    try await waitForPane { pool.opened > 1 || pool.rejected > 0 }
    #expect(pool.rejected == 0 && model.focusedPane.failure == nil)
    worker.cancel()
    await worker.value
    try await waitForPane { pool.active == VideoPreviewLimits.maximumActiveSessions - 1 }
}

@Test @MainActor func paneRegressionLineHistoryObservesOnlyTheDisplayedSnapshot() async throws {
    let source = "let flag = \"🪶\"\nlet 测试 = 2\nlet third = 3"
    let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/source.swift"), version: 1, text: source)
    let bookmark = EditorReadingSession(retainsSourceForMapping: false)
    let visible = EditorReadingSession(tabBookmark: bookmark)
    let host = NSHostingView(
        rootView: CodeEditor(
            presentation: CodePresentation(reading: snapshot), readingSession: visible))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
        styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func editor(_ view: NSView) -> NSTextView? {
        if let view = view as? NSTextView { return view }
        for subview in view.subviews {
            if let value = editor(subview) { return value }
        }
        return nil
    }
    try await waitForPane {
        host.layoutSubtreeIfNeeded()
        return editor(host)?.string == source
    }
    let text = try #require(editor(host))
    text.setSelectedRange((source as NSString).range(of: "测试"))
    #expect(bookmark.selectedLine(contentID: snapshot.content.id) == 2)
    text.setSelectedRange((source as NSString).range(of: "let third"))
    #expect(bookmark.selectedLine(contentID: snapshot.content.id) == 3)
    #expect(bookmark.selectedLine(contentID: UUID()) == nil)
    window.contentView = nil
    #expect(bookmark.selectedLine(contentID: snapshot.content.id) == nil)
}

@Test @MainActor func paneRegressionReusingEditorRetiresTextAndRestoresTheRightBookmark() async throws {
    let first = TextSnapshot(
        url: URL(fileURLWithPath: "/first.swift"), version: 1,
        text: (0..<500).map { "let first_\($0) = 0" }.joined(separator: "\n"))
    let second = TextSnapshot(url: URL(fileURLWithPath: "/second.swift"), version: 2, text: "other\n")
    let a = EditorReadingSession(retainsSourceForMapping: false)
    let b = EditorReadingSession(retainsSourceForMapping: false)
    let host = NSHostingView(
        rootView: CodeEditor(presentation: CodePresentation(reading: first), readingSession: a))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 600, height: 300),
        styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func editor(_ view: NSView) -> NSTextView? {
        if let text = view as? NSTextView { return text }
        return view.subviews.lazy.compactMap(editor).first
    }
    try await waitForPane {
        host.layoutSubtreeIfNeeded()
        return editor(host)?.string == first.text
    }
    let text = try #require(editor(host))
    let scroll = try #require(text.enclosingScrollView)
    let selection = (first.text as NSString).range(of: "first_124")
    text.setSelectedRange(selection)
    EditorSurface.scrollDocument(in: scroll, to: CGPoint(x: 0, y: 2100))
    let top = scroll.contentView.bounds.minY
    try #require(top > 0)
    host.rootView = CodeEditor(presentation: nil, readingSession: b)
    try await waitForPane {
        host.layoutSubtreeIfNeeded()
        return text.string.isEmpty
    }
    #expect(editor(host) === text)
    #expect(text.selectedRange() == NSRange() && scroll.contentView.bounds.minY == 0)
    #expect(a.selectedLine(contentID: first.content.id) == nil && a.position?.text == nil)
    host.rootView = CodeEditor(presentation: CodePresentation(reading: second), readingSession: b)
    try await waitForPane {
        host.layoutSubtreeIfNeeded()
        return text.string == second.text
    }
    #expect(text.selectedRange() == NSRange())
    text.setSelectedRange(NSRange(location: 1, length: 2))
    host.rootView = CodeEditor(presentation: CodePresentation(reading: first), readingSession: a)
    try await waitForPane {
        host.layoutSubtreeIfNeeded()
        return text.string == first.text
    }
    #expect(text.selectedRange() == selection)
    #expect(abs(scroll.contentView.bounds.minY - top) < 1)
    #expect(a.selectedLine(contentID: first.content.id) == 125)
    #expect(b.selectedLine(contentID: second.content.id) == nil)
    #expect(b.position?.selection == NSRange(location: 1, length: 2))
}
