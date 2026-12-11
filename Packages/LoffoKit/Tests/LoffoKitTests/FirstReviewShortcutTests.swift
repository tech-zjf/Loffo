import AppKit
import LoffoDiff
import LoffoDomain
import LoffoInfrastructure
import LoffoSyntax
import SwiftUI
import Testing

@testable import LoffoFeatures

@MainActor private func waitForFirstReview(_ message: String, _ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(8)
    while ContinuousClock.now < deadline {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(predicate(), Comment(rawValue: message))
}

@MainActor private func reviewButton(_ view: NSView, path: String) -> AnyObject? {
    var elements = view.accessibilityChildren() ?? []
    var seen = Set<ObjectIdentifier>()
    while let next = elements.popLast() {
        // SwiftUI nodes implement the individual AppKit selectors for their role.
        let element = next as AnyObject
        guard seen.insert(ObjectIdentifier(element)).inserted else { continue }
        if element.accessibilityRole?() == .button && element.accessibilityLabel?() == path {
            return element
        }
        elements.append(contentsOf: element.accessibilityChildren?() ?? [])
    }
    return nil
}

@MainActor private func reviewRowValue(_ view: NSView, path: String) -> String? {
    guard let element = reviewButton(view, path: path) else { return nil }
    let value: (() -> Any?)? = element.accessibilityValue
    return value?() as? String
}

@MainActor private func displaysReviewLine(_ line: String, in view: NSView) -> Bool {
    if let editor = view as? NSTextView, !editor.isHiddenOrHasHiddenAncestor {
        return editor.string.split(separator: "\n").contains(Substring(line))
    }
    return view.subviews.contains { displaysReviewLine(line, in: $0) }
}

@Test @MainActor func firstReviewShortcutMarksOnlyTheDisplayedVersion() async throws {
    if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
    let git = try GitFixture()
    let basename = "RepositoryChangesCoordinatorSession.swift"
    let name = "Sources/Review/" + basename
    let neighbor = "Tests/Review/" + basename
    let file = git.folder.url.appendingPathComponent(name)
    let other = git.folder.url.appendingPathComponent(neighbor)
    for path in [file, other] {
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    try Data("let version = 0\n".utf8).write(to: file)
    try Data("let neighbor = 0\n".utf8).write(to: other)
    try git.run(["add", "--", name, neighbor])
    try git.run(["commit", "-qm", "baseline"])

    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: git.git), syntax: TreeSyntax(),
        diff: LineDiff(), observer: FileWatchHub())
    let window = NSWindow(
        contentRect: NSRect(x: 40, y: 40, width: 720, height: 540), styleMask: [.titled],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: WorkspaceView(model: model).environment(\.accessibilityEnabled, true))
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer {
        window.close()
        model.close()
    }
    // A client query materializes the native scroll area's lazy accessibility subtree.
    // Stay off the main actor so AppKit can service the request to this process.
    let queriedWindow = await Task.detached {
        var windows: CFTypeRef?
        return AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows) == .success
    }.value
    try #require(queriedWindow)
    await model.open(git.folder.url)
    model.setDiff(true)
    model.setVisible(true)
    try await waitForFirstReview("Clean Changes before first save") { model.changesIndicator == .clean }
    try Data("let version = 1\n".utf8).write(to: file, options: .atomic)
    try Data("let neighbor = 7\n".utf8).write(to: other, options: .atomic)
    try await waitForFirstReview("Both changed files expose their full paths as separate buttons") {
        host.layoutSubtreeIfNeeded()
        return reviewButton(host, path: name) != nil && reviewButton(host, path: neighbor) != nil
    }
    let otherButton = try #require(reviewButton(host, path: neighbor))
    try #require(otherButton.accessibilityPerformPress?() == true)
    try await waitForFirstReview("The neighboring path opens its own native Diff") {
        model.selected == neighbor && displaysReviewLine("let neighbor = 7", in: host)
    }
    let target = try #require(reviewButton(host, path: name))
    try #require(target.accessibilityPerformPress?() == true)
    try await waitForFirstReview("First edit ready to mark") {
        model.selected == name && model.canReview
            && displaysReviewLine("let version = 1", in: host)
    }
    let key = try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
    try await waitForFirstReview("Displayed toolbar accepts its shortcut") {
        host.layoutSubtreeIfNeeded()
        return window.performKeyEquivalent(with: key)
    }
    try await waitForFirstReview("Toolbar and sidebar agree on the reviewed version") {
        model.reviewed && model.isReviewed(name)
            && reviewRowValue(host, path: name) == "Selected, Modified, Reviewed"
            && reviewRowValue(host, path: neighbor) == "Not selected, Modified"
    }
    model.refresh(immediate: true, selectedFileChanged: true)
    #expect(!model.isReviewed(name))
    try await waitForFirstReview("An unchanged version retains its mark after validation") {
        model.canReview && model.reviewed && model.isReviewed(name)
    }
    // Explicit occlusion transitions allow the same observation path to run on headless CI.
    model.setVisible(false)
    try Data("let version = 2\n".utf8).write(to: file, options: .atomic)
    model.setVisible(true)
    try await waitForFirstReview("Return to the updated file with both marks cleared") {
        model.selected == name && displaysReviewLine("let version = 2", in: host)
            && model.canReview && !model.reviewed && !model.isReviewed(name)
            && reviewRowValue(host, path: name) == "Selected, Modified"
    }
    model.setComparisonScope(.unstaged)
    try await waitForFirstReview("Staging comparison loaded") {
        model.staging.presentation?.diff != nil
    }
    host.layoutSubtreeIfNeeded()
    _ = window.performKeyEquivalent(with: key)
    #expect(!model.isReviewed(name))
}

/// Hold refinement while the native split surface is presenting its loading state.
private actor ReviewSyntaxGate: TestSyntaxProviding {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func highlights(for snapshot: TextSnapshot) async -> [SyntaxSpan] {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        return []
    }

    func release() {
        isOpen = true
        for waiter in waiting { waiter.resume() }
        waiting.removeAll()
    }
}

@Test @MainActor func splitReviewShortcutWaitsForBothNativeColumns() async throws {
    if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
    let git = try GitFixture()
    let path = "review.swift"
    let file = git.folder.url.appendingPathComponent(path)
    try Data("let before = 1\n".utf8).write(to: file)
    try git.run(["add", "--", path])
    try git.run(["commit", "-qm", "baseline"])
    try Data("let after = 2\n".utf8).write(to: file)
    let syntax = ReviewSyntaxGate()
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: git.git), syntax: syntax, diff: LineDiff(),
        observer: FileWatchHub())
    let suite = UUID().uuidString
    let settings = try #require(UserDefaults(suiteName: suite))
    settings.set(true, forKey: "Loffo.diffDisplayMode.sideBySide")
    let host = NSHostingView(rootView: WorkspaceView(model: model).defaultAppStorage(settings))
    let window = NSWindow(
        contentRect: NSRect(x: 30, y: 40, width: 1200, height: 700), styleMask: [.titled],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer {
        model.close()
        window.close()
        settings.removePersistentDomain(forName: suite)
        Task { await syntax.release() }
    }
    await model.open(git.folder.url)
    model.setDiff(true)
    model.select(path)
    model.setVisible(true)
    let key = try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
    try await waitForFirstReview("Unified data is ready while split refinement is held") {
        model.sideBySideEnabled && model.isPreparingSideBySide && model.presentation?.diff != nil
            && !model.isUpdating && model.monitoringAvailable
    }
    #expect(!model.canReview)
    _ = window.performKeyEquivalent(with: key)
    model.markReviewed()
    #expect(!model.isReviewed(path))
    await syntax.release()
    try await waitForFirstReview("Both native columns draw their own version before review is enabled") {
        host.layoutSubtreeIfNeeded()
        return model.canReview && displaysReviewLine("let before = 1", in: host)
            && displaysReviewLine("let after = 2", in: host)
    }
    try await waitForFirstReview("The native toolbar accepts the shortcut after display") {
        window.performKeyEquivalent(with: key) && model.isReviewed(path)
    }
}

@Test @MainActor func splitReviewRejectsMissingStaleAndDetachedColumns() async throws {
    let git = try GitFixture()
    try git.run(["commit", "--allow-empty", "-qm", "baseline"])
    let path = "new.swift"
    try Data("let fresh = true\n".utf8).write(to: git.folder.url.appendingPathComponent(path))
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: git.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    defer { model.close() }
    await model.open(git.folder.url)
    model.setDiff(true)
    model.setSideBySideEnabled(true)
    model.select(path)
    try await waitForFirstReview("The split projection is ready before any native view attaches") {
        model.presentation?.sideBySide != nil && !model.isPreparingSideBySide
            && model.monitoringAvailable && !model.isUpdating && !model.isRefreshingFiles
            && model.changedFiles.contains { $0.path == path }
    }
    let version = try #require(model.presentation?.id)
    let left = UUID()
    let right = UUID()
    #expect(!model.canReview)
    model.columnDisplayChanged(.before, owner: left, presentation: version)
    model.columnDisplayChanged(.after, owner: right, presentation: UUID())
    model.markReviewed()
    #expect(!model.canReview && !model.isReviewed(path))
    model.columnDisplayChanged(.after, owner: right, presentation: version)
    #expect(model.canReview)
    let replacement = UUID()
    model.columnDisplayChanged(.before, owner: replacement, presentation: version)
    model.columnDisplayChanged(.before, owner: left, presentation: nil)
    #expect(model.canReview)
    model.columnDisplayChanged(.before, owner: replacement, presentation: nil)
    #expect(!model.canReview)
}

@Test @MainActor func unifiedReviewRequiresCurrentDrawAndRevokesDetachedOwner() async throws {
    let git = try GitFixture()
    try git.run(["commit", "--allow-empty", "-qm", "base"])
    let name = "Review.swift"
    try Data("let value = true\n".utf8).write(to: git.folder.url.appendingPathComponent(name))
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: git.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    defer { model.close() }
    await model.open(git.folder.url)
    model.setDiff(true)
    model.select(name)
    try await waitForFirstReview("Unified comparison published without an attached editor") {
        model.presentation?.diff != nil && !model.isUpdating && !model.isRefreshingFiles
            && model.monitoringAvailable
    }
    let version = try #require(model.presentation?.id)
    let owner = UUID()
    model.columnDisplayChanged(nil, owner: owner, presentation: UUID())
    model.markReviewed()
    #expect(!model.canReview && !model.isReviewed(name))
    model.columnDisplayChanged(nil, owner: owner, presentation: version)
    #expect(model.canReview)
    model.columnDisplayChanged(nil, owner: owner, presentation: nil)
    #expect(!model.canReview)
}
