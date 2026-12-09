import AppKit
import LoffoDesignSystem
import LoffoDiff
import LoffoInfrastructure
import LoffoSyntax
import SwiftUI
import Testing

@testable import LoffoFeatures

@Test @MainActor func stagingRestoresReadingPositionAfterAnExternalInsertion() async throws {
    for split in [false, true] {
        for deleted in [false, true] {
            try await checkStagingReadingPosition(split: split, deleted: deleted)
        }
    }
}

@MainActor private func checkStagingReadingPosition(split: Bool, deleted: Bool) async throws {
    _ = NSApplication.shared
    let git = try GitFixture()
    let path = "notes.txt"
    let file = git.folder.url.appendingPathComponent(path)
    let original = (0..<240).map { "review row \($0) abc\n" }.joined()
    try Data(original.utf8).write(to: file)
    if deleted {
        try git.run(["add", "--", path])
        try git.run(["commit", "-m", "initial"])
        try FileManager.default.removeItem(at: file)
    }
    try Data(original.utf8).write(to: git.folder.url.appendingPathComponent("other.txt"))
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: git.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    let defaultsName = "Loffo.StagingPositionTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: defaultsName))
    defaults.set(split, forKey: "Loffo.diffDisplayMode.sideBySide")
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let host = NSHostingView(rootView: WorkspaceView(model: model).defaultAppStorage(defaults))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: split ? 1250 : 720, height: 540),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer {
        model.close()
        window.close()
    }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    func editor(for name: String, before: Bool = false) -> NSTextView? {
        let prefix = split ? (before ? "Before " : "After ") : ""
        let group = deleted && name == path ? "Unstaged" : "Untracked"
        return descendants(host).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "\(prefix)\(group), \(name)"
        }
    }
    func wait(_ description: String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        try #require(predicate(), Comment(rawValue: description))
    }
    await model.open(git.folder.url)
    model.setDiff(true)
    try await wait("List reviewable files") { !model.isRefreshingFiles && !model.changedFiles.isEmpty }
    model.setComparisonScope(.unstaged)
    model.setVisible(true)
    try await wait("Initial native text for split=\(split)") {
        editor(for: path, before: deleted)?.string.contains(original) == true
    }
    let text = try #require(editor(for: path, before: deleted))
    let scroll = try #require(text.enclosingScrollView)
    let marker = "review row 65 abc"
    text.setSelectedRange((text.string as NSString).range(of: marker))
    let oldY = 65 * LoffoMetrics.line + 8
    scroll.contentView.scroll(to: CGPoint(x: 0, y: oldY))
    scroll.reflectScrolledClipView(scroll.contentView)
    try #require(scroll.contentView.bounds.minY == oldY)
    func markerY(_ view: NSTextView) -> CGFloat {
        let range = (view.string as NSString).range(of: marker)
        return view.firstRect(forCharacterRange: range, actualRange: nil).midY
    }
    host.displayIfNeeded()
    let initialGlyphY = markerY(text)
    let visibleRect = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
    try #require((visibleRect.minY...visibleRect.maxY).contains(initialGlyphY))
    let prefix = "inserted one\ninserted two\n"
    if deleted {
        // Change the index blob while the tracked path remains deleted on disk.
        let blob = git.folder.url.appendingPathComponent(".git/replacement")
        try Data((prefix + original).utf8).write(to: blob)
        let oid = String(decoding: try git.runCapture(["hash-object", "-w", blob.path]), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try git.run(["update-index", "--cacheinfo", "100644", oid, path])
    } else {
        try Data((prefix + original).utf8).write(to: file, options: .atomic)
    }
    try await wait("Watch and publish the external insertion") {
        editor(for: path, before: deleted)?.string.contains(prefix + original) == true
    }
    let refreshed = try #require(editor(for: path, before: deleted))
    #expect(refreshed.selectedRange() == (refreshed.string as NSString).range(of: marker))
    host.displayIfNeeded()
    #expect(
        abs(markerY(refreshed) - initialGlyphY) <= 1, "Glyph position for split=\(split), deleted=\(deleted)")
    let newY = oldY + 2 * LoffoMetrics.line
    #expect(refreshed.enclosingScrollView?.contentView.bounds.minY == newY)
    if split {
        #expect(editor(for: path, before: !deleted)?.enclosingScrollView?.contentView.bounds.minY == newY)
    }
    let other = try #require(model.staging.rows.searchResult("other.txt", group: .untracked))
    model.staging.select(other)
    try await wait("New file with matching content starts independently") {
        editor(for: "other.txt")?.string.contains(original) == true
    }
    let next = try #require(editor(for: "other.txt"))
    #expect(next.selectedRange() == NSRange(location: 0, length: 0))
    #expect(next.enclosingScrollView?.contentView.bounds.minY == 0)
}
