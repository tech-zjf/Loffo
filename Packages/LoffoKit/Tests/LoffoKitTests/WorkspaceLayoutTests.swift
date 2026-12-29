import AppKit
import LoffoDesignSystem
import LoffoDiff
import LoffoDocument
import LoffoDomain
import LoffoInfrastructure
import LoffoProcessing
import LoffoSyntax
import SwiftUI
import Testing

@testable import LoffoEditorUI
@testable import LoffoFeatures

@Test func sidebarBrandAndActionsClearTheNativeTitlebarControls() {
    let logoTop = LoffoMetrics.railTopInset + (LoffoMetrics.header - LoffoMetrics.brandMark)
    let logoBottom = LoffoMetrics.railTopInset + LoffoMetrics.header
    let firstActionTop = logoBottom + LoffoMetrics.brandBottomSpacing + 10

    #expect(logoTop == 32)
    #expect(logoBottom == 60)
    #expect(firstActionTop == 80)
}

@Test @MainActor func sidebarVisibilityHonorsReducedMotionWithoutChangingNormalTransitions() {
    let reduced = PaneResize.visibilityTransaction(reduceMotion: true)
    #expect(reduced.animation == nil && reduced.disablesAnimations)
    let standard = PaneResize.visibilityTransaction(reduceMotion: false)
    #expect(standard.animation == .easeInOut(duration: 0.2) && !standard.disablesAnimations)
}

@Test func sidebarResizeWaitsAtMinimumBeforeCollapsing() {
    let minimum = SidebarResize.minimumWidth
    let startWidth: CGFloat = 284
    let atMinimum = SidebarResize.resolve(
        startWidth: startWidth, translation: minimum - startWidth, maximumWidth: 440)
    let beforeThreshold = SidebarResize.resolve(
        startWidth: startWidth,
        translation: minimum - startWidth - SidebarResize.collapseDragThreshold + 1,
        maximumWidth: 440)
    let atThreshold = SidebarResize.resolve(
        startWidth: startWidth,
        translation: minimum - startWidth - SidebarResize.collapseDragThreshold,
        maximumWidth: 440)

    #expect(atMinimum.width == minimum && !atMinimum.isCollapsed)
    #expect(beforeThreshold.width == minimum && !beforeThreshold.isCollapsed)
    #expect(atThreshold.width == 0 && atThreshold.isCollapsed)
}

@Test func paneResizeTreatsFractionalDragRoundingAtTheCollapseBoundaryConsistently() {
    let minimumWidth: CGFloat = 280
    let startWidth: CGFloat = 546.500_000_000_000_1
    let justBeforeBoundary = PaneResize.resolve(
        startWidth: startWidth, translation: -286.25,
        minimumWidth: minimumWidth, maximumWidth: 800)
    let atBoundary = PaneResize.resolve(
        startWidth: startWidth, translation: -286.499_5,
        minimumWidth: minimumWidth, maximumWidth: 800)

    #expect(!justBeforeBoundary.isCollapsed)
    #expect(atBoundary.isCollapsed)
}

@Test func sidebarResizeAccessibilityAdjustmentsRespectWidthBounds() {
    let increased = SidebarResize.adjust(
        startWidth: 300, direction: .increase, maximumWidth: 440)
    let capped = SidebarResize.adjust(
        startWidth: 436, direction: .increase, maximumWidth: 440)
    let decreased = SidebarResize.adjust(
        startWidth: 300, direction: .decrease, maximumWidth: 440)
    let minimum = SidebarResize.adjust(
        startWidth: SidebarResize.minimumWidth, direction: .decrease, maximumWidth: 440)

    #expect(increased.width == 300 + SidebarResize.accessibilityStep && !increased.isCollapsed)
    #expect(capped.width == 440 && !capped.isCollapsed)
    #expect(decreased.width == 300 - SidebarResize.accessibilityStep && !decreased.isCollapsed)
    #expect(minimum.width == SidebarResize.minimumWidth && !minimum.isCollapsed)
}

@Test func changedFileFocusMovesByIndexAcrossLargeListsAndRapidRepeats() throws {
    let count = 10_000
    let rowLocalIndex = 120
    var logicalFocusIndex = rowLocalIndex
    for _ in 0..<5_000 {
        logicalFocusIndex = try #require(
            ChangedFileFocus.neighborIndex(current: logicalFocusIndex, step: 1, count: count))
    }

    #expect(
        logicalFocusIndex == 5_120, "Fast repeats must advance from logical focus, even if row focus lags")
    #expect(ChangedFileFocus.neighborIndex(current: 0, step: -1, count: count) == nil)
    #expect(ChangedFileFocus.neighborIndex(current: 9_999, step: 1, count: count) == nil)
}

@Test func changedFileRowsAcceptPendingIndexOnlyForItsPath() throws {
    let first = ProjectFile(path: "src/first.swift", changeKind: .modified)
    let second = ProjectFile(path: "src/second.swift", changeKind: .modified)
    let rows = ChangedFileRows(files: [first, second])

    #expect(rows.matchingIndex(1, path: second.path) == 1)
    #expect(rows.matchingIndex(1, path: first.path) == nil)
    #expect(rows.matchingIndex(2, path: second.path) == nil)
    #expect(rows.matchingIndex(nil, path: second.path) == nil)
}

@Test @MainActor func horizontallyScrollingMarkdownTableKeepsEveryRowInItsViewport() async throws {
    _ = NSApplication.shared
    func cells(_ values: [String]) -> [[MarkdownInline]] {
        values.map { [MarkdownInline(text: $0)] }
    }
    let table = MarkdownTable(
        alignments: [.leading, .center, .trailing, .leading],
        header: cells(["Item", "State", "Count", "Notes"]),
        rows: [
            cells(["Intake", "Active", "42", String(repeating: "中文 and English ", count: 12)]),
            cells(["Setup", "Paused", "7", "Short note"]),
            cells(["Checks", "Ready", "1031", "Sample count"]),
        ])
    let host = NSHostingView(rootView: LoffoScrollView { MarkdownTableView(table: table) })
    let window = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 404, height: 720),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }

    var horizontal: NSScrollView?
    for _ in 0..<20 {
        host.layoutSubtreeIfNeeded()
        horizontal = viewDescendants(host).compactMap { $0 as? NSScrollView }
            .first { $0.hasHorizontalScroller && $0.contentView.documentRect.height > 0 }
        if horizontal != nil { break }
        await Task.yield()
    }
    let scroll = try #require(horizontal)
    let clip = scroll.contentView
    #expect(clip.documentRect.width > clip.bounds.width)
    #expect(clip.documentRect.height <= clip.bounds.height + 1)
}

@Test @MainActor func navigationAndFileSidebarHaveSeparateOpaqueSurfaces() async throws {
    _ = NSApplication.shared
    let folder = try TemporaryFolder()
    let model = WorkspaceModel(
        workspace: LayoutWorkspace(path: "src/file.swift"), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    await model.open(folder.url)
    let host = NSHostingView(rootView: WorkspaceView(model: model))
    let window = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 1280, height: 720),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer {
        model.close()
        window.close()
    }
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()

    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
    let sampleY = Int(host.bounds.midY * scale)
    let railColor = try #require(
        bitmap.colorAt(x: Int(LoffoMetrics.rail / 2 * scale), y: sampleY)?.usingColorSpace(.sRGB))
    let sidebarColor = try #require(
        bitmap.colorAt(
            x: Int((LoffoMetrics.rail + LoffoMetrics.sidebar / 2) * scale), y: sampleY
        )?.usingColorSpace(.sRGB))
    #expect(abs(railColor.redComponent - sidebarColor.redComponent) > 0.015)
}

@Test @MainActor func quickOpenKeyboardSelectionScrollsTheLazyResultsList() async throws {
    _ = NSApplication.shared
    let files = (0..<10_000).map { ProjectFile(path: String(format: "Sources/File%05d.swift", $0)) }
    let observed = QuickOpenTestObservation(files: files)
    let host = NSHostingView(rootView: QuickOpenTestHost(observed: observed))
    let window = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 1280, height: 720),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    defer { window.close() }

    for _ in 0..<20 { try await Task.sleep(for: .milliseconds(10)) }
    let field = try #require(viewDescendants(host).compactMap { $0 as? NSTextField }.first)
    #expect(window.makeFirstResponder(field))
    for _ in 0..<30 {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{F701}",
                charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))
        window.sendEvent(event)
        try await Task.sleep(for: .milliseconds(10))
    }
    try await Task.sleep(for: .milliseconds(100))
    host.layoutSubtreeIfNeeded()
    let scroll = try #require(
        viewDescendants(host).compactMap { $0 as? NSScrollView }
            .first(where: { $0.contentView.bounds.height > 100 }))
    let metrics = "clip=\(scroll.contentView.bounds), document=\(scroll.documentView?.bounds ?? .zero)"
    #expect(
        scroll.contentView.bounds.minY > 0,
        "Down-arrow navigation must scroll past the first row; \(metrics)")
    let selectedRowTop = CGFloat(30 * 32)
    #expect(
        scroll.contentView.bounds.minY <= selectedRowTop
            && scroll.contentView.bounds.maxY >= selectedRowTop + 30,
        "The keyboard-selected row must remain visible; row=\(selectedRowTop), clip=\(scroll.contentView.bounds)"
    )
    let returnEvent = try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    window.sendEvent(returnEvent)
    #expect(observed.openedPath == "Sources/File00030.swift")

    observed.openedPath = nil
    let admissionPermit = try await observed.admission.acquire(bytes: 0)
    observed.query = "New"
    observed.files = [ProjectFile(path: "Sources/New.swift")]
    for _ in 0..<200 where await observed.admission.queuedJobs == 0 {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await observed.admission.queuedJobs == 1)
    sendQuickOpenReturn(in: window, host: host)
    #expect(observed.openedPath == nil, "Return must not open a result from the old query or files")
    await admissionPermit.release()
    for _ in 0..<100 where observed.openedPath == nil {
        try await Task.sleep(for: .milliseconds(10))
        sendQuickOpenReturn(in: window, host: host)
    }
    #expect(observed.openedPath == "Sources/New.swift")
}

@MainActor private func sendQuickOpenReturn(in window: NSWindow, host: NSView) {
    if let field = viewDescendants(host).compactMap({ $0 as? NSTextField }).first {
        _ = window.makeFirstResponder(field)
    }
    guard
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
    else { return }
    window.sendEvent(event)
}

@Test func popoverPlacementFlipsAndRemainsInsideVisibleDisplay() {
    let visible = NSRect(x: 100, y: 80, width: 1280, height: 720)
    let anchor = NSRect(x: 1320, y: 90, width: 30, height: 30)
    let placement = PopoverPlacement.resolve(
        anchor: anchor, size: NSSize(width: 360, height: 300), visibleFrame: visible,
        preferredEdge: .leading)
    #expect(placement.edge == .trailing)
    #expect(visible.contains(placement.frame))
    #expect(placement.frame.maxX <= anchor.minX)

    let availableAnchor = NSRect(x: 300, y: 300, width: 30, height: 30)
    let rightPlacement = PopoverPlacement.resolve(
        anchor: availableAnchor, size: NSSize(width: 240, height: 120), visibleFrame: visible,
        preferredEdge: .leading)
    #expect(rightPlacement.edge == .leading)
    #expect(rightPlacement.frame.minX >= availableAnchor.maxX)

    // Leading-aligned top-bar popovers align their left edge with the trigger instead of covering the rail.
    let headerAnchor = NSRect(x: 220, y: 760, width: 84, height: 24)
    let leadingBelow = PopoverPlacement.resolve(
        anchor: headerAnchor, size: NSSize(width: 368, height: 220), visibleFrame: visible,
        preferredEdge: .top, alignment: .leading, spacing: 6)
    #expect(leadingBelow.edge == .top)
    #expect(leadingBelow.frame.minX == headerAnchor.minX)
    #expect(leadingBelow.frame.maxY == headerAnchor.minY - 6)

    // Trailing-aligned right-side popovers align their right edge with the trigger.
    let trailingAnchor = NSRect(x: 1280, y: 760, width: 26, height: 26)
    let trailingBelow = PopoverPlacement.resolve(
        anchor: trailingAnchor, size: NSSize(width: 300, height: 200), visibleFrame: visible,
        preferredEdge: .top, alignment: .trailing, spacing: 6)
    #expect(trailingBelow.edge == .top)
    #expect(trailingBelow.frame.maxX == trailingAnchor.maxX)
    #expect(trailingBelow.frame.maxY == trailingAnchor.minY - 6)
}

@Test @MainActor func toolbarPopoverStaysInItsParentWindow() throws {
    _ = NSApplication.shared
    let screen = try #require(NSScreen.main).visibleFrame
    let parent = NSWindow(
        contentRect: NSRect(x: screen.midX - 200, y: screen.midY - 120, width: 400, height: 240),
        styleMask: [.borderless], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    defer { parent.close() }
    let host = NSHostingView(
        rootView: Text("Anchor")
            .loffoPopover(isPresented: .constant(true), arrowEdge: .leading) {
                Text("Panel").frame(width: 300, height: 180)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing))
    parent.contentView = host
    parent.orderBack(nil)
    host.layoutSubtreeIfNeeded()
    let panel = try #require(parent.childWindows?.first)
    #expect(parent.frame.contains(panel.frame))
    #expect(panel.frame.width >= 300 && panel.frame.height >= 180)
}

@Test @MainActor func toolbarChoicesFitContentAndRevealCurrentSelection() async throws {
    _ = NSApplication.shared
    for count in [3, 200] {
        let options = (0..<count).map { index in
            let name = "feature/branch-\(index)"
            return ToolbarMenuItem(name, name, icon: "arrow.triangle.branch", selected: index == count - 1)
        }
        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 80, width: 900, height: 550),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(
            rootView: LoffoToolbarMenu("Branches", title: "Branch", items: options) { _ in }.environment(
                \.accessibilityEnabled, true))
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        let trigger = try #require(accessibleButton(host, path: "Branches"))
        try #require(trigger.accessibilityPerformPress?() == true)
        for _ in 0..<100 where window.childWindows?.first == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let panel = try #require(window.childWindows?.first)
        #expect(panel.frame.width < 300)
        #expect(panel.frame.height <= (count == 3 ? 100 : 340))
        let panelHost = try #require(panel.contentView)
        if count == 200 {
            let scroll = try #require(viewDescendants(panelHost).compactMap { $0 as? NSScrollView }.first)
            let document = try #require(scroll.documentView)
            for _ in 0..<100 where scroll.documentVisibleRect.maxY < document.bounds.height - 8 {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(scroll.documentVisibleRect.maxY >= document.bounds.height - 8)
        }
        try #require(trigger.accessibilityPerformPress?() == true)
        for _ in 0..<100 where panel.isVisible { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!panel.isVisible)
    }
}

@Test @MainActor func popoverSurfaceFittingSizeIsBoundedForLargeContent() {
    _ = NSApplication.shared
    let surface = LoffoPopoverSurface(maximumSize: CGSize(width: 380, height: 480)) {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(0..<200, id: \.self) { index in
                Text("A very long outline symbol name \(index)")
            }
        }
        .frame(width: 380)
    }
    let size = NSHostingView(rootView: surface).fittingSize
    #expect(size.width <= 385)
    #expect(size.height <= 485)
}

@Test @MainActor func longOutlineSymbolsStayInsideTheirFixedPopoverColumn() {
    _ = NSApplication.shared
    let row = OutlineSymbolRow(name: String(repeating: "VeryLongNestedSymbolName.", count: 40))
    let host = NSHostingView(rootView: row)
    host.frame = NSRect(x: 0, y: 0, width: 324, height: 24)
    host.layoutSubtreeIfNeeded()

    #expect(host.fittingSize.width <= 324)
}

@Test @MainActor func pathTooltipCardFitsShortAndLongPaths() {
    _ = NSApplication.shared
    for path in ["Packages/LoffoKit/Package.resolved", String(repeating: "long-segment/", count: 100)] {
        let host = NSHostingView(rootView: PathTooltipCard(text: path))
        let size = host.fittingSize
        #expect(
            size.width >= 100 && size.width <= 320, "Tooltip width: \(size.width), path length: \(path.count)"
        )
        #expect(
            size.height >= 30 && size.height <= 174,
            "Tooltip height: \(size.height), path length: \(path.count)")
    }
}

@Test @MainActor func closingNativeWorkspaceReleasesOnlyItsSubscriptions() async throws {
    _ = NSApplication.shared
    let fixture = try GitFixture()
    let root = fixture.folder.url.resolvingSymlinksInPath()
    let file = root.appendingPathComponent("retained.swift")
    try "let n = 1".write(to: file, atomically: true, encoding: .utf8)
    let watcher = FileWatchHub()
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    func openWorkspace() async throws -> (WorkspaceModel, NSWindow) {
        let model = WorkspaceModel(
            workspace: workspace, syntax: TreeSyntax(), diff: LineDiff(), observer: watcher)
        let window = NSWindow(
            contentRect: NSRect(x: 5, y: 5, width: 800, height: 600), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WorkspaceView(model: model))
        window.orderFront(nil)
        await model.open(root)
        model.select("retained.swift")
        for _ in 0..<400 where model.presentation?.text != "let n = 1" || !model.monitoringAvailable {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.presentation?.text == "let n = 1" && model.monitoringAvailable)
        return (model, window)
    }

    let (retained, first) = try await openWorkspace()
    defer { first.close() }
    let baseline = watcher.subscriptionCount
    let repositories = watcher.repositorySubscriptionCount
    try #require(baseline > 0 && repositories == 1)
    let (retired, second) = try await openWorkspace()
    try #require(watcher.repositorySubscriptionCount == 2)
    second.orderOut(nil)
    #expect(retired.root == retained.root)
    #expect(watcher.repositorySubscriptionCount == 2)
    second.orderFront(nil)
    second.performClose(nil)
    #expect(retired.root == nil)
    #expect(watcher.repositorySubscriptionCount == repositories)
    #expect(watcher.subscriptionCount == baseline)
    try "let n = 2".write(to: file, atomically: true, encoding: .utf8)
    for _ in 0..<500 where retained.presentation?.text != "let n = 2" {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(retained.presentation?.text == "let n = 2")
    #expect(retired.presentation == nil)
}

@Test @MainActor func movedWorkspaceObserverEndsOnlyItsCurrentWindow() {
    _ = NSApplication.shared
    var closes = 0
    let observer = WorkspaceWindowView(visibilityChanged: { _ in }, closing: { closes += 1 })
    func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 30, y: 30, width: 300, height: 300), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }
    let old = makeWindow()
    let current = makeWindow()
    old.contentView = observer
    old.contentView = nil
    current.contentView = observer
    old.close()
    #expect(closes == 0)
    current.close()
    #expect(closes == 1)
}

@Test @MainActor func workspaceKeepsNativeWindowControlsVisible() throws {
    _ = NSApplication.shared
    let window = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 960, height: 540),
        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = WorkspaceWindowView(visibilityChanged: { _ in }, closing: {})
    window.contentView = view
    defer { window.close() }
    for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
        let button = try #require(window.standardWindowButton(type))
        #expect(!button.isHidden)
        #expect(button.isEnabled)
    }
}

@Test @MainActor func narrowWorkspaceKeepsNativeTextAndGutterInsideTheirColumn() async throws {
    _ = NSApplication.shared
    let folder = try TemporaryFolder()
    let path =
        (0..<18).map { "level-\($0)" }.joined(separator: "/")
        + "/邮件-مرحبا-very-long-transactional-email-handler.ts"
    let model = WorkspaceModel(
        workspace: LayoutWorkspace(path: path), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    await model.open(folder.url)
    model.setDiff(true)
    model.select(path)
    let host = NSHostingView(rootView: WorkspaceView(model: model))
    let window = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 720, height: 540),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer {
        model.close()
        window.close()
    }
    for _ in 0..<100 where model.presentation == nil || model.isUpdating {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(model.presentation?.diff != nil)
    host.layoutSubtreeIfNeeded()
    try await waitForChangesSidebar(model, host: host)
    let text = try #require(viewDescendants(host).compactMap { $0 as? NSTextView }.first)
    #expect(text.accessibilityLabel() == path)
    let surface = try #require(text.enclosingScrollView?.superview as? EditorSurface)
    let diffFrame = surface.convert(surface.bounds, to: host)
    #expect(host.bounds.width == 720)
    #expect(diffFrame.width >= 400)
    #expect(diffFrame.minX >= LoffoMetrics.rail + SidebarResize.minimumWidth)
    #expect(
        host.bounds.maxX - diffFrame.maxX <= 24,
        "Changes Diff should use the workspace width without a right-side detail panel")
    model.setDiff(false)
    for _ in 0..<100 where model.presentation?.diff != nil || model.isUpdating {
        try await Task.sleep(for: .milliseconds(10))
    }
    host.layoutSubtreeIfNeeded()
    let expected = "export const greeting = \"你好 👩🏽‍💻 مرحبا\";\n"
    for _ in 0..<200 {
        if viewDescendants(host).compactMap({ $0 as? NSTextView }).first?.string == expected { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let readingText = try #require(viewDescendants(host).compactMap { $0 as? NSTextView }.first)
    #expect(readingText.accessibilityLabel() == path)
    #expect(readingText.string.utf8.elementsEqual(expected.utf8))
    let readingSurface = try #require(readingText.enclosingScrollView?.superview as? EditorSurface)
    #expect(
        readingSurface.convert(readingSurface.bounds, to: host).minX >= LoffoMetrics.rail
            + SidebarResize.minimumWidth)
    let readingScroll = try #require(readingText.enclosingScrollView)
    #expect(readingSurface.gutter.frame.maxX <= readingScroll.frame.minX)
    model.setDiff(true)
    for _ in 0..<100 where model.presentation?.diff == nil || model.isUpdating {
        try await Task.sleep(for: .milliseconds(10))
    }
    try await waitForChangesSidebar(model, host: host)
    host.layoutSubtreeIfNeeded()
}

@Test @MainActor func switchingFromTreeToChangesMatchesFreshChangesRows() async throws {
    _ = NSApplication.shared
    let folder = try TemporaryFolder()
    let model = WorkspaceModel(
        workspace: LayoutWorkspace(path: "src/email/send.ts"), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    await model.open(folder.url)
    model.select("src/email/send.ts")
    let host = NSHostingView(rootView: WorkspaceView(model: model))
    let window = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 1280, height: 720),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer {
        model.close()
        window.close()
    }
    for _ in 0..<100 where model.presentation == nil || model.isUpdating {
        try await Task.sleep(for: .milliseconds(10))
    }
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    model.setDiff(true)
    for _ in 0..<100 where model.presentation?.diff == nil || model.isUpdating {
        try await Task.sleep(for: .milliseconds(10))
    }
    try await waitForChangesSidebar(model, host: host)
    host.layoutSubtreeIfNeeded()
    let switched = try sidebarBitmap(host)

    let freshModel = WorkspaceModel(
        workspace: LayoutWorkspace(path: "src/email/send.ts"), syntax: TreeSyntax(),
        diff: LineDiff(), observer: FileWatchHub())
    await freshModel.open(folder.url)
    freshModel.select("src/email/send.ts")
    let freshHost = NSHostingView(rootView: WorkspaceView(model: freshModel))
    let freshWindow = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 1280, height: 720),
        styleMask: [.titled], backing: .buffered, defer: false)
    freshWindow.isReleasedWhenClosed = false
    freshWindow.contentView = freshHost
    freshWindow.orderBack(nil)
    defer {
        freshModel.close()
        freshWindow.close()
    }
    for _ in 0..<100 where freshModel.presentation == nil || freshModel.isUpdating {
        try await Task.sleep(for: .milliseconds(10))
    }
    freshModel.setDiff(true)
    for _ in 0..<100 where freshModel.presentation?.diff == nil || freshModel.isUpdating {
        try await Task.sleep(for: .milliseconds(10))
    }
    try await waitForChangesSidebar(freshModel, host: freshHost)
    freshHost.layoutSubtreeIfNeeded()
    let fresh = try sidebarBitmap(freshHost)
    #expect(switched == fresh, "Changing modes must render the same rows as a fresh Changes view")
}

@MainActor private func waitForChangesSidebar(_ model: WorkspaceModel, host: NSView) async throws {
    for _ in 0..<300 where model.repositoryHistoryIsLoading {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(!model.repositoryHistoryIsLoading)
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
    try await Task.sleep(for: .milliseconds(150))
}

@Test @MainActor func everyWorkspaceScrollSurfaceUsesBorderlessDraggableIndicators() async throws {
    _ = NSApplication.shared
    let folder = try TemporaryFolder()
    let model = WorkspaceModel(
        workspace: LayoutWorkspace(path: "src/email/send.ts"), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    await model.open(folder.url)
    model.select("src/email/send.ts")
    let host = NSHostingView(rootView: WorkspaceView(model: model))
    let window = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 1280, height: 720),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer {
        model.close()
        window.close()
    }
    for (diff, logOpen) in [(false, false), (true, false), (true, true), (true, false), (false, false)] {
        model.setDiff(diff)
        model.setGitLogPresented(logOpen)
        for _ in 0..<100 where model.presentation == nil || model.isUpdating {
            try await Task.sleep(for: .milliseconds(10))
        }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let scrolls = viewDescendants(host).compactMap { $0 as? NSScrollView }
        #expect(scrolls.count == 3, "Sidebar, tab strip and active editor or graph each own one scroll area")
        let editors = viewDescendants(host).compactMap { $0 as? EditorSurface }
        #expect(editors.count == (logOpen ? 0 : 1))
        #expect(model.selected == "src/email/send.ts")
        for scroll in scrolls {
            #expect(scroll.scrollerStyle == .legacy)
            #expect(scroll.borderType == .noBorder)
            #expect(!scroll.drawsBackground)
            #expect(scroll.hasVerticalScroller || scroll.hasHorizontalScroller)
            #expect(scroll.verticalScroller is LoffoScroller || scroll.horizontalScroller is LoffoScroller)
        }
    }
}

@Test @MainActor func readingScrollThumbsStayRectangularInsideCardAtBothEnds() async throws {
    _ = NSApplication.shared
    let folder = try TemporaryFolder()
    let row = "// " + String(repeating: "word ", count: 100) + "\n"
    let source = String(repeating: row, count: 200)
    let workspace = LayoutWorkspace(path: "example.ts", text: source)
    let model = WorkspaceModel(
        workspace: workspace, syntax: TreeSyntax(), diff: LineDiff(), observer: FileWatchHub())
    await model.open(folder.url)
    model.select(workspace.path)
    let host = NSHostingView(rootView: WorkspaceView(model: model))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
        model.close()
        window.close()
    }
    var surface: EditorSurface?
    for _ in 0..<200 {
        host.layoutSubtreeIfNeeded()
        surface = viewDescendants(host).compactMap { $0 as? EditorSurface }.first
        if (surface?.scroll.documentView as? NSTextView)?.string == source { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let editor = try #require(surface)
    let scroll = editor.scroll
    let strip = try #require(
        viewDescendants(host).compactMap { $0 as? NSScrollView }.first {
            $0.hasHorizontalScroller && $0.bounds.height <= 32
        })
    let stripTop = editor.convert(strip.bounds, from: strip).minY
    try #require(stripTop < editor.bounds.minY)
    let cardBounds = NSRect(
        x: editor.bounds.minX, y: stripTop, width: editor.bounds.width,
        height: editor.bounds.maxY - stripTop)
    let card = RoundedRectangle(cornerRadius: LoffoMetrics.radius, style: .circular).path(in: cardBounds)
    let bars = try [#require(scroll.verticalScroller), #require(scroll.horizontalScroller)]
    let clip = scroll.contentView
    for value in [0.0, 1.0] {
        let end = NSPoint(x: clip.documentRect.maxX, y: clip.documentRect.maxY)
        let origin = NSPoint(x: end.x * value, y: end.y * value)
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
        for bar in bars {
            #expect(bar.isEnabled && !bar.isHidden)
            #expect(abs(bar.doubleValue - value) < 0.001)
            let ink = try rectangularInkBounds(of: bar)
            #expect(min(ink.width, ink.height) == LoffoScroller.thumbThickness)
            let thumb = ink.insetBy(dx: 0.5, dy: 0.5)
            for x in [thumb.minX, thumb.maxX] {
                for y in [thumb.minY, thumb.maxY] {
                    let point = NSPoint(x: x, y: y)
                    #expect(card.contains(bar.convert(point, to: editor)))
                    #expect(
                        bar.testPart(bar.convert(point, to: nil)) == .knob,
                        "Painted pixel \(point) at \(value), native knob \(bar.rect(for: .knob))")
                }
            }
        }
    }
}

@MainActor private func rectangularInkBounds(of bar: NSScroller) throws -> NSRect {
    let bitmap = try #require(
        NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(bar.bounds.width), pixelsHigh: Int(bar.bounds.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32))
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    context.cgContext.translateBy(x: 0, y: bar.bounds.height)
    context.cgContext.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
    context.cgContext.clear(bar.bounds)
    bar.drawKnob()
    var ink = NSRect.null
    var pixels = 0
    for y in 0..<bitmap.pixelsHigh {
        // Ignore half-covered pixels whose centers can lie on NSRect's exclusive upper edge.
        for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 {
            ink = ink.union(NSRect(x: x, y: y, width: 1, height: 1))
            pixels += 1
        }
    }
    try #require(pixels > 0)
    #expect(CGFloat(pixels) == ink.width * ink.height, "The entire rectangle, including its ends, is filled")
    return ink
}

@Test @MainActor func localWorkspaceChromeShowsProjectNameWithoutAccountOrParentFolder() async throws {
    _ = NSApplication.shared
    let model = WorkspaceModel(
        workspace: LayoutWorkspace(path: "scripts/check-localization-coverage.py"), syntax: TreeSyntax(),
        diff: LineDiff(), observer: FileWatchHub())
    await model.open(URL(fileURLWithPath: "/tmp/mine-project/Loffo", isDirectory: true))
    defer { model.close() }
    let view = WorkspaceView(model: model)
    #expect(view.projectDisplayName == "Loffo")
    #expect(view.projectDisplayName != "mine-project")
    #expect(model.fileListingWarning == nil)
}

@Test @MainActor func changesKeepsBranchInStatusBarAndPlacesDiffControlsAtTheTop() async throws {
    _ = NSApplication.shared
    let folder = try TemporaryFolder()
    let model = WorkspaceModel(
        workspace: LayoutWorkspace(path: "src/email/send.ts"), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    await model.open(folder.url)
    model.select("src/email/send.ts")
    model.setDiff(true)
    let host = NSHostingView(rootView: WorkspaceView(model: model))
    let window = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 1280, height: 720),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer {
        model.close()
        window.close()
    }
    for _ in 0..<100 where model.presentation == nil || model.isUpdating {
        try await Task.sleep(for: .milliseconds(10))
    }
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    let area = NSRect(x: 0, y: 0, width: 520, height: LoffoMetrics.statusBar)
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: area))
    host.cacheDisplay(in: area, to: bitmap)
    var visibleInk = 0
    for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            if color.redComponent < 0.86 || color.greenComponent < 0.86 || color.blueComponent < 0.86 {
                visibleInk += 1
            }
        }
    }
    #expect(visibleInk > 250, "Diff header must retain branch and Watching files metadata")

    let topToolbarArea = NSRect(
        x: host.bounds.width - 420,
        y: host.bounds.height - LoffoMetrics.header,
        width: 420,
        height: LoffoMetrics.header)
    let toolbarBitmap = try #require(host.bitmapImageRepForCachingDisplay(in: topToolbarArea))
    host.cacheDisplay(in: topToolbarArea, to: toolbarBitmap)
    var toolbarInk = 0
    for y in 0..<toolbarBitmap.pixelsHigh {
        for x in 0..<toolbarBitmap.pixelsWide {
            guard let color = toolbarBitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            if color.redComponent < 0.86 || color.greenComponent < 0.86 || color.blueComponent < 0.86 {
                toolbarInk += 1
            }
        }
    }
    #expect(toolbarInk > 100, "Diff navigation and layout controls must occupy the window header")
}

@MainActor private func sidebarBitmap(_ host: NSView) throws -> Data {
    let area = NSRect(x: 88, y: 145, width: 236, height: 55)
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: area))
    host.cacheDisplay(in: area, to: bitmap)
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

@MainActor private struct QuickOpenTestHost: View {
    @ObservedObject var observed: QuickOpenTestObservation

    var body: some View {
        QuickOpenPanel(
            query: $observed.query, listing: observed.listing, navigationIndices: observed.navigationIndices,
            filesRevision: observed.revision,
            admission: observed.admission,
            onOpen: { path, revision in
                if observed.revision == revision { observed.openedPath = path }
            }, onDismiss: {})
    }
}

@MainActor private final class QuickOpenTestObservation: ObservableObject {
    @Published var openedPath: String?
    @Published var query = "file"
    let admission = WorkAdmission(maximumJobs: 1)
    lazy var navigationIndices = NavigationIndexStore(admission: admission)
    private(set) var listing: FileListing
    var revision: UUID { listing.id }
    @Published var files: [ProjectFile] {
        didSet { listing = FileListing(files: files, isLimited: false, usesGitIgnore: true) }
    }

    init(files: [ProjectFile]) {
        self.listing = FileListing(files: files, isLimited: false, usesGitIgnore: true)
        self.files = files
    }
}

@MainActor private func viewDescendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(viewDescendants)
}

@MainActor private func accessibleButton(_ view: NSView, path: String) -> AnyObject? {
    var elements = view.accessibilityChildren() ?? []
    var seen = Set<ObjectIdentifier>()
    while let next = elements.popLast() {
        let element = next as AnyObject
        guard seen.insert(ObjectIdentifier(element)).inserted else { continue }
        if element.accessibilityRole?() == .button && element.accessibilityLabel?() == path {
            return element
        }
        elements.append(contentsOf: element.accessibilityChildren?() ?? [])
    }
    return nil
}

@Test @MainActor func fileTreeArrowNavigationMovesFocusAndOpensOnReturn() async throws {
    if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
    let fixture = try GitFixture()
    let paths = (0..<64).map { String(format: "File%02d.swift", $0) }
    for path in paths {
        try "let value = 1\n".write(
            to: fixture.folder.url.appendingPathComponent(path), atomically: false, encoding: .utf8)
    }
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-qm", "file tree keyboard baseline"])

    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: fixture.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    let host = NSHostingView(rootView: WorkspaceView(model: model).environment(\.accessibilityEnabled, true))
    let window = NSWindow(
        contentRect: NSRect(x: 40, y: 40, width: 720, height: 540),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    defer {
        model.close()
        window.close()
    }
    let queriedWindow = await Task.detached {
        var windows: CFTypeRef?
        return AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows) == .success
    }.value
    try #require(queriedWindow)
    await model.open(fixture.folder.url)

    let firstPath = paths[0]
    let targetPath = paths[30]
    for _ in 0..<200 {
        host.layoutSubtreeIfNeeded()
        if accessibleButton(host, path: firstPath) != nil { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let first = try #require(accessibleButton(host, path: firstPath))
    try #require(first.accessibilityPerformPress?() == true)
    #expect(model.selected == firstPath)

    let sidebar = try #require(
        viewDescendants(host).compactMap { $0 as? NSScrollView }
            .first { $0.bounds.width > 100 && $0.bounds.width < 260 && $0.bounds.height > 200 })
    let initialScrollOffset = sidebar.contentView.bounds.minY
    let down = try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{F701}",
            charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))
    window.sendEvent(down)
    try await Task.sleep(for: .milliseconds(20))
    host.layoutSubtreeIfNeeded()
    #expect(
        abs(sidebar.contentView.bounds.minY - initialScrollOffset) < 1,
        "Moving focus to a visible row must preserve the current scroll offset")

    for _ in 0..<29 {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{F701}",
                charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))
        window.sendEvent(event)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.selected == firstPath, "Arrow navigation moves focus without opening files")
    #expect(sidebar.contentView.bounds.minY > 0, "The focused file must remain in the sidebar viewport")

    let enter = try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    window.sendEvent(enter)
    for _ in 0..<100 where model.selected != targetPath {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.selected == targetPath)
}

@Test @MainActor func fileTreeHorizontalArrowsExpandCollapseAndReturnToParent() async throws {
    if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
    let fixture = try GitFixture()
    let nestedFolder = fixture.folder.url.appendingPathComponent("src/nested", isDirectory: true)
    try FileManager.default.createDirectory(at: nestedFolder, withIntermediateDirectories: true)
    try "let value = 1\n".write(
        to: fixture.folder.url.appendingPathComponent("src/first.swift"),
        atomically: false, encoding: .utf8)
    try "let nested = 2\n".write(
        to: nestedFolder.appendingPathComponent("second.swift"), atomically: false, encoding: .utf8)
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-qm", "file tree horizontal navigation baseline"])

    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: fixture.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    let host = NSHostingView(rootView: WorkspaceView(model: model).environment(\.accessibilityEnabled, true))
    let window = NSWindow(
        contentRect: NSRect(x: 40, y: 40, width: 720, height: 540),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    defer {
        model.close()
        window.close()
    }
    let queriedWindow = await Task.detached {
        var windows: CFTypeRef?
        return AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows) == .success
    }.value
    try #require(queriedWindow)
    await model.open(fixture.folder.url)

    for _ in 0..<200 {
        host.layoutSubtreeIfNeeded()
        if accessibleButton(host, path: "src") != nil { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let sourceFolder = try #require(accessibleButton(host, path: "src"))
    try #require(sourceFolder.accessibilityPerformPress?() == true)
    let firstFile = "src/first.swift"
    for _ in 0..<100 where accessibleButton(host, path: firstFile) == nil {
        try await Task.sleep(for: .milliseconds(10))
        host.layoutSubtreeIfNeeded()
    }
    #expect(accessibleButton(host, path: firstFile) != nil)

    func send(_ keyCode: UInt16, character: String) async throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode))
        window.sendEvent(event)
        await Task.yield()
        host.layoutSubtreeIfNeeded()
    }

    try await send(123, character: "\u{F702}")
    for _ in 0..<100 where accessibleButton(host, path: firstFile) != nil {
        try await Task.sleep(for: .milliseconds(10))
        host.layoutSubtreeIfNeeded()
    }
    #expect(accessibleButton(host, path: firstFile) == nil, "Left collapses the focused directory")

    try await send(124, character: "\u{F703}")
    for _ in 0..<100 where accessibleButton(host, path: firstFile) == nil {
        try await Task.sleep(for: .milliseconds(10))
        host.layoutSubtreeIfNeeded()
    }
    #expect(accessibleButton(host, path: firstFile) != nil, "Right expands the focused directory")

    try await send(124, character: "\u{F703}")
    try await send(123, character: "\u{F702}")
    try await send(123, character: "\u{F702}")
    for _ in 0..<100 where accessibleButton(host, path: firstFile) != nil {
        try await Task.sleep(for: .milliseconds(10))
        host.layoutSubtreeIfNeeded()
    }
    #expect(
        accessibleButton(host, path: firstFile) == nil,
        "Left from a child returns to and collapses its parent")
    #expect(model.selected == nil, "Tree navigation never opens a file until Return")
}

private struct LayoutWorkspace: TestWorkspaceReading {
    let path: String
    var text = "export const greeting = \"你好 👩🏽‍💻 مرحبا\";\n"
    func files(in root: URL) -> FileListing {
        .init(files: [ProjectFile(path: path)], isLimited: false, usesGitIgnore: true)
    }
    func read(_ url: URL) -> TextSnapshot {
        .init(url: url, version: 1, text: text)
    }
    func baseline(in root: URL, path: String, workingText: String) -> ComparisonInput {
        .init(before: "", after: workingText, label: "fixture")
    }
}

@Test func changesRowsShowTheFilenameWithoutItsParentPath() {
    #expect(ChangedFileRowLabel.filename(for: "Sources/Feature/Reader.swift") == "Reader.swift")
    #expect(ChangedFileRowLabel.filename(for: "README.md") == "README.md")
}

@Test func changesRowsAlwaysShowBasenamesForDuplicateAndLongPaths() {
    #expect(ChangedFileRowLabel.filename(for: "Sources/Parser.swift") == "Parser.swift")
    #expect(ChangedFileRowLabel.filename(for: "Tests/Parser.swift") == "Parser.swift")
    #expect(
        ChangedFileRowLabel.filename(for: "Sources/RepositoryChangesSession.swift")
            == "RepositoryChangesSession.swift")
}

@Test @MainActor func changesKeyboardInspectsFullPathBeforeOpeningAndFollowsFocus() async throws {
    _ = NSApplication.shared
    let fixture = try GitFixture()
    let root = fixture.folder.url.resolvingSymlinksInPath()
    let paths = (0..<32).map { index in
        let prefix = String(format: "Repository%02d", index)
        return index == 1 || index == 24 ? prefix + "Session/Settings/Config.swift" : prefix + "Session.swift"
    }
    for (index, path) in paths.enumerated() {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "let version = \(index)\n".write(to: url, atomically: false, encoding: .utf8)
    }
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: fixture.git), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    await model.open(root)
    model.setDiff(true)
    let host = NSHostingView(rootView: WorkspaceView(model: model))
    let window = NSWindow(
        contentRect: NSRect(x: 40, y: 40, width: 720, height: 540),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    defer {
        model.close()
        window.close()
    }
    for _ in 0..<300 where model.changedFiles.count != paths.count {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(model.changedFiles.map(\.path) == paths)
    try await Task.sleep(for: .milliseconds(180))
    host.layoutSubtreeIfNeeded()
    let position = NSPoint(
        x: LoffoMetrics.rail + 55,
        y: host.bounds.height - LoffoMetrics.header
            - LoffoMetrics.reviewColumnHeader - 4 - LoffoMetrics.changesRow / 2)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let mouse = try #require(
            NSEvent.mouseEvent(
                with: type, location: position, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
        window.sendEvent(mouse)
    }
    try #require(model.selected == paths.first)
    try await Task.sleep(for: .milliseconds(100))
    func key(_ characters: String, _ code: UInt16) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: code))
        window.sendEvent(event)
    }
    let sidebar = try #require(
        viewDescendants(host).compactMap { $0 as? NSScrollView }.first {
            $0.bounds.width > 100 && $0.bounds.width < 240 && $0.bounds.height > 200
        })
    func isRowVisible(_ index: Int) -> Bool {
        let top = 4 + CGFloat(index) * LoffoMetrics.changesRow
        let viewport = sidebar.contentView.bounds
        return viewport.minY <= top + 1 && viewport.maxY >= top + LoffoMetrics.changesRow - 1
    }
    for _ in 0..<24 {
        try key("\u{F701}", 125)
        try await Task.sleep(for: .milliseconds(25))
    }
    try #require(model.selected == paths.first)
    #expect(isRowVisible(24))
    try key("i", 34)
    try await Task.sleep(for: .milliseconds(100))
    let tooltip = try #require(window.childWindows?.first { $0.isVisible })
    #expect(tooltip.accessibilityTitle() == paths[24])
    try key("\u{1b}", 53)
    try await Task.sleep(for: .milliseconds(60))
    #expect(window.childWindows?.contains { $0.isVisible } != true)
    try key("\r", 36)
    try #require(model.selected == paths[24])
    for _ in 0..<23 {
        try key("\u{F700}", 126)
        try await Task.sleep(for: .milliseconds(25))
    }
    try key("\r", 36)
    try #require(model.selected == paths[1])
    #expect(isRowVisible(1))
    for _ in 0..<400
    where model.presentation?.diff?.lines.contains(where: {
        $0.kind == .added && $0.text == "let version = 1\n"
    }) != true {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(
        model.presentation?.diff?.lines.contains { $0.kind == .added && $0.text == "let version = 1\n" }
            == true)
}

@Test @MainActor func compactMarkdownRestoresFocusedSelectionAcrossHiddenSourceEdits() async throws {
    _ = NSApplication.shared
    let parser = MarkdownPreviewParser()
    let original = (0..<230).map { "value-\($0)\n" }.joined()
    let updated = "new heading\n" + original
    var presentation = CodePresentation(text: original)
    func document(_ preview: Bool) -> some View {
        let current = presentation
        return MarkdownDocumentSurface(
            presentation: current, parser: parser, isPreviewing: .constant(preview),
            isWindowVisible: true, navigationID: nil
        ) { session in
            CodeEditor(presentation: current, readingSession: session)
        }
    }
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 450, height: 300),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: document(false))
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func findText(matching contents: String) -> NSTextView? {
        viewDescendants(host).compactMap { $0 as? NSTextView }.first { $0.string == contents }
    }
    for _ in 0..<200 where findText(matching: original) == nil {
        try await Task.sleep(for: .milliseconds(5))
    }
    let text = try #require(findText(matching: original))
    let scroll = try #require(text.enclosingScrollView)
    let originalSelection = (original as NSString).range(of: "value-55")
    text.setSelectedRange(originalSelection)
    window.makeFirstResponder(text)
    EditorSurface.scrollDocument(in: scroll, to: CGPoint(x: 0, y: 900))
    host.rootView = document(true)
    for _ in 0..<200 where findText(matching: original) != nil {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(findText(matching: original) == nil)
    presentation = CodePresentation(text: updated)
    host.rootView = document(false)
    let expectedSelection = (updated as NSString).range(of: "value-55")
    func restoredStateIsReady(_ text: NSTextView?) -> Bool {
        guard let text else { return false }
        return text.string == updated
            && text.selectedRange() == expectedSelection
            && text.enclosingScrollView?.contentView.bounds.minY == 900 + LoffoMetrics.line
            && window.firstResponder === text
    }
    for _ in 0..<200 where !restoredStateIsReady(findText(matching: updated)) {
        try await Task.sleep(for: .milliseconds(5))
    }
    let restored = try #require(findText(matching: updated))
    #expect(restored.selectedRange() == expectedSelection)
    #expect(restored.enclosingScrollView?.contentView.bounds.minY == 900 + LoffoMetrics.line)
    #expect(window.firstResponder === restored)
}

@Test @MainActor func fileTreeFocusStaysInsideIndentedRowWithoutBlueOutline() async throws {
    if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
    let fixture = try TemporaryFolder()
    let path = "Sources/Nested/Reader.swift"
    let model = WorkspaceModel(
        workspace: LayoutWorkspace(path: path), syntax: TreeSyntax(),
        diff: LineDiff(), observer: FileWatchHub())
    let host = NSHostingView(
        rootView: WorkspaceSidebar(
            model: model, filter: .constant(""), isCollapsed: false, openFile: { model.select($0) }
        )
        .environment(\.accessibilityEnabled, true))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 400),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    defer {
        model.close()
        window.close()
    }
    let queriedWindow = await Task.detached {
        var windows: CFTypeRef?
        return AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows) == .success
    }.value
    try #require(queriedWindow)
    await model.open(fixture.url)
    model.select(path)
    for _ in 0..<200 where accessibleButton(host, path: "Sources/Nested") == nil {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    let row = try #require(accessibleButton(host, path: "Sources/Nested"))
    try #require(row.accessibilityPerformPress?() == true)
    for _ in 0..<10 {
        host.layoutSubtreeIfNeeded()
        await Task.yield()
    }
    let screenFrame = try #require(row.accessibilityFrame?())
    let frame = host.convert(window.convertFromScreen(screenFrame), from: nil)
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
    func sample(_ point: CGPoint) throws -> NSColor {
        try #require(bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB))
    }
    let focus = try sample(CGPoint(x: frame.maxX - 12, y: frame.midY))
    let indentation = try sample(CGPoint(x: frame.minX + 8, y: frame.midY))
    #expect(abs(focus.redComponent - 0.93) < 0.02)
    #expect(indentation.redComponent > focus.redComponent + 0.02)
    var bluePixels = 0
    let region = frame.insetBy(dx: -4, dy: -4).intersection(host.bounds)
    for y in Int(region.minY * scale)..<Int(region.maxY * scale) {
        for x in Int(region.minX * scale)..<Int(region.maxX * scale) {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            if color.blueComponent > 0.85, color.redComponent < 0.75,
                color.greenComponent > 0.5, color.blueComponent - color.redComponent > 0.18
            {
                bluePixels += 1
            }
        }
    }
    #expect(bluePixels == 0, "System focus outline must not cover the row or its indentation")
    #expect(model.selected == path, "Moving directory focus must not change the selected document")
}

@Test func changedFileFocusDoesNotFollowAReplacementWithAnotherUnicodeSpelling() {
    let composed = ProjectFile(path: "Changes/é.swift")
    let decomposed = ProjectFile(path: "Changes/e\u{301}.swift")
    let before = ChangedFileRows(files: [composed])
    let after = ChangedFileRows(files: [decomposed])
    #expect(before[0].id != after[0].id)
    #expect(after.matchingIndex(0, path: composed.path) == nil)
    #expect(after.matchingIndex(0, path: decomposed.path) == 0)
}
