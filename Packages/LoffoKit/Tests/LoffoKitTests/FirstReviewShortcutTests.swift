import AppKit
import LoffoDiff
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
    model.setStagingPresented(true)
    try await waitForFirstReview("Staging comparison loaded") {
        model.staging.presentation?.diff != nil
    }
    host.layoutSubtreeIfNeeded()
    _ = window.performKeyEquivalent(with: key)
    #expect(!model.isReviewed(name))
}
