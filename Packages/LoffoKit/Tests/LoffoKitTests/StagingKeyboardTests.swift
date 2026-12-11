import AppKit
import LoffoDesignSystem
import LoffoDiff
import LoffoInfrastructure
import LoffoProcessing
import LoffoSyntax
import SwiftUI
import Testing

@testable import LoffoFeatures

@MainActor private func waitForStaging(_ message: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(8)
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
    try #require(condition(), Comment(rawValue: message))
}

@MainActor private func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants)
}

@MainActor private struct StagingKeyboardFixture {
    let git: GitFixture
    let model: WorkspaceModel
    let processingAdmission = WorkAdmission(maximumJobs: 1, maximumBytes: 32 * 1_024 * 1_024)
    let quickOpenAdmissionBytes = 32 * 1_024 * 1_024
    let partial = "RepositoryChangesCoordinatorSession.swift"
    let stagedOnly = "RepositoryStagedOnly.swift"
    let others = (0..<32).map { String(format: "RepositoryHistory%02dCoordinatorSession.swift", $0) }

    init() throws {
        git = try GitFixture()
        let file = git.folder.url.appendingPathComponent(partial)
        try Data("let base = 0\n".utf8).write(to: file)
        try git.run(["add", "--", partial])
        try git.run(["commit", "-m", "baseline"])
        try Data("let staged = true\n".utf8).write(
            to: git.folder.url.appendingPathComponent(stagedOnly))
        try git.run(["add", "--", stagedOnly])
        try Data("let staged = 1\n".utf8).write(to: file)
        try git.run(["add", "--", partial])
        try Data("let working = 2\n".utf8).write(to: file)
        for (index, path) in others.enumerated() {
            try Data("let value = \(index)\n".utf8).write(to: git.folder.url.appendingPathComponent(path))
        }
        model = WorkspaceModel(
            workspace: LocalWorkspace(gitExecutable: git.git), syntax: TreeSyntax(), diff: LineDiff(),
            observer: FileWatchHub(), processingAdmission: processingAdmission)
    }

    func open() async throws {
        await model.open(git.folder.url)
        model.setDiff(true)
        try await waitForStaging("Review listing") { !model.isRefreshingFiles && !model.changedFiles.isEmpty }
        model.setStagingPresented(true)
        try await waitForStaging("Initial staged comparison") {
            model.staging.selection?.group == .staged && model.staging.presentation?.diff != nil
        }
    }
}

@Test @MainActor func stagingChangesListUsesOnePathAndKeepsSelectionAcrossComparisonScopes() async throws {
    let fixture = try StagingKeyboardFixture()
    let model = fixture.model
    defer { model.close() }
    try await fixture.open()

    let stage = model.staging
    #expect(
        stage.rows.files.enumerated().allSatisfy {
            stage.rows.filePositions[$0.element.id] == $0.offset
        })
    let rows = stage.rows.files.filter { $0.path == fixture.partial }
    let row = try #require(rows.first)
    #expect(rows.count == 1)
    #expect(row.rowsByGroup[.staged] != nil)
    #expect(row.rowsByGroup[.unstaged] != nil)
    #expect(row.statusLabel == "S+U")
    let untracked = try #require(stage.rows.files.first { $0.rowsByGroup[.untracked] != nil })
    #expect(untracked.statusLabel.isEmpty)

    let stagedOnlyRow = try #require(stage.rows.searchResult(fixture.stagedOnly, group: .staged))
    stage.select(stagedOnlyRow)
    try await waitForStaging("Staged-only file is selected before changing scope") {
        stage.selection == stagedOnlyRow && stage.presentation?.diff != nil
    }
    model.setComparisonScope(.unstaged)
    try await waitForStaging("Scope change selects the nearest file available in that scope") {
        stage.selection?.group == .unstaged
            && stage.rows.files.filter { $0.path == fixture.partial }.count == 1
            && stage.presentation?.text.contains("let working = 2") == true
    }
    model.setComparisonScope(.staged)
    try await waitForStaging("HEAD to index comparison keeps the same selected path") {
        stage.selection?.group == .staged
            && stage.rows.files.filter { $0.path == fixture.partial }.count == 1
            && stage.presentation?.text.contains("let staged = 1") == true
    }
    model.setComparisonScope(nil)
    #expect(!stage.active)
}

@Test @MainActor func stagingRetainsChoiceDuringRefreshAndFindsTheNeighborOfARemovedFile() async throws {
    let fixture = try StagingKeyboardFixture()
    let stage = fixture.model.staging
    defer { fixture.model.close() }
    try await fixture.open()
    let paths = fixture.others
    let row = try #require(stage.rows.searchResult(paths[28], group: .untracked))
    let searchable = stage.rows.searchableFiles
    stage.invalidate()
    stage.select(row)
    #expect(stage.selection == row && stage.presentation == nil && stage.loading)
    stage.refresh(explicit: true)
    try await waitForStaging("Newly selected path should survive refresh") {
        stage.selection == row && stage.presentation?.text.contains("let value = 28") == true
    }
    #expect(stage.rows.searchableFiles === searchable)
    // One external batch also removes earlier rows, shifting all surviving indices.
    for index in [2, 3, 27, 28, 29] {
        try FileManager.default.removeItem(at: fixture.git.folder.url.appendingPathComponent(paths[index]))
    }
    try await waitForStaging("Stay in the section at the nearest surviving successor") {
        stage.selection == stage.rows.searchResult(paths[30], group: .untracked)
            && stage.presentation?.text.contains("let value = 30") == true
    }
    #expect(stage.rows.searchableFiles !== searchable)
    for index in [30, 31] {
        try FileManager.default.removeItem(at: fixture.git.folder.url.appendingPathComponent(paths[index]))
    }
    try await waitForStaging("Removing the end of a group selects its last predecessor") {
        stage.selection == stage.rows.searchResult(paths[26], group: .untracked)
            && stage.presentation?.text.contains("let value = 26") == true
    }
}

@Test @MainActor func stagingKeyboardOpensBothVersionsOfALongPathAndRevealsAnOffscreenSelection() async throws
{
    _ = NSApplication.shared
    let fixture = try StagingKeyboardFixture()
    let model = fixture.model
    let stage = model.staging
    let host = NSHostingView(rootView: WorkspaceView(model: model))
    let window = NSWindow(
        contentRect: NSRect(x: 40, y: 40, width: 720, height: 540),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer {
        model.close()
        window.close()
    }
    try await fixture.open()
    try await waitForStaging("First comparison in native text") {
        descendants(host).compactMap { $0 as? NSTextView }.contains {
            $0.accessibilityLabel() == "Staged, \(fixture.partial)"
                && $0.string.contains("let base = 0") && $0.string.contains("let staged = 1")
        }
    }
    host.layoutSubtreeIfNeeded()
    let sidebar = try #require(
        descendants(host).compactMap { $0 as? NSScrollView }.first {
            $0.bounds.width > 100 && $0.bounds.width < 240 && $0.bounds.height > 200
        })
    let clip = sidebar.contentView
    let start = clip.convert(
        CGPoint(x: 60, y: clip.bounds.minY + 4 + LoffoMetrics.changesRow / 2), to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(
            NSEvent.mouseEvent(
                with: type, location: start, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
        window.sendEvent(event)
    }
    func key(_ text: String, _ code: UInt16) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        window.sendEvent(event)
    }
    func inspectPath(_ path: String) async throws {
        try key("i", 34)
        try await waitForStaging("Full path for focused row \(path)") {
            window.childWindows?.contains { $0.isVisible && $0.accessibilityTitle() == path }
                == true
        }
        try key("\u{1b}", 53)
        try await waitForStaging("Dismiss full path") {
            window.childWindows?.contains { $0.isVisible } != true
        }
    }
    try await inspectPath(fixture.partial)
    model.setComparisonScope(.unstaged)
    try await waitForStaging("Switch to the working-tree version of the same file") {
        stage.selection?.path == Data(fixture.partial.utf8)
            && stage.selection?.group == .unstaged
            && stage.presentation?.text.contains("let working = 2") == true
    }
    try await inspectPath(fixture.partial)
    model.setComparisonScope(.staged)
    try await waitForStaging("Switch back to the HEAD-to-index version") {
        stage.selection?.group == .staged && stage.presentation?.text.contains("let base = 0") == true
    }
    for _ in 0..<25 {
        try key("\u{F701}", 125)
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(clip.bounds.minY > 0 && stage.selection?.group == .staged)
    try await inspectPath(fixture.others[24])
    try key("\r", 36)
    try await waitForStaging("Open the row reached across the lower viewport edge") {
        stage.presentation?.text.contains("let value = 24") == true
    }
    try FileManager.default.removeItem(at: fixture.git.folder.url.appendingPathComponent(fixture.others[24]))
    // Exercise the same reveal callback as AppKit on a headless test host.
    model.setVisible(true)
    try await waitForStaging("Restore selection after the focused row disappears") {
        stage.presentation?.text.contains("let value = 25") == true
    }
    try await inspectPath(fixture.others[25])
    let path = try #require(fixture.others.last)
    let last = try #require(stage.rows.searchResult(path, group: .untracked))
    // Hold the shared projection budget so neither the index nor a broad-prefix search can finish
    // between Return and the exact-path replacement. This keeps the pending-submission race under
    // test without making its outcome depend on machine load or earlier suite activity.
    let quickOpenGate = try await fixture.processingAdmission.acquire(
        bytes: fixture.quickOpenAdmissionBytes)
    let shortcut = try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "p", charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35))
    try #require(window.performKeyEquivalent(with: shortcut))
    func field() -> NSTextField? {
        descendants(host).compactMap { $0 as? NSTextField }.first { $0.isEditable }
    }
    try await waitForStaging("Quick Open field") { field()?.currentEditor() != nil }
    let editor = try #require(field()?.currentEditor() as? NSTextView)
    // Submit an ambiguous prefix, then its exact replacement before the search can publish.
    editor.insertText("RepositoryHistory", replacementRange: NSRange(location: 0, length: 0))
    try key("\r", 36)
    editor.insertText(path, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    try await waitForStaging("Exact Quick Open query") { editor.string == path }
    try key("\r", 36)
    await quickOpenGate.release()
    try await waitForStaging("Return selects the requested Staging row") { stage.selection == last }
    try await waitForStaging("Selected Quick Open result loads its comparison") {
        stage.presentation?.text.contains("let value = 31") == true
    }
    try await waitForStaging("Last Quick Open result scrolls into view") {
        guard let document = sidebar.documentView else { return false }
        return clip.bounds.maxY >= document.bounds.height - 2
    }
}

@Test @MainActor func stagedScopeNeverDisplaysAWorkingTreeOnlySelectionInTheWindow() async throws {
    _ = NSApplication.shared
    let git = try GitFixture()
    let workingPath = "working.swift"
    let stagedPath = "staged.swift"
    let workingFile = git.folder.url.appendingPathComponent(workingPath)
    let stagedFile = git.folder.url.appendingPathComponent(stagedPath)
    for file in [workingFile, stagedFile] { try Data("let base = 0\n".utf8).write(to: file) }
    try git.run(["add", "--", workingPath, stagedPath])
    try git.run(["commit", "-qm", "baseline"])
    try Data("let staged = 1\n".utf8).write(to: stagedFile)
    try git.run(["add", "--", stagedPath])
    try Data("let working = 2\n".utf8).write(to: stagedFile)
    try Data("let value = 0\n".utf8).write(to: workingFile)
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: git.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    let stage = model.staging
    let host = NSHostingView(rootView: WorkspaceView(model: model))
    let window = NSWindow(
        contentRect: NSRect(x: 40, y: 40, width: 720, height: 540),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer {
        model.close()
        window.close()
    }
    func editors() -> [NSTextView] {
        descendants(host).compactMap { $0 as? NSTextView }.filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    await model.open(git.folder.url)
    model.setDiff(true)
    model.setVisible(true)
    model.select(workingPath)
    try await waitForStaging("The unified editor shows the selected working-tree-only file") {
        editors().contains { $0.string.contains("let value = 0") }
    }
    model.setComparisonScope(.staged)
    try await waitForStaging("HEAD to index opens the eligible staged path in the native editor") {
        stage.selection?.group == .staged
            && editors().contains {
                $0.accessibilityLabel() == "Staged, \(stagedPath)"
                    && $0.string.contains("let staged = 1")
            }
            && !editors().contains {
                $0.string.contains("let value = 0") || $0.string.contains("let working = 2")
            }
    }
    try git.run(["restore", "--staged", "--", stagedPath])
    try await waitForStaging("An empty staged scope removes the previous editor while working changes exist")
    {
        !stage.loading && stage.selection == nil && stage.error == nil && stage.presentation == nil
            && model.comparisonScope == .staged && !stage.rows.files.isEmpty && editors().isEmpty
    }
    model.setComparisonScope(.unstaged)
    try await waitForStaging("Selecting the working-tree scope can show the original path again") {
        editors().contains { $0.string.contains("let value = 0") }
    }
}
