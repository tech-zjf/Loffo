import AppKit
import LoffoDiff
import LoffoInfrastructure
import LoffoSyntax
import SwiftUI
import Testing

@testable import LoffoFeatures

@MainActor struct WindowFillTests {
    private let available = NSRect(x: -1920, y: 37, width: 1920, height: 1000)
    private let original = NSRect(x: -1840, y: 97, width: 1360, height: 820)

    @Test func restoreIsExactAndLocalToTheWindow() {
        let first = WindowFill()
        let second = WindowFill()
        let other = original.offsetBy(dx: 80, dy: 20)
        #expect(first.nextFrame(current: original, available: available) == available)
        #expect(second.nextFrame(current: other, available: available) == available)
        #expect(first.nextFrame(current: available, available: available) == original)
        #expect(second.nextFrame(current: available, available: available) == other)
        _ = first.nextFrame(current: original, available: available)
        #expect(first.nextFrame(current: other, available: available) == available)
        #expect(first.nextFrame(current: available, available: available) == other)
    }

    @Test func restoredFrameUsesCurrentDisplayAndAvoidsMenuAndDock() {
        let fill = WindowFill()
        _ = fill.nextFrame(current: original, available: available)
        let another = NSRect(x: 0, y: 70, width: 1728, height: 1040)
        let restored = fill.nextFrame(current: another, available: another)
        #expect(restored.size == original.size)
        #expect(restored.minX == another.minX + 80 && restored.maxY == another.maxY - 120)
        _ = fill.nextFrame(current: original, available: available)
        let small = NSRect(x: 100, y: -1100, width: 1280, height: 750)
        #expect(fill.nextFrame(current: small, available: small) == small)
    }

    @Test func nativeChromeSharesRestorePointAndExcludesTabContent() async throws {
        _ = NSApplication.shared
        let folder = try TemporaryFolder()
        let file = "Short.swift"
        try Data("let answer = 42".utf8).write(to: folder.url.appendingPathComponent(file))
        let model = WorkspaceModel(
            workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(),
            observer: FileWatchHub())
        await model.open(folder.url)
        model.openEditor(EditorDestination(path: file, kind: .source))
        let host = NSHostingView(rootView: WorkspaceView(model: model))
        let window = NSWindow(
            contentRect: NSRect(x: 30, y: 60, width: 1060, height: 630),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.close()
            model.close()
        }
        window.center()
        let screen = try #require(window.screen)
        host.layoutSubtreeIfNeeded()
        let start = window.frame
        try #require(start != screen.visibleFrame)
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }
        let areas = descendants(host).compactMap { $0 as? WindowTitleBarBackground.DragArea }
            .sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        try #require(areas.count == 2)
        #expect(areas[0].fill != nil && areas[0].fill === areas[1].fill)
        func doubleClick(_ view: NSView, x: CGFloat? = nil) throws {
            let point = view.convert(NSPoint(x: x ?? view.bounds.midX, y: view.bounds.midY), to: nil)
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 2, clickCount: 2, pressure: 1))
            let parent = try #require(host.superview)
            let target = try #require(host.hitTest(parent.convert(point, from: nil)))
            try #require(target === view)
            target.mouseDown(with: event)
            host.layoutSubtreeIfNeeded()
        }
        try doubleClick(areas[0])
        #expect(window.frame == screen.visibleFrame)
        try doubleClick(areas[1])
        #expect(window.frame == start)
        let strip = try #require(
            descendants(host).compactMap { $0 as? NSScrollView }.first {
                $0.hasHorizontalScroller && !$0.hasVerticalScroller && $0.bounds.height == 32
            })
        let document = try #require(strip.documentView)
        let parent = try #require(strip.superview)
        let tabPoint = parent.convert(NSPoint(x: 10, y: 10), from: document)
        #expect(strip.hitTest(tabPoint) !== strip)
        try doubleClick(strip, x: strip.bounds.maxX - 8)
        #expect(window.frame == screen.visibleFrame)
        try doubleClick(areas[0])
        #expect(window.frame == start)
    }
}
