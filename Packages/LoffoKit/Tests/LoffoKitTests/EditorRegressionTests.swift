import AppKit
import LoffoDomain
import LoffoProcessing
import SwiftUI
import Testing

@testable import LoffoEditorUI

@Test @MainActor func sharedScrollBehaviorUsesCompactNativeControls() {
    _ = NSApplication.shared
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true

    let behavior = LoffoScrollBehavior()
    LoffoScrollAppearance.apply(to: scroll, behavior: behavior)

    #expect(scroll.scrollerStyle == .legacy)
    #expect(scroll.borderType == .noBorder)
    #expect(!scroll.drawsBackground)
    #expect(scroll.scrollerInsets.top == 0)
    #expect(scroll.scrollerInsets.left == 0)
    #expect(scroll.scrollerInsets.bottom == 0)
    #expect(scroll.scrollerInsets.right == 0)
    #expect(scroll.verticalScroller is LoffoScroller)
    #expect(scroll.horizontalScroller is LoffoScroller)
    #expect(scroll.verticalScroller?.controlSize == .mini)
    #expect(LoffoScroller.thumbThickness == 5)
    behavior.detach()
}

@Test @MainActor func removingSwiftUIScrollerDisconnectsItsIdleTaskAndBoundsObserver() async throws {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 320, height: 240)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    var boundScroll: NSScrollView?
    let host = NSHostingView(
        rootView: LoffoScrollView(onScrollView: { boundScroll = $0 }) {
            Color.clear.frame(width: 260, height: 1_500)
        })
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    for _ in 0..<50 where boundScroll == nil {
        try await Task.sleep(for: .milliseconds(10))
    }
    let scroll = try #require(boundScroll)
    let bar = try #require(scroll.verticalScroller as? LoffoScroller)
    bar.noteActivity()
    let task = try #require(bar.idleTask)
    window.contentView = NSView(frame: frame)
    #expect(task.isCancelled)
    NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    #expect(bar.idleTask == nil)
}

@Test @MainActor func sharedScrollBehaviorUnifiesNativeStyleAcrossSystemPreferences() {
    _ = NSApplication.shared
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .legacy
    let behavior = LoffoScrollBehavior()
    LoffoScrollAppearance.apply(to: scroll, behavior: behavior)
    #expect(scroll.scrollerStyle == .legacy)
    behavior.detach()
}

@Test @MainActor func visibleScrollerThumbsReceiveMouseHitsOnBothAxes() throws {
    _ = NSApplication.shared
    let window = NSWindow(
        contentRect: NSRect(x: 100, y: 100, width: 400, height: 300),
        styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let scroll = NSScrollView(frame: NSRect(origin: .zero, size: window.frame.size))
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 1800))
    window.contentView = scroll
    let behavior = LoffoScrollBehavior()
    LoffoScrollAppearance.apply(to: scroll, behavior: behavior)
    window.orderBack(nil)
    scroll.tile()
    for bar in [scroll.verticalScroller, scroll.horizontalScroller] {
        let bar = try #require(bar)
        #expect(bar is LoffoScroller)
        #expect(!bar.isHidden && bar.isEnabled && bar.alphaValue == 1)
        let knob = bar.rect(for: .knob)
        #expect(!knob.isEmpty)
        let center = bar.convert(NSPoint(x: knob.midX, y: knob.midY), to: nil)
        #expect(scroll.hitTest(center) === bar)
        #expect(bar.testPart(center) == .knob)
    }
    behavior.detach()
}

@Test @MainActor func reducedMotionHidesThumbImmediatelyAndRetainsItsInputLane() throws {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    scroll.hasVerticalScroller = true
    scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 1_200))
    let behavior = LoffoScrollBehavior()
    behavior.attach(to: scroll)
    defer { behavior.detach() }
    scroll.tile()
    let thumb = try #require(scroll.verticalScroller as? LoffoScroller)
    thumb.hideThumb(reduceMotion: true)
    #expect(thumb.alphaValue == 0 && !thumb.isHidden)
    let knob = thumb.rect(for: .knob)
    let center = thumb.convert(NSPoint(x: knob.midX, y: knob.midY), to: scroll)
    #expect(scroll.hitTest(center) === thumb)
    thumb.noteActivity()
    #expect(thumb.alphaValue == 1)
}

@Test @MainActor func sharedScrollerThumbFadesAfterOneSecondWithoutHidingItsHitLane() async throws {
    _ = NSApplication.shared
    let window = NSWindow(
        contentRect: NSRect(x: 100, y: 100, width: 400, height: 300),
        styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let scroll = NSScrollView(frame: NSRect(origin: .zero, size: window.frame.size))
    scroll.hasVerticalScroller = true
    scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 1_200))
    window.contentView = scroll
    let behavior = LoffoScrollBehavior()
    LoffoScrollAppearance.apply(to: scroll, behavior: behavior)
    window.orderBack(nil)
    scroll.tile()
    scroll.layoutSubtreeIfNeeded()
    let scroller = try #require(scroll.verticalScroller as? LoffoScroller)
    #expect(scroller.isEnabled)

    scroll.contentView.scroll(to: NSPoint(x: 0, y: 240))
    scroll.reflectScrolledClipView(scroll.contentView)
    NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    #expect(scroller.alphaValue == 1)
    try await Task.sleep(for: .milliseconds(1_150))
    #expect(scroller.alphaValue == 0)
    #expect(!scroller.isHidden, "The native hit lane must remain available when the thumb is faded")
    let knob = scroller.rect(for: .knob)
    let center = scroller.convert(NSPoint(x: knob.midX, y: knob.midY), to: nil)
    #expect(scroll.hitTest(center) === scroller, "An idle thumb must still receive the next pointer event")
    behavior.detach()
}

@Test @MainActor func continuousScrollReusesIdleTasksAndHonorsLastActivityOnBothAxes() async throws {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 200))
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 900))
    let behavior = LoffoScrollBehavior()
    behavior.attach(to: scroll)
    defer { behavior.detach() }
    scroll.tile()
    let bars = try [
        #require(scroll.verticalScroller as? LoffoScroller),
        #require(scroll.horizontalScroller as? LoffoScroller),
    ]
    for bar in bars { bar.noteActivity() }
    let initialTasks = try bars.map { try #require($0.idleTask) }
    try await Task.sleep(for: .milliseconds(600))
    for _ in 0..<1_000 {
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }
    for (bar, initial) in zip(bars, initialTasks) {
        #expect(bar.idleTask == initial)
    }
    try await Task.sleep(for: .milliseconds(600))
    for (bar, initial) in zip(bars, initialTasks) {
        #expect(bar.alphaValue == 1 && bar.idleTask == initial)
    }
    for task in initialTasks { await task.value }
    #expect(bars.allSatisfy { $0.idleTask == nil })
    for bar in bars { bar.noteActivity() }
    try await Task.sleep(for: .milliseconds(250))
    #expect(bars.allSatisfy { $0.alphaValue == 1 }, "Input during the fade must keep both thumbs visible")
    let renewedTasks = try bars.map { try #require($0.idleTask) }
    behavior.detach()
    #expect(renewedTasks.allSatisfy { $0.isCancelled })
    #expect(bars.allSatisfy { $0.idleTask == nil && $0.alphaValue == 1 })
}

@Test @MainActor func sharedScrollerThumbHidesAfterInitialIdleWithoutPriorScrolling() async throws {
    _ = NSApplication.shared
    let window = NSWindow(
        contentRect: NSRect(x: 100, y: 100, width: 400, height: 300),
        styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let scroll = NSScrollView(frame: NSRect(origin: .zero, size: window.frame.size))
    scroll.hasVerticalScroller = true
    scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 1_200))
    window.contentView = scroll
    let behavior = LoffoScrollBehavior()
    LoffoScrollAppearance.apply(to: scroll, behavior: behavior)
    window.orderBack(nil)
    scroll.tile()
    scroll.layoutSubtreeIfNeeded()
    LoffoScrollAppearance.apply(to: scroll, behavior: behavior)
    let scroller = try #require(scroll.verticalScroller as? LoffoScroller)
    #expect(scroller.isEnabled && scroller.alphaValue == 1)

    let fadeDeadline = ContinuousClock.now + .seconds(3)
    while scroller.alphaValue != 0, ContinuousClock.now < fadeDeadline {
        try await Task.sleep(for: .milliseconds(25))
    }

    #expect(scroller.alphaValue == 0)
    #expect(!scroller.isHidden, "The native hit lane must remain available after the initial fade")
    behavior.detach()
}

@Test @MainActor func linkedDiffViewportsSyncVerticalPositionAndKeepHorizontalOffsets() {
    _ = NSApplication.shared
    func scrollView() -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 160))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 1_200))
        scroll.documentView = document
        return scroll
    }
    let before = scrollView()
    let after = scrollView()
    let link = LinkedEditorViewport()
    link.attach(before, side: .before)
    link.attach(after, side: .after)
    before.contentView.scroll(to: NSPoint(x: 140, y: 360))
    after.contentView.scroll(to: NSPoint(x: 22, y: 0))

    link.synchronize(from: before, side: .before)

    #expect(after.contentView.bounds.minY == 360)
    #expect(after.contentView.bounds.minX == 22)
}

@Test @MainActor func splitRestorationUsesActualTextOrNewerUserScrollInEitherCompletionOrder() {
    _ = NSApplication.shared
    func pane() -> NSScrollView {
        let view = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 160))
        view.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 1200))
        return view
    }
    for realSide in [CodeDiffSide.before, .after] {
        for realFirst in [false, true] {
            for scrollWhileWaiting in [false, true] {
                let before = pane()
                let after = pane()
                let link = LinkedEditorViewport()
                link.attach(before, side: .before, restoresPosition: true)
                link.attach(after, side: .after, restoresPosition: true)
                let blankSide: CodeDiffSide = realSide == .before ? .after : .before
                let order = realFirst ? [realSide, blankSide] : [blankSide, realSide]
                for (index, side) in order.enumerated() {
                    let view = side == .before ? before : after
                    let x: CGFloat = side == .before ? 40 : 120
                    view.contentView.scroll(to: CGPoint(x: x, y: side == realSide ? 360 : 300))
                    link.didPresent(side: side, hasSourceLine: side == realSide, hadFocus: side == blankSide)
                    if index == 0 && scrollWhileWaiting {
                        view.contentView.scroll(to: CGPoint(x: x, y: 520))
                        link.synchronize(from: view, side: side)
                    }
                }
                let expectedY: CGFloat = scrollWhileWaiting ? 520 : 360
                #expect(before.contentView.bounds.origin == CGPoint(x: 40, y: expectedY))
                #expect(after.contentView.bounds.origin == CGPoint(x: 120, y: expectedY))
            }
        }
    }
}

@Test @MainActor func nativeSelectionLeaseDefersRefreshAndCopiesVisibleCode() async throws {
    _ = NSApplication.shared
    let initial = "const a = 'é';\nconst b = 1;\n"
    let updated = "// inserted\nconst a = 'e\u{301}';\nconst b = 1;\n"
    let host = NSHostingView(
        rootView: CodeEditor(
            presentation: CodePresentation(
                text: initial, syntax: [SyntaxSpan(range: NSRange(location: 0, length: 5), kind: .keyword)]),
            accessibilityName: "src/邮件/long-source-name.ts"))
    let window = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 900, height: 500),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    var editor: TrackingTextView?
    for _ in 0..<100 {
        host.layoutSubtreeIfNeeded()
        editor = descendants(host).compactMap { $0 as? TrackingTextView }.first
        if editor?.string == initial { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let text = try #require(editor)
    #expect(Array(text.string.utf8) == Array(initial.utf8))
    #expect(text.textLayoutManager != nil)
    #expect(text.accessibilityLabel() == "src/邮件/long-source-name.ts")
    let keywordColor =
        (text.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?
        .usingColorSpace(.sRGB)
    #expect(keywordColor != nil)
    #expect((keywordColor?.redComponent ?? 0) > 0.6)
    #expect((keywordColor?.blueComponent ?? 0) > 0.9)
    text.setSelectedRange(NSRange(location: 0, length: initial.utf16.count))
    text.isTrackingSelection = true
    host.rootView = CodeEditor(presentation: CodePresentation(text: updated))
    try await Task.sleep(for: .milliseconds(100))
    #expect(Array(text.string.utf8) == Array(initial.utf8))
    #expect(text.selectedRange().length == initial.utf16.count)
    let clipboard = NSPasteboard(name: NSPasteboard.Name("loffo-tests-\(UUID())"))
    defer { clipboard.releaseGlobally() }
    clipboard.declareTypes([.string], owner: nil)
    #expect(text.writeSelection(to: clipboard, type: .string))
    #expect(clipboard.string(forType: .string).map { Array($0.utf8) } == Array(initial.utf8))
    text.isTrackingSelection = false
    text.selectionEnded?()
    for _ in 0..<100 where !text.string.utf8.elementsEqual(updated.utf8) {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(Array(text.string.utf8) == Array(updated.utf8))
    #expect(NSMaxRange(text.selectedRange()) <= updated.utf16.count)
}

@Test @MainActor func largeFixedHeightDocumentScrollsAndCopiesTheLastUnicodeLine() async throws {
    _ = NSApplication.shared
    let source =
        (0..<20_000).map {
            "let value\($0) = \"中文\"" + ($0.isMultiple(of: 2) ? "\r\n" : "\n")
        }.joined() + "👩🏽‍💻 final line"
    let snapshot = TextSnapshot(
        url: URL(fileURLWithPath: "/reading.ts"), version: 1,
        content: try TextLimits.decodeIndexed(Data(source.utf8)))
    let host = NSHostingView(rootView: CodeEditor(presentation: CodePresentation(reading: snapshot)))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    for _ in 0..<300 {
        host.layoutSubtreeIfNeeded()
        if descendants(host).compactMap({ $0 as? NSTextView }).first?.string == source { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let text = try #require(descendants(host).compactMap { $0 as? TrackingTextView }.first)
    #expect(text.string == source)
    #expect(!text.isVerticallyResizable)
    let scroll = try #require(text.enclosingScrollView)
    let manager = try #require(text.textLayoutManager)
    let content = try #require(manager.textContentManager)
    let maximum = max(0, text.frame.height - scroll.contentView.bounds.height)
    let selected = (source as NSString).range(of: "value50")
    text.setSelectedRange(selected)
    for index in 0..<100 {
        let y = CGFloat(index) * 20 + 4
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        manager.textViewportLayoutController.layoutViewport()
        let viewport = try #require(manager.textViewportLayoutController.viewportRange)
        let offset = content.offset(from: content.documentRange.location, to: viewport.location)
        let line = (source as NSString).substring(to: offset).reduce(1) { $1.isNewline ? $0 + 1 : $0 }
        #expect(abs(line - (index + 1)) <= 2)
        #expect(text.selectedRange() == selected)
    }
    for (fraction, minimumLine, maximumLine) in [
        (0.0, 1, 3), (0.5, 9_900, 10_100), (1.0, 19_900, 20_001), (0.0, 1, 3),
    ] {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: maximum * fraction))
        scroll.reflectScrolledClipView(scroll.contentView)
        if fraction == 0, let immediate = manager.textViewportLayoutController.viewportRange {
            let immediateOffset = content.offset(from: content.documentRange.location, to: immediate.location)
            #expect(immediateOffset < 100, "Returning to the top must immediately relocate the viewport")
        }
        manager.textViewportLayoutController.layoutViewport()
        let viewport = try #require(manager.textViewportLayoutController.viewportRange)
        let offset = content.offset(from: content.documentRange.location, to: viewport.location)
        let prefix = (source as NSString).substring(to: offset)
        let line = prefix.reduce(1) { $1.isNewline ? $0 + 1 : $0 }
        #expect(line >= minimumLine && line <= maximumLine)
        if fraction == 0.5 {
            let target = (source as NSString).range(of: "let value10000")
            let hit = text.characterIndexForInsertion(at: NSPoint(x: 25, y: 200_014))
            #expect(abs(hit - target.location) <= 1)
        }
    }
    window.makeFirstResponder(text)
    text.scrollToEndOfDocument(nil)
    #expect(scroll.contentView.bounds.minY > maximum - 2 * scroll.contentView.bounds.height)
    text.scrollToBeginningOfDocument(nil)
    #expect(scroll.contentView.bounds.minY < 2 * scroll.contentView.bounds.height)
    let expected = "👩🏽‍💻 final line"
    let selection = (source as NSString).range(of: expected, options: .backwards)
    text.setSelectedRange(selection)
    let clipboard = NSPasteboard(name: NSPasteboard.Name("loffo-tests-\(UUID())"))
    defer { clipboard.releaseGlobally() }
    clipboard.declareTypes([.string], owner: nil)
    #expect(text.writeSelection(to: clipboard, type: .string))
    #expect(clipboard.string(forType: .string) == expected)
    text.scrollToEndOfDocument(nil)
    let previousOrigin = scroll.contentView.bounds.origin
    let refined = CodePresentation(
        reading: snapshot,
        highlights: SyntaxHighlights(spans: [.init(range: selection, kind: .keyword)], isLimited: false))
    host.rootView = CodeEditor(presentation: refined)
    let storage = try #require(text.textStorage)
    func keywordIsVisible() -> Bool {
        let color =
            (storage.attribute(.foregroundColor, at: selection.location, effectiveRange: nil) as? NSColor)?
            .usingColorSpace(.sRGB)
        return (color?.redComponent ?? 0) > 0.6 && (color?.blueComponent ?? 0) > 0.9
    }
    for _ in 0..<200 where !keywordIsVisible() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(keywordIsVisible())
    #expect(text.selectedRange() == selection)
    #expect(scroll.contentView.bounds.origin == previousOrigin)
    let short = "first\r\n第二行\nlast"
    host.rootView = CodeEditor(presentation: CodePresentation(text: short))
    for _ in 0..<200 where text.string != short { try await Task.sleep(for: .milliseconds(10)) }
    #expect(text.string == short)
    for _ in 0..<100 where scroll.contentView.bounds.minY != 0 {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(scroll.contentView.bounds.minY == 0)
    #expect(text.frame.height >= scroll.contentView.bounds.height)
}

@Test @MainActor func diffGutterNeverOverlapsToolbarOrUnindentedCode() async throws {
    _ = NSApplication.shared
    let lines = [
        DiffLine(text: "return {\n", kind: .removed, oldNumber: 1, newNumber: nil),
        DiffLine(text: "return value\n", kind: .added, oldNumber: nil, newNumber: 1),
        DiffLine(text: "}\n", kind: .context, oldNumber: 2, newNumber: 2),
    ]
    let result = DiffResult(lines: lines, isCoarse: false)
    let projection = UnifiedProjection(result: result)
    let host = NSHostingView(
        rootView: VStack(spacing: 0) {
            Text("Toolbar").frame(height: 54)
            CodeEditor(
                presentation: CodePresentation(text: projection.text, diff: result, rows: projection.rows))
        })
    let window = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 1000, height: 600),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    var editor: TrackingTextView?
    for _ in 0..<100 {
        host.layoutSubtreeIfNeeded()
        editor = descendants(host).compactMap { $0 as? TrackingTextView }.first
        if editor?.string == projection.text { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let text = try #require(editor)
    let scroll = try #require(text.enclosingScrollView)
    let surface = try #require(scroll.superview as? EditorSurface)
    let ruler = surface.gutter
    let rulerFrame = ruler.convert(ruler.bounds, to: host)
    let editorFrame = surface.convert(surface.bounds, to: host)
    #expect(editorFrame.contains(rulerFrame))
    let viewportInWindow = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
    let first = window.convertFromScreen(
        text.firstRect(forCharacterRange: NSRange(location: 1, length: 1), actualRange: nil))
    let second = window.convertFromScreen(
        text.firstRect(forCharacterRange: NSRange(location: 10, length: 1), actualRange: nil))
    let rulerInWindow = ruler.convert(ruler.bounds, to: nil)
    // Separate clipped sibling frames must remain disjoint even during horizontal scrolling.
    #expect(abs(first.minX - rulerInWindow.maxX - 25) < 1)
    #expect(first.minX >= viewportInWindow.minX + 10)
    #expect(abs(first.minX - second.minX) < 1)
    #expect(abs(abs(first.minY - second.minY) - 20) < 1)
}

@Test @MainActor func horizontalScrollAndModeSwitchKeepGlyphsOutsideGutter() async throws {
    _ = NSApplication.shared
    let longLine = "export const value = '" + String(repeating: "content", count: 100) + "';\n"
    let result = DiffResult(
        lines: [
            DiffLine(text: longLine, kind: .removed, oldNumber: 1, newNumber: nil),
            DiffLine(text: "return value;\n", kind: .added, oldNumber: nil, newNumber: 1),
        ], isCoarse: false)
    let projection = UnifiedProjection(result: result)
    let reading = CodePresentation(text: longLine)
    let comparison = CodePresentation(text: projection.text, diff: result, rows: projection.rows)
    let host = NSHostingView(rootView: CodeEditor(presentation: reading))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    for _ in 0..<100 {
        host.layoutSubtreeIfNeeded()
        if descendants(host).compactMap({ $0 as? NSTextView }).first?.string == reading.text { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let surface = try #require(descendants(host).compactMap { $0 as? EditorSurface }.first)
    let scroll = surface.scroll
    let text = try #require(scroll.documentView as? NSTextView)
    #expect(text.frame.width > scroll.contentView.bounds.width)
    for presentation in [comparison, reading, comparison] {
        scroll.contentView.scroll(to: NSPoint(x: 240, y: 0))
        host.rootView = CodeEditor(presentation: presentation)
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if (scroll.documentView as? NSTextView)?.string == presentation.text { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        host.layoutSubtreeIfNeeded()
        #expect(surface.gutter.frame.maxX == scroll.frame.minX)
        #expect(surface.gutter.frame.width == (presentation.diff == nil ? 48 : 118))
        #expect(scroll.frame.maxX == surface.bounds.maxX)
        #expect(abs(scroll.contentView.bounds.minX) < 1)
        #expect(scroll.layer?.masksToBounds == true)
        #expect(scroll.contentView.layer?.masksToBounds == true)
        #expect(scroll.contentView.layer?.mask == nil)
        let clip = scroll.contentView.convert(scroll.contentView.bounds, to: scroll)
        let scroller = try #require(scroll.verticalScroller)
        if !scroller.isHidden {
            #expect(clip.maxX <= scroller.frame.minX)
            #expect(scroller.frame.maxX == scroll.bounds.maxX)
        }
        let rulerFrame = surface.gutter.frame
        scroll.contentView.scroll(to: NSPoint(x: 180, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        host.layoutSubtreeIfNeeded()
        #expect(surface.gutter.frame == rulerFrame)
        let clipInSurface = scroll.contentView.convert(scroll.contentView.bounds, to: surface)
        #expect(clipInSurface.minX >= rulerFrame.maxX)
        // Render the hierarchy in both positions; glyphs cannot enter the ruler's clipped sibling.
        let before = try #require(surface.gutter.bitmapImageRepForCachingDisplay(in: surface.gutter.bounds))
        surface.gutter.cacheDisplay(in: surface.gutter.bounds, to: before)
        let headingArea = NSRect(x: 118, y: 4, width: surface.bounds.width - 118, height: 20)
        let headingBefore = try #require(surface.bitmapImageRepForCachingDisplay(in: headingArea))
        if presentation.diff != nil { surface.cacheDisplay(in: headingArea, to: headingBefore) }
        scroll.contentView.scroll(to: NSPoint(x: 360, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        let after = try #require(surface.gutter.bitmapImageRepForCachingDisplay(in: surface.gutter.bounds))
        surface.gutter.cacheDisplay(in: surface.gutter.bounds, to: after)
        if presentation.diff != nil {
            let headingAfter = try #require(surface.bitmapImageRepForCachingDisplay(in: headingArea))
            surface.cacheDisplay(in: headingArea, to: headingAfter)
            #expect(
                headingBefore.representation(using: .png, properties: [:])
                    == headingAfter.representation(using: .png, properties: [:]))
        }
        #expect(
            before.representation(using: .png, properties: [:])
                == after.representation(using: .png, properties: [:]))
    }
    host.rootView = CodeEditor(presentation: comparison, navigation: CodeNavigation(line: 1))
    try await Task.sleep(for: .milliseconds(40))
    #expect(surface.gutter.frame.maxX == scroll.frame.minX)
}

@Test @MainActor func virtualHunkHeaderNeverInheritsFirstSourceLineColor() throws {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 500, height: 100))
    scroll.drawsBackground = false
    let surface = EditorSurface(scroll: scroll, gutterWidth: 118)
    surface.frame = NSRect(x: 0, y: 0, width: 500, height: 100)
    let window = NSWindow(contentRect: surface.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = surface
    window.orderBack(nil)
    defer { window.close() }
    func colors(_ kind: DiffKind) throws -> [NSColor] {
        let line = DiffLine(text: "value\n", kind: kind, oldNumber: 1, newNumber: 1)
        surface.gutter.diffLines = [line]
        surface.gutter.displayRows = [PresentedLine(line: nil, heading: "@@"), PresentedLine(line: line)]
        surface.needsDisplay = true
        surface.layoutSubtreeIfNeeded()
        let bitmap = try #require(surface.bitmapImageRepForCachingDisplay(in: surface.bounds))
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / surface.bounds.width
        return try [12, 32].map { y in
            try #require(
                bitmap.colorAt(x: Int(125 * scale), y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB))
        }
    }
    let added = try colors(.added)
    let removed = try colors(.removed)
    #expect(added[0] == removed[0])
    #expect(added[1] != removed[1])
}

@Test @MainActor func verticalScrollKeepsCodeVisibleAcrossTheViewport() async throws {
    _ = NSApplication.shared
    let source = (0..<150).map { "let visibleLine\($0) = \($0)\n" }.joined()
    let host = NSHostingView(rootView: CodeEditor(presentation: CodePresentation(text: source)))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    var surface: EditorSurface?
    for _ in 0..<100 {
        host.layoutSubtreeIfNeeded()
        surface = descendants(host).compactMap { $0 as? EditorSurface }.first
        if (surface?.scroll.documentView as? NSTextView)?.string == source { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let editor = try #require(surface)
    let scroll = editor.scroll
    for offset: CGFloat in [0, 240, 480] {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scroll.reflectScrolledClipView(scroll.contentView)
        editor.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let area = NSRect(x: 80, y: 260, width: 300, height: 180)
        let bitmap = try #require(editor.bitmapImageRepForCachingDisplay(in: area))
        editor.cacheDisplay(in: area, to: bitmap)
        var darkPixels = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.redComponent < 0.6 && color.greenComponent < 0.6 && color.blueComponent < 0.6 {
                    darkPixels += 1
                }
            }
        }
        #expect(darkPixels > 100, "Text must remain visible near the bottom after scrolling to \(offset)")
    }
}

@Test @MainActor func resizingWindowDecoratesNewlyVisibleSyntax() async throws {
    _ = NSApplication.shared
    let line = "keyword value\n"
    let source = String(repeating: line, count: 80)
    let spans = (0..<80).map {
        SyntaxSpan(range: NSRange(location: $0 * line.utf16.count, length: 7), kind: .keyword)
    }
    let presentation = CodePresentation(text: source, syntax: spans)
    let host = NSHostingView(rootView: CodeEditor(presentation: presentation))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 180),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    for _ in 0..<200 {
        host.layoutSubtreeIfNeeded()
        if descendants(host).compactMap({ $0 as? NSTextView }).first?.string == source { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let text = try #require(descendants(host).compactMap { $0 as? NSTextView }.first)
    window.setContentSize(NSSize(width: 900, height: 600))
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    let color = try #require(
        (text.textStorage?.attribute(.foregroundColor, at: 20 * line.utf16.count, effectiveRange: nil)
            as? NSColor)?.usingColorSpace(.sRGB))
    #expect(color.redComponent > 0.6 && color.blueComponent > 0.9)
    let storage = try #require(text.textStorage)
    let counter = StorageEditCounter()
    counter.storage = storage
    let observer = NotificationCenter.default.addObserver(
        forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: .main
    ) { _ in
        MainActor.assumeIsolated {
            counter.count += 1
            counter.units += counter.storage?.editedRange.length ?? 0
        }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    for width in 901...910 {
        window.setContentSize(NSSize(width: width, height: 600))
        host.layoutSubtreeIfNeeded()
    }
    #expect(counter.count == 0, "Width-only resize must not repeatedly decorate the same visible lines")
    let scroll = try #require(text.enclosingScrollView)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 20))
    scroll.reflectScrolledClipView(scroll.contentView)
    #expect(counter.units < 100, "One-line scrolling should update only newly visible text")
    let lastVisibleLine = min(79, Int(scroll.contentView.bounds.maxY / 20))
    let scrolledColor = try #require(
        (storage.attribute(.foregroundColor, at: lastVisibleLine * line.utf16.count, effectiveRange: nil)
            as? NSColor)?.usingColorSpace(.sRGB))
    #expect(scrolledColor.redComponent > 0.6 && scrolledColor.blueComponent > 0.9)
    let updatedTheme = EditorSyntaxTheme(colors: [.keyword: "00CC00"])
    host.rootView = CodeEditor(presentation: presentation, syntaxTheme: updatedTheme)
    for _ in 0..<100 {
        let updated =
            (storage.attribute(.foregroundColor, at: 20 * line.utf16.count, effectiveRange: nil)
            as? NSColor)?.usingColorSpace(.sRGB)
        if updated?.greenComponent
            == NSColor(updatedTheme.color(for: .keyword)).usingColorSpace(.sRGB)?.greenComponent
        {
            break
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    let updated = try #require(
        (storage.attribute(.foregroundColor, at: 20 * line.utf16.count, effectiveRange: nil)
            as? NSColor)?.usingColorSpace(.sRGB))
    let expected = try #require(NSColor(updatedTheme.color(for: .keyword)).usingColorSpace(.sRGB))
    #expect(abs(updated.greenComponent - expected.greenComponent) < 0.01)
    #expect(abs(updated.redComponent - expected.redComponent) < 0.01)
}

@MainActor private final class StorageEditCounter {
    var count = 0
    var units = 0
    weak var storage: NSTextStorage?
}

@Test @MainActor func newerPresentationNeverAppliesAnOlderPendingPatch() async throws {
    _ = NSApplication.shared
    let text = TrackingTextView(usingTextLayoutManager: true)
    let scroll = NSScrollView()
    scroll.documentView = text
    let surface = EditorSurface(scroll: scroll, gutterWidth: 48)
    let coordinator = CodeEditor.Coordinator()
    coordinator.connect(text, surface: surface)
    defer { coordinator.disconnect() }
    let stale = CodePresentation(text: String(repeating: "stale content\n", count: 8_000))
    let latest = CodePresentation(text: "latest content\n")
    coordinator.submit(stale, theme: .standard)
    coordinator.submit(latest, theme: .standard)
    var observedStale = false
    for _ in 0..<300 {
        if text.string == stale.text { observedStale = true }
        if text.string == latest.text { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(!observedStale)
    #expect(text.string == latest.text)
}

@Test @MainActor func editorNavigationWaitsForItsDocumentAndStopsAtTheLastViewport() async throws {
    _ = NSApplication.shared
    let admission = WorkAdmission(maximumJobs: 1)
    let cache = EditorContentIndexCache(admission: admission)
    let short = CodePresentation(text: "First document")
    let long = CodePresentation(text: (0..<120).map { "line \($0)" }.joined(separator: "\n"))
    func editor(_ value: CodePresentation, _ navigation: CodeNavigation? = nil) -> CodeEditor {
        CodeEditor(
            presentation: value, navigation: navigation, processingAdmission: admission,
            editorContentIndexCache: cache)
    }
    let host = NSHostingView(rootView: editor(short))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func editorSurface(_ view: NSView) -> EditorSurface? {
        if let surface = view as? EditorSurface { return surface }
        return view.subviews.lazy.compactMap(editorSurface).first
    }
    host.layoutSubtreeIfNeeded()
    let surface = try #require(editorSurface(host))
    let clip = surface.scroll.contentView
    let text = try #require(surface.scroll.documentView as? NSTextView)
    for _ in 0..<200 where text.string != short.text { try await Task.sleep(for: .milliseconds(5)) }
    #expect(text.string == short.text)

    let admissionPermit = try await admission.acquire(bytes: 1)
    host.rootView = editor(long, CodeNavigation(line: 40))
    for _ in 0..<200 where await cache.diagnosticSubscriberCount == 0 {
        try await Task.sleep(for: .milliseconds(5))
    }
    let waitingOrigin = clip.bounds.minY
    await admissionPermit.release()
    #expect(waitingOrigin == 0)
    for _ in 0..<200 where text.string != long.text { try await Task.sleep(for: .milliseconds(5)) }
    #expect(text.string == long.text)
    #expect(abs(clip.bounds.minY - 800) < 1)

    host.rootView = editor(long, CodeNavigation(line: 119))
    for _ in 0..<200 where clip.bounds.minY < 801 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(clip.bounds.contains(NSPoint(x: clip.bounds.midX, y: 119 * 20 + 8)))
    #expect(abs(clip.bounds.maxY - text.frame.maxY) <= 0.5)
}

@Test @MainActor func repeatedEditorUpdatesAndClosingOneColumnPreserveOtherIndexSubscriber() async throws {
    _ = NSApplication.shared
    let admission = WorkAdmission(maximumJobs: 1)
    let cache = EditorContentIndexCache(admission: admission)
    let surfaces = (0..<2).map { _ in EditorSurface(scroll: NSScrollView(), gutterWidth: 48) }
    let editors = surfaces.map { surface in
        let text = TrackingTextView(usingTextLayoutManager: true)
        surface.scroll.documentView = text
        let coordinator = CodeEditor.Coordinator(processingAdmission: admission, contentIndexCache: cache)
        coordinator.connect(text, surface: surface)
        return coordinator
    }
    defer { for editor in editors { editor.disconnect() } }
    let document = CodePresentation(text: String(repeating: "let a = 1\n", count: 500))
    let admissionPermit = try await admission.acquire(bytes: 1)
    for editor in editors { editor.submit(document, theme: .standard) }
    for _ in 0..<500 where await cache.diagnosticSubscriberCount < 2 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await cache.diagnosticSubscriberCount == 2)
    for _ in 0..<10 { editors[1].submit(document, theme: .standard) }
    editors[0].disconnect()
    for _ in 0..<500 where await cache.diagnosticSubscriberCount != 1 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await cache.diagnosticSubscriberCount == 1)
    await admissionPermit.release()
    let text = try #require(surfaces[1].scroll.documentView as? NSTextView)
    for _ in 0..<500 where text.string != document.text { try await Task.sleep(for: .milliseconds(2)) }
    #expect(text.string == document.text)
    #expect((surfaces[0].scroll.documentView as? NSTextView)?.string == "")
    #expect(await cache.diagnosticBuildCount == 1)
}
