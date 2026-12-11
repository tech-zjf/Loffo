import AppKit
import LoffoDiff
import LoffoDomain
import LoffoInfrastructure
import LoffoProcessing
import LoffoSyntax
import SwiftUI
import Testing

@testable import LoffoEditorUI
@testable import LoffoFeatures

@Test @MainActor func editorPreviewReplacesOnlyTheUnpinnedTab() throws {
    var tabs = EditorTabs()
    let first = EditorDestination(path: "Sources/first.swift", kind: .source)
    let second = EditorDestination(path: "Tests/first.swift", kind: .source)
    let patch = EditorDestination(path: first.path, kind: .patch(commit: "oid", parent: "base"))
    tabs.open(first)
    tabs.open(second)
    #expect(tabs.items.map(\.id) == [second])
    tabs.pin(second)
    tabs.open(first)
    let bookmark = try #require(tabs.current?.bookmark)
    #expect(!bookmark.retainsSourceForMapping)
    tabs.open(second)
    tabs.open(first)
    #expect(tabs.current?.bookmark === bookmark)
    tabs.open(patch)
    #expect(tabs.items.map(\.id) == [second, patch])
    tabs.close(patch)
    #expect(tabs.active == second)
    tabs.close(second)
    #expect(tabs.active == nil)
    let decomposed = EditorDestination(path: "e\u{301}", kind: .source)
    let composed = EditorDestination(path: "\u{e9}", kind: .source)
    #expect(Set([decomposed, composed]).count == 2)
}

@Test @MainActor func nativeEditorCountFollowsVisibleGroupsAndSplitTracksExternalSaves() async throws {
    let folder = try TemporaryFolder()
    let probe = ProcessInfo.processInfo.environment["LOFFO_TAB_MEMORY"]
    let pins = probe != "preview"
    let pathCount = probe == nil ? 12 : 64
    func source(_ index: Int) -> String {
        let header = "let index = \(index)\n"
        guard probe != nil else { return header }
        return header
            + (0..<1024).map { "let sample_\($0) = \($0) // representative Swift source line" }.joined(
                separator: "\n")
    }
    let paths = (0..<pathCount).map { "file-\($0).swift" }
    for (index, path) in paths.enumerated() {
        try Data(source(index).utf8).write(to: folder.url.appendingPathComponent(path))
    }
    let admission = WorkAdmission()
    let syntax = SyntaxPool(admission: admission)
    let snapshots = PreviewCache()
    let workspace = LocalWorkspace(gitExecutable: nil)
    let observation = FileWatchHub()
    let indices = EditorContentIndexCache(admission: admission)
    let readAdmission = WorkAdmission(maximumJobs: 4, maximumBytes: 4)
    func makeHost(_ root: URL) async -> (WorkspaceModel, NSHostingView<WorkspaceView>, NSWindow) {
        let model = WorkspaceModel(
            workspace: workspace, syntax: syntax, diff: LineDiff(), observer: observation,
            previews: snapshots,
            appReadAdmission: readAdmission, processingAdmission: admission, editorContentIndexCache: indices)
        await model.open(root)
        let host = NSHostingView(rootView: WorkspaceView(model: model))
        let window = EditorHostWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 660),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        return (model, host, window)
    }
    let (model, host, window) = await makeHost(folder.url)
    let fiveWindows = probe != nil && ProcessInfo.processInfo.environment["LOFFO_TAB_WINDOWS"] == "5"
    var companions: [(TemporaryFolder, WorkspaceModel, NSHostingView<WorkspaceView>, NSWindow)] = []
    if fiveWindows {
        for number in 1...4 {
            let project = try TemporaryFolder()
            let name = "Companion.swift"
            try Data(source(-number).utf8).write(to: project.url.appendingPathComponent(name))
            let (other, surface, pane) = await makeHost(project.url)
            other.select(name)
            companions.append((project, other, surface, pane))
        }
    }
    defer {
        model.close()
        window.close()
        for (_, other, _, pane) in companions {
            other.close()
            pane.close()
        }
    }
    func editors(_ view: NSView) -> [NSTextView] {
        (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(editors)
    }
    func ready(_ text: String) async throws {
        for _ in 0..<260 {
            host.layoutSubtreeIfNeeded()
            if editors(host).contains(where: { $0.string == text }) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Missing visible editor for \(text.prefix(80))")
    }
    func sample(_ mode: String, _ visited: Int) throws {
        let count = companions.reduce(editors(host).count) { $0 + editors($1.2).count }
        try sampleFootprint(
            mode, visited: visited,
            tabs: model.tabs.items.count + model.sideTabs.items.count + companions.count,
            editors: count, windows: companions.count + 1, cacheBytes: snapshots.bytes)
    }
    var timings: [Double] = []
    for (index, path) in paths.enumerated() {
        let expected = source(index)
        let start = ProcessInfo.processInfo.systemUptime
        let tab = EditorDestination(path: path, kind: .source)
        model.openEditor(tab)
        try await ready(expected)
        timings.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        if pins { model.tabs.pin(tab) }
        if let probe, [1, 8, 32, 64].contains(index + 1) {
            try await Task.sleep(for: .milliseconds(300))
            try sample(probe, index + 1)
        }
    }
    #expect(model.tabs.items.count == (pins ? pathCount : 1) && editors(host).count == 1)
    let first = EditorDestination(path: paths[0], kind: .source)
    model.openEditor(first, toSide: true)
    try await ready(source(0))
    #expect(editors(host).count == 2 && model.selected == paths.last)
    if let probe {
        try await Task.sleep(for: .milliseconds(300))
        try sample(probe, pathCount)
    }
    let left = try #require(editors(host).first { $0.string == source(pathCount - 1) })
    let right = try #require(editors(host).first { $0.string == source(0) })
    try #require(window.makeFirstResponder(left))
    #expect(!model.focusesSideEditor)
    try #require(window.makeFirstResponder(right))
    #expect(model.focusesSideEditor)
    let changed = "let updated = true\n"
    try Data(changed.utf8).write(to: folder.url.appendingPathComponent(first.path), options: .atomic)
    try await ready(changed)
    model.closeSideEditor()
    try await ready(source(pathCount - 1))
    #expect(editors(host).count == 1)
    if let probe {
        func record(_ values: [Double], _ visit: String) {
            let ordered = values.sorted()
            func percentile(_ fraction: Double) -> Int {
                Int(ordered[Int(ceil(fraction * Double(values.count))) - 1].rounded())
            }
            print(
                "TAB_SWITCH mode=\(probe) windows=\(companions.count+1) visit=\(visit) count=\(ordered.count) p50ms=\(percentile(0.50)) p95ms=\(percentile(0.95)) p99ms=\(percentile(0.99))"
            )
        }
        record(timings, "first")
        timings.removeAll()
        for index in (pathCount - 9)..<(pathCount - 1) {
            let expected = source(index)
            let start = ProcessInfo.processInfo.systemUptime
            model.openEditor(EditorDestination(path: paths[index], kind: .source))
            try await ready(expected)
            timings.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        record(timings, "revisit")
    }
    model.close()
    #expect(model.tabs.items.isEmpty && model.sideTabs.items.isEmpty)
}

/// A native test window with deterministic foreground lifecycle, including on locked CI hosts.
@MainActor private final class EditorHostWindow: NSWindow {
    override var occlusionState: NSWindow.OcclusionState { [.visible] }
}

private func sampleFootprint(
    _ mode: String, visited: Int, tabs: Int, editors: Int, windows: Int, cacheBytes: Int
) throws {
    var usage = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
    }
    try #require(result == 0)
    print(
        "TAB_MEMORY mode=\(mode) visited=\(visited) tabs=\(tabs) editors=\(editors) windows=\(windows) physicalBytes=\(usage.ri_phys_footprint) cacheBytes=\(cacheBytes) cpuTicks=\(usage.ri_user_time + usage.ri_system_time)"
    )
}

@Test @MainActor func graphFileOpensAFullHeightPatchAndDoubleClickKeepsIt() async throws {
    if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
    let repo = try GitFixture()
    let path = "Review.swift"
    let file = repo.folder.url.appendingPathComponent(path)
    try Data("let original = 1\n".utf8).write(to: file)
    try repo.run(["add", "."])
    try repo.run(["commit", "-qm", "initial"])
    try Data("let committed = 2\n".utf8).write(to: file)
    try repo.run(["commit", "-qam", "second"])
    try Data("let workingCopy = 3\n".utf8).write(to: file)
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: repo.git), syntax: TreeSyntax(),
        diff: LineDiff(), observer: FileWatchHub())
    await model.open(repo.folder.url)
    model.setDiff(true)
    let host = NSHostingView(rootView: WorkspaceView(model: model).environment(\.accessibilityEnabled, true))
    let window = EditorHostWindow(
        contentRect: NSRect(x: 40, y: 40, width: 1200, height: 710),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer {
        window.close()
        model.close()
    }
    _ = await Task.detached {
        var windows: CFTypeRef?
        return AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows)
    }.value
    func control(_ id: String) async throws -> AnyObject {
        for _ in 0..<200 {
            host.layoutSubtreeIfNeeded()
            var stack = host.accessibilityChildren() ?? []
            var found = Set<ObjectIdentifier>()
            while let next = stack.popLast() {
                let element = next as AnyObject
                guard found.insert(ObjectIdentifier(element)).inserted else { continue }
                if element.accessibilityIdentifier?() == id { return element }
                stack.append(contentsOf: element.accessibilityChildren?() ?? [])
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NSError(domain: "Missing accessibility control: " + id, code: 1)
    }
    model.setGitLogPresented(true)
    for _ in 0..<200 where model.repositoryHistory.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    let commit = try #require(model.repositoryHistory.first)
    try #require(try await control("commit-" + commit.id).accessibilityPerformPress?() == true)
    try #require(try await control("commit-file-" + path).accessibilityPerformPress?() == true)
    let tab = EditorDestination(path: path, kind: .patch(commit: commit.id, parent: commit.parents.first))
    #expect(model.tabs.active == tab && model.historyTab == .background && !model.canReview)
    func patch(_ view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, text.string.contains("+let committed = 2") { return text }
        for child in view.subviews { if let text = patch(child) { return text } }
        return nil
    }
    for _ in 0..<200 where patch(host) == nil { try await Task.sleep(for: .milliseconds(10)) }
    let text = try #require(patch(host))
    #expect(!text.string.contains("workingCopy"))
    #expect((text.enclosingScrollView?.bounds.height ?? 0) > 500)
    let button = try await control("tab-" + path)
    let frame = try #require(button.accessibilityFrame?())
    let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
    for count in 1...2 {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: count, clickCount: count, pressure: 1))
            window.sendEvent(event)
        }
    }
    for _ in 0..<30 where model.tabs.current?.pinned != true { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.tabs.current?.pinned == true)
    model.openEditor(EditorDestination(path: path, kind: .source))
    #expect(model.tabs.items.first?.id == tab && model.tabs.items.count == 2)
    model.setGitLogPresented(true)
    #expect(model.inspectedGraphCommit?.id == commit.id && model.inspectedParent == commit.parents.first)
    _ = try await control("commit-file-" + path)
}

@Test @MainActor func companionRecoversAfterParentDirectoryIsRecreated() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let parent = root.appendingPathComponent("nested")
    let file = parent.appendingPathComponent("right.swift")
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    try Data("first\n".utf8).write(to: file)
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: fixture.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    defer { model.close() }
    await model.open(root)
    let reader = try #require(model.sideReader())
    var displayed: String?
    let reading = Task {
        await reader.read("nested/right.swift") { content in
            switch content {
            case .text(let value): displayed = value.text
            case .error: displayed = nil
            case .media: break
            }
        }
    }
    defer { reading.cancel() }
    for _ in 0..<300 where displayed == nil { try await Task.sleep(for: .milliseconds(10)) }
    try #require(displayed == "first\n")
    try FileManager.default.removeItem(at: parent)
    for _ in 0..<300 where displayed != nil || model.monitoringAvailable {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(displayed == nil && !model.monitoringAvailable)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    try Data("restored\n".utf8).write(to: file)
    for _ in 0..<600 where displayed != "restored\n" || !model.monitoringAvailable {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(displayed == "restored\n" && model.monitoringAvailable)
}

@Test @MainActor func foregroundStagingOwnsPathAfterHistoricalPatch() async throws {
    let repo = try GitFixture()
    let root = repo.folder.url
    try Data("base\n".utf8).write(to: root.appendingPathComponent("history.swift"))
    try repo.run(["add", "."])
    try repo.run(["commit", "-qm", "base"])
    let service = LocalWorkspace(gitExecutable: repo.git)
    let history = try await service.repositoryHistory(in: root, revision: nil, offset: 0, limit: 1)
    let commit = try #require(history.commits.first)
    try Data("staged\n".utf8).write(to: root.appendingPathComponent("stage.swift"))
    try repo.run(["add", "stage.swift"])
    let model = WorkspaceModel(
        workspace: service, syntax: TreeSyntax(), diff: LineDiff(), observer: FileWatchHub())
    defer { model.close() }
    await model.open(root)
    model.setDiff(true)
    model.openEditor(EditorDestination(path: "history.swift", kind: .patch(commit: commit.id, parent: nil)))
    #expect(model.focusedDocumentPath == "history.swift")
    model.setComparisonScope(.staged)
    for _ in 0..<300 where model.staging.presentation?.diff == nil {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.staging.presentation?.diff != nil && model.focusedDocumentPath == "stage.swift")
    #expect(!model.showingHistoricalPatch)
    model.setComparisonScope(nil)
    #expect(model.showingHistoricalPatch && model.focusedDocumentPath == "history.swift")
}

@Test @MainActor func groupDropsKeepBookmarksOrderAndGitScope() async throws {
    let repo = try GitFixture()
    let file = repo.folder.url.appendingPathComponent("Review.swift")
    try Data("let base = 1\n".utf8).write(to: file)
    try Data("let otherBase = 1\n".utf8).write(to: repo.folder.url.appendingPathComponent("Other.swift"))
    try repo.run(["add", "."])
    try repo.run(["commit", "-qm", "base"])
    try Data("let inIndex = 2\n".utf8).write(to: file)
    try repo.run(["add", "."])
    try Data("let working = 3\n".utf8).write(to: file)
    try Data("let otherWorking = 3\n".utf8).write(to: repo.folder.url.appendingPathComponent("Other.swift"))
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: repo.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    await model.open(repo.folder.url)
    defer { model.close() }
    model.setDiff(true)
    let live = EditorDestination(path: "Review.swift", kind: .source)
    model.openEditor(live)
    let work = EditorDestination(path: live.path, kind: .changes)
    model.dropEditor(.file(work), side: true)
    #expect(model.sideTabs.active == work && model.sideTabs.current?.pinned == true)
    let review = try await model.tabComparison(work)
    #expect(review.text.contains("let base") && review.text.contains("let working"))
    let staged = EditorDestination(path: "Other.swift", kind: .changes)
    model.dropEditor(.file(staged), side: true, before: work)
    #expect(model.sideTabs.items.map(\.id) == [staged, work])
    let mark = try #require(model.sideTabs.current?.bookmark)
    model.dropEditor(.tab(staged, side: true), side: false, before: live)
    #expect(model.tabs.items.map(\.id) == [staged, live])
    #expect(model.tabs.current?.bookmark === mark && model.sideTabs.active == work)
    model.dropEditor(.tab(staged, side: false), side: true, copy: true)
    #expect(model.sideTabs.current?.bookmark !== mark && model.tabs.current?.bookmark === mark)
    model.dropEditor(.tab(staged, side: true), side: true, before: work)
    #expect(model.sideTabs.items.map(\.id) == [staged, work])
}

@Test @MainActor func graphPlacementKeepsTheOtherGroupAndRejectsForeignDrags() async throws {
    let repo = try GitFixture()
    try Data("example".utf8).write(to: repo.folder.url.appendingPathComponent("file.txt"))
    try repo.run(["add", "."])
    try repo.run(["commit", "-qm", "fixture"])
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: repo.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    await model.open(repo.folder.url)
    defer { model.close() }
    model.setDiff(true)
    let doc = EditorDestination(path: "file.txt", kind: .source)
    model.setGitLogPresented(true)
    model.dropEditor(.graph, side: true)
    model.dropEditor(.file(doc), side: false)
    #expect(model.graphVisible(side: true) && model.tabs.active == doc && !model.focusesSideEditor)
    model.placeGraph(toSide: false)
    #expect(model.graphVisible(side: false) && !model.hasSideGroup)
    let other = EditorDragSession()
    _ = model.editorDrag.begin(.file(doc))
    _ = other.begin(.file(doc))
    let key = try #require(other.pending?.0)
    #expect(model.editorDrag.take(Data(key.uuidString.utf8)) == nil)
    #expect(other.take(Data(key.uuidString.utf8)) != nil)
    #expect(other.take(Data(key.uuidString.utf8)) == nil)
}

@Test @MainActor func horizontalTabsRevealSelectionAndKeepRowHeightOnResize() async throws {
    func strip(_ active: Int) -> some View {
        HorizontalTabViewport(selection: active) {
            HStack(spacing: 0) {
                ForEach(0..<8) { i in
                    Text("Tab \(i)").frame(width: 120, height: 27)
                        .background { if active == i { SelectedTabMarker() } }
                }
            }.fixedSize()
        }
    }
    let host = NSHostingView(rootView: strip(0))
    let window = EditorHostWindow(
        contentRect: NSRect(x: 0, y: 0, width: 380, height: 32),
        styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func scroll(_ view: NSView) -> NSScrollView? {
        if let view = view as? NSScrollView { return view }
        for child in view.subviews { if let found = scroll(child) { return found } }
        return nil
    }
    var found: NSScrollView?
    for _ in 0..<100 where found == nil {
        host.layoutSubtreeIfNeeded()
        found = scroll(host)
        try await Task.sleep(for: .milliseconds(10))
    }
    let scroller = try #require(found)
    host.rootView = strip(7)
    for _ in 0..<100 where scroller.contentView.bounds.maxX < 959 {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(scroller.contentView.bounds.maxX >= 959)
    #expect(scroller.contentView.bounds.height >= 27)
    #expect(scroller.horizontalScroller?.isHidden == false)
    window.setContentSize(NSSize(width: 193, height: 32))
    host.rootView = strip(1)
    for _ in 0..<100 where scroller.contentView.bounds.minX > 120 {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(scroller.contentView.bounds.minX <= 120 && scroller.contentView.bounds.maxX >= 240)
    #expect(scroller.contentView.bounds.height >= 27)
}
