import LoffoDomain
import SwiftUI
import Testing

@testable import LoffoEditorUI

@Test(arguments: [false, true]) @MainActor
func editorTakesOverLiveBookmarkBeforePreviousSurfaceDetaches(markdown: Bool) async throws {
    let snapshot = TextSnapshot(
        url: URL(fileURLWithPath: markdown ? "/notes.md" : "/notes.swift"), version: 1,
        text: (0..<500).map { "line_\($0)" }.joined(separator: "\n"))
    let presentation = CodePresentation(reading: snapshot)
    let bookmark = EditorReadingSession(retainsSourceForMapping: false)
    // SwiftUI can construct both wrappers before either native view has been retired.
    let oldSession = markdown ? EditorReadingSession(tabBookmark: bookmark) : bookmark
    let newSession = markdown ? EditorReadingSession(tabBookmark: bookmark) : bookmark
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 300),
        styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let container = try #require(window.contentView)
    func mount(_ session: EditorReadingSession, x: CGFloat) -> NSHostingView<CodeEditor> {
        let host = NSHostingView(rootView: CodeEditor(presentation: presentation, readingSession: session))
        host.frame = NSRect(x: x, y: 0, width: 400, height: 300)
        container.addSubview(host)
        return host
    }
    func editor(_ view: NSView) -> NSTextView? {
        if let text = view as? NSTextView { return text }
        return view.subviews.lazy.compactMap(editor).first
    }
    func waitForText(_ host: NSHostingView<CodeEditor>, _ value: String) async throws -> NSTextView {
        for _ in 0..<300 where editor(host)?.string != value {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let text = try #require(editor(host))
        try #require(text.string == value)
        return text
    }

    let oldHost = mount(oldSession, x: 0)
    window.orderBack(nil)
    let oldText = try await waitForText(oldHost, snapshot.text)
    let oldScroll = try #require(oldText.enclosingScrollView)
    let selection = (snapshot.text as NSString).range(of: "line_110")
    oldText.setSelectedRange(selection)
    EditorSurface.scrollDocument(in: oldScroll, to: CGPoint(x: 0, y: 2000))
    let top = oldScroll.contentView.bounds.minY
    try #require(top > 0)

    let newHost = mount(newSession, x: 400)
    let newText = try await waitForText(newHost, snapshot.text)
    let newScroll = try #require(newText.enclosingScrollView)
    #expect(newText.selectedRange() == selection)
    #expect(abs(newScroll.contentView.bounds.minY - top) < 1)
    #expect(bookmark.position == nil)

    // A delayed teardown must neither overwrite the new selection nor detach its live lookup.
    let moved = (snapshot.text as NSString).range(of: "line_160")
    newText.setSelectedRange(moved)
    EditorSurface.scrollDocument(in: newScroll, to: CGPoint(x: 0, y: 3000))
    oldHost.rootView = CodeEditor(presentation: nil)
    _ = try await waitForText(oldHost, "")
    #expect(bookmark.position == nil)
    #expect(bookmark.selectedLine(contentID: snapshot.content.id) == 161)
    #expect(abs(newScroll.contentView.bounds.minY - 3000) < 1)
    newHost.rootView = CodeEditor(presentation: nil)
    _ = try await waitForText(newHost, "")
    #expect(bookmark.position?.selection == moved)
    #expect(bookmark.position?.text == nil)
    #expect((newSession.position?.text != nil) == markdown)
}
