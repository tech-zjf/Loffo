import AppKit
import LoffoDocument
import LoffoDomain
import SwiftUI
import Testing

@testable import LoffoEditorUI
@testable import LoffoFeatures

@Test func markdownPreviewRetainsSemanticRowsThroughEdits() throws {
    func rows(_ text: [String]) -> [MarkdownPreviewRow] {
        text.map { MarkdownPreviewRow(block: .paragraph([MarkdownInline(text: $0)])) }
    }
    let old = rows(["Start", "A", "B", "C", "End"])
    let inserted = try MarkdownPreviewShift(from: old, to: rows(["Intro", "Title"]) + old)
    #expect(inserted.destination(for: 0) == 0)
    #expect(inserted.destination(for: 3) == 5)
    let deleted = try MarkdownPreviewShift(from: old, to: rows(["Start", "C", "End"]))
    #expect(deleted.destination(for: 2) == 1)
    #expect(deleted.destination(for: 4) == 2)
    #expect(try MarkdownPreviewShift(from: old, to: []).destination(for: 2) == nil)
    #expect(try MarkdownPreviewShift(from: old, to: old + rows(["After"])).destination(for: 3) == 3)
}

@MainActor private func markdownDescendants<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] {
    ([view as? T].compactMap { $0 }) + view.subviews.flatMap { markdownDescendants($0, type) }
}

@Test @MainActor func markdownPreviewRetainsVisibleParagraphOnExternalSave() async throws {
    _ = NSApplication.shared
    let lines = (1...160).map { "Paragraph \($0)" }
    func panel(_ rows: [String]) -> MarkdownPreviewPanel {
        MarkdownPreviewPanel(
            presentation: CodePresentation(text: rows.joined(separator: "\n\n")),
            parser: MarkdownPreviewParser(), isWindowVisible: true)
    }
    let host = NSHostingView(rootView: panel(lines))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 360), styleMask: [.borderless],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    for _ in 0..<100 where markdownDescendants(host, RichTextParagraphView.self).isEmpty {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    let scroll = try #require(markdownDescendants(host, NSScrollView.self).first)
    let clip = scroll.contentView
    clip.scroll(to: CGPoint(x: 0, y: clip.documentRect.height * 0.4))
    scroll.reflectScrolledClipView(clip)
    func visible() -> [String] {
        markdownDescendants(host, RichTextParagraphView.self)
            .filter { $0.convert($0.bounds, to: clip).intersects(clip.bounds) }.map(\.string)
    }
    for _ in 0..<100 where visible().isEmpty || visible().contains(lines[0]) {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    let before = visible()
    try #require(before.count > 3)
    let paragraph = before[before.count / 2]
    let originalHeight = clip.documentRect.height
    host.rootView = panel(lines + (1...30).map { "Append \($0)" })
    for _ in 0..<100 where clip.documentRect.height < originalHeight + 500 {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(clip.documentRect.height > originalHeight + 500)
    #expect(visible().contains(paragraph))
    let oldHeight = clip.documentRect.height
    host.rootView = panel((1...30).map { "Intro \($0)" } + lines + (1...30).map { "Append \($0)" })
    for _ in 0..<100 where clip.documentRect.height < oldHeight + 500 || !visible().contains(paragraph) {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(clip.documentRect.height > oldHeight + 500)
    #expect(markdownDescendants(host, NSScrollView.self).first === scroll)
    #expect(visible().contains(paragraph))
}

@Test @MainActor func wideMarkdownTableMountsOnlyViewportAndReachesLastColumn() async throws {
    _ = NSApplication.shared
    let rows = (0..<16).map { row in
        (0..<128).map { [MarkdownInline(text: "Cell \(row)-\($0)")] }
    }
    let table = MarkdownTable(
        alignments: Array(repeating: .leading, count: 128),
        header: rows[0], rows: Array(rows.dropFirst()))
    let host = NSHostingView(rootView: MarkdownTableView(table: table).frame(width: 640))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 800), styleMask: [.borderless],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func texts() -> [String] { markdownDescendants(host, RichTextParagraphView.self).map(\.string) }
    for _ in 0..<100 where !texts().contains("Cell 0-0") {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    let scroll = try #require(markdownDescendants(host, NSScrollView.self).first)
    let clip = scroll.contentView
    #expect(clip.documentRect.width >= 116 * 128)
    #expect(texts().contains("Cell 0-0"))
    #expect(!texts().contains("Cell 0-127"))
    #expect(texts().count <= 16 * 10)
    for column in [127, 64, 0] {
        let x = min(CGFloat(column) * 116, clip.documentRect.maxX - clip.bounds.width)
        clip.scroll(to: CGPoint(x: x, y: 0))
        scroll.reflectScrolledClipView(clip)
        for _ in 0..<100 where !texts().contains("Cell 15-\(column)") {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(texts().contains("Cell 0-\(column)"))
        #expect(texts().contains("Cell 15-\(column)"))
        #expect(texts().count <= 16 * 10)
        #expect(!texts().contains(column == 0 ? "Cell 0-127" : "Cell 0-0"))
    }
}

@Test @MainActor func wideMarkdownTableMeasuresMixedSpansAwayFromTheMainActor() async throws {
    let code = MarkdownInline(text: "long.command.path.中国", styles: [.code, .strong])
    let cell = [MarkdownInline(text: "文本 " + String(repeating: "title ", count: 10)), code]
    let table = MarkdownTable(
        alignments: [.leading], header: [[.init(text: "Title")]], rows: [[cell]])
    let metrics = MarkdownWideTableFonts()
    let layout = try await Task.detached { try MarkdownColumnLayout(table: table, metrics: metrics) }.value
    let width = MarkdownPreviewTypography.table(heading: false).attributed(cell).size().width
    #expect(layout.width >= width + 28)
    #expect(layout.visible(in: CGRect(x: 0, y: 0, width: 200, height: 100)) == 0..<1)
}

@Test @MainActor func wideMarkdownTableReachesBottomRightWithBothAxesLazy() async throws {
    _ = NSApplication.shared
    let cells = (0..<64).map { row in
        (0..<32).map { [MarkdownInline(text: "Cell \(row)-\($0)")] }
    }
    let table = MarkdownTable(
        alignments: Array(repeating: .leading, count: 32),
        header: cells[0], rows: Array(cells.dropFirst()))
    let host = NSHostingView(rootView: MarkdownTableView(table: table).frame(width: 640))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.borderless],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func texts() -> [String] { markdownDescendants(host, RichTextParagraphView.self).map(\.string) }
    for _ in 0..<100 where texts().isEmpty {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    let scroll = try #require(markdownDescendants(host, NSScrollView.self).first)
    let clip = scroll.contentView
    #expect(texts().contains("Cell 0-0"))
    #expect(!texts().contains("Cell 63-31"))
    #expect(texts().count < 300)
    for _ in 0..<100 where !texts().contains("Cell 63-31") {
        clip.scroll(
            to: CGPoint(
                x: clip.documentRect.maxX - clip.bounds.width,
                y: clip.documentRect.maxY - clip.bounds.height))
        scroll.reflectScrolledClipView(clip)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(texts().contains("Cell 63-31"))
    #expect(!texts().contains("Cell 0-0"))
    #expect(texts().count < 300)
}

@Test @MainActor func markdownInlineCodePaddingDoesNotChangeCopiedUnicodeText() throws {
    let source = "Before 界 👩🏽‍💻 a  b\u{FFFC} after"
    let content: [MarkdownInline] = [
        .init(text: "Before 界 👩🏽‍💻 "), .init(text: "a  b\u{FFFC}", styles: .code), .init(text: " after"),
    ]
    let value = MarkdownPreviewTypography.body.attributed(content)
    #expect(value.string != source)
    #expect(
        InlineCodeDecoration.plainText(in: value, range: NSRange(location: 0, length: value.length)) == source
    )
    let selected = (value.string as NSString).range(of: "a  b\u{FFFC}")
    #expect(InlineCodeDecoration.plainText(in: value, range: selected) == "a  b\u{FFFC}")
}

@Test @MainActor func markdownParagraphUsesFixedLineBoxesAndKeepsSelectionOnStyleRefresh() throws {
    _ = NSApplication.shared
    let text = "First line\nSecond line\nThird line"
    let view = RichTextParagraphView()
    view.update(MarkdownPreviewTypography.body.attributed([.init(text: text)]), wraps: true)
    #expect(view.measuredSize(width: 710).height == 81)
    let selection = (view.string as NSString).range(of: "Second")
    view.setSelectedRange(selection)
    view.update(MarkdownPreviewTypography.quote.attributed([.init(text: text)]), wraps: true)
    #expect(view.selectedRange() == selection)
    view.update(MarkdownPreviewTypography.body.attributed([.init(text: "Short")]), wraps: true)
    #expect(NSMaxRange(view.selectedRange()) <= view.string.utf16.count)
    #expect(view.isEditable == false)
}

@Test @MainActor func markdownCodeKeepsLongLinesOnOneLine() {
    let text = String(repeating: "abcdef ", count: 80)
    let view = RichTextParagraphView()
    view.update(MarkdownPreviewTypography.code.attributed([.init(text: text)]), wraps: false)
    let size = view.measuredSize(width: 300)
    #expect(size.width > 300)
    #expect(abs(size.height - 22.2) < 0.01)
}

@Test @MainActor func markdownSplitResizeChangesOnlyItsOwnWindowAndPreservesSourceSelection() async throws {
    _ = NSApplication.shared
    let text = "# Read me\n\nKeep the source selection while resizing.\n"
    let presentation = CodePresentation(text: text)
    func surface() -> some View {
        MarkdownDocumentSurface(
            presentation: presentation, parser: MarkdownPreviewParser(), isPreviewing: .constant(true),
            isWindowVisible: true, navigationID: nil
        ) { session in CodeEditor(presentation: presentation, readingSession: session) }
    }
    let windows = (0..<2).map { _ in
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: surface())
        window.orderBack(nil)
        return window
    }
    defer { for window in windows { window.close() } }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    func source(_ window: NSWindow) -> NSTextView? {
        window.contentView.flatMap {
            descendants($0).compactMap { $0 as? NSTextView }.first { $0.string == text }
        }
    }
    func divider(_ window: NSWindow) -> PaneResizeHandleView? {
        window.contentView.flatMap { descendants($0).compactMap { $0 as? PaneResizeHandleView }.first }
    }
    for _ in 0..<100 where source(windows[0]) == nil || divider(windows[0]) == nil {
        try await Task.sleep(for: .milliseconds(5))
        for window in windows { window.contentView?.layoutSubtreeIfNeeded() }
    }
    let first = try #require(source(windows[0]))
    let second = try #require(source(windows[1]))
    let handle = try #require(divider(windows[0]))
    let firstWidth = try #require(first.enclosingScrollView?.frame.width)
    let otherWidth = try #require(second.enclosingScrollView?.frame.width)
    let selected = (text as NSString).range(of: "selection")
    first.setSelectedRange(selected)
    #expect(handle.accessibilityPerformIncrement())
    for _ in 0..<20 {
        await Task.yield()
        for window in windows { window.contentView?.layoutSubtreeIfNeeded() }
    }
    #expect(first.enclosingScrollView?.frame.width == firstWidth + 20)
    #expect(second.enclosingScrollView?.frame.width == otherWidth)
    #expect(first.selectedRange() == selected)
    let start = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
    func mouse(_ type: NSEvent.EventType, x: CGFloat, clicks: Int = 1) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: start.y), modifierFlags: [], timestamp: 0,
                windowNumber: windows[0].windowNumber, context: nil, eventNumber: 0,
                clickCount: clicks, pressure: 1))
    }
    handle.mouseDown(with: try mouse(.leftMouseDown, x: start.x))
    handle.mouseDragged(with: try mouse(.leftMouseDragged, x: start.x + 80))
    handle.mouseUp(with: try mouse(.leftMouseUp, x: start.x + 80))
    for _ in 0..<20 {
        await Task.yield()
        windows[0].contentView?.layoutSubtreeIfNeeded()
    }
    #expect(first.enclosingScrollView?.frame.width == firstWidth + 100)
    #expect(second.enclosingScrollView?.frame.width == otherWidth)
    #expect(first.selectedRange() == selected)
    handle.mouseDown(with: try mouse(.leftMouseDown, x: start.x, clicks: 2))
    for _ in 0..<20 {
        await Task.yield()
        windows[0].contentView?.layoutSubtreeIfNeeded()
    }
    #expect(first.enclosingScrollView?.frame.width == firstWidth)
    windows[0].setContentSize(NSSize(width: 750, height: 700))
    windows[0].contentView?.layoutSubtreeIfNeeded()
    #expect((first.enclosingScrollView?.frame.width ?? 0) >= MarkdownSplitLayout.minimumSource)
}

@Test func markdownSplitClampsDragAtBothEdgesAndKeepsRatioAcrossResize() {
    #expect(MarkdownSplitLayout.sourceWidth(total: 1007, ratio: 0.5) == 500)
    #expect(MarkdownSplitLayout.ratio(source: -10_000, total: 1007) == 0.24)
    #expect(MarkdownSplitLayout.ratio(source: 10_000, total: 1007) == 0.72)
    let ratio = MarkdownSplitLayout.ratio(source: 650, total: 1007)
    #expect(MarkdownSplitLayout.sourceWidth(total: 707, ratio: ratio) == 420)
    #expect(MarkdownSplitLayout.sourceWidth(total: 1007, ratio: ratio) == 650)
}

@Test @MainActor func markdownNativeStyleFixtureHasNoClippedTextAtWideAndNarrowWidths() async throws {
    _ = NSApplication.shared
    let url = try #require(Bundle.module.url(forResource: "markdown-white-style", withExtension: "md"))
    let preview = try await MarkdownPreviewParser().parse(String(contentsOf: url, encoding: .utf8))
    for width in [CGFloat(818), 470, 280] {
        let layout = MarkdownPreviewLayout(width: width)
        let document = VStack(alignment: .leading, spacing: 0) {
            ForEach(preview.rows.indices, id: \.self) { index in
                MarkdownPreviewRowView(
                    row: preview.rows[index],
                    previous: index > 0 ? preview.rows[index - 1] : nil,
                    next: index + 1 < preview.rows.count ? preview.rows[index + 1] : nil)
            }
        }
        .padding(.horizontal, layout.horizontal).padding(.top, layout.top).padding(.bottom, layout.bottom)
        .frame(width: width).background(Color.white)
        let host = NSHostingView(rootView: document)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
        }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let texts = descendants(host).compactMap { $0 as? RichTextParagraphView }
        #expect(texts.count > 15)
        for text in texts {
            let container = try #require(text.textContainer)
            let manager = try #require(text.layoutManager)
            manager.ensureLayout(for: container)
            let used = manager.usedRect(for: container)
            #expect(used.height <= text.bounds.height + 1, "Clipped paragraph: \(text.string.prefix(50))")
            if text.string.contains("LoffoDomain") || text.string.contains("LoffoDocument")
                || text.string.contains("LoffoEditorUI")
            {
                #expect(
                    used.height <= 20.5, "Table code must not break into detached padding and multiple lines")
            }
        }
        for scroll in descendants(host).compactMap({ $0 as? NSScrollView })
        where scroll.hasHorizontalScroller
            && scroll.contentView.documentRect.width > scroll.contentView.bounds.width
        {
            let scroller = try #require(scroll.horizontalScroller)
            #expect(scroller.frame.minX >= 9)
            #expect(scroller.frame.maxX <= scroll.bounds.width - 9)
        }
        if let directory = ProcessInfo.processInfo.environment["LOFFO_MARKDOWN_CAPTURE_DIR"] {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let metrics = texts.map { text -> [String: Any] in
                let frame = text.convert(text.bounds, to: host)
                let baseline = text.layoutManager?.location(forGlyphAt: 0).y ?? 0
                return [
                    "text": String(text.string.prefix(50)), "x": frame.minX, "y": frame.minY,
                    "width": frame.width, "height": frame.height, "baseline": baseline,
                ]
            }
            try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
                .write(
                    to: URL(fileURLWithPath: directory).appendingPathComponent("native-\(Int(width)).json"))
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(
                to: URL(fileURLWithPath: directory).appendingPathComponent("native-\(Int(width)).png"))
        }
    }
}

@Test @MainActor func markdownTableFillsItsViewportAndDistributesColumnsByContent() async throws {
    _ = NSApplication.shared
    let table = MarkdownTable(
        alignments: [.leading, .leading, .trailing],
        header: [[.init(text: "Module")], [.init(text: "Responsibility")], [.init(text: "Count")]],
        rows: [
            [
                [.init(text: "LoffoDomain")], [.init(text: "Immutable models and contracts")],
                [.init(text: "42")],
            ]
        ])
    let host = NSHostingView(rootView: MarkdownTableView(table: table).frame(width: 710))
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    for _ in 0..<10 {
        host.layoutSubtreeIfNeeded()
        await Task.yield()
    }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let views = descendants(host)
    let texts = views.compactMap { $0 as? RichTextParagraphView }
    let first = try #require(texts.first { $0.string == "Module" })
    let middle = try #require(texts.first { $0.string == "Responsibility" })
    let last = try #require(texts.first { $0.string == "Count" })
    let firstFrame = first.convert(first.bounds, to: host)
    let middleFrame = middle.convert(middle.bounds, to: host)
    let lastFrame = last.convert(last.bounds, to: host)
    #expect(abs(firstFrame.minX - 14) <= 1)
    #expect(abs(lastFrame.maxX + 14 - host.bounds.width) <= 1)
    #expect(middleFrame.width > firstFrame.width)
    #expect(firstFrame.width > lastFrame.width)
    let scroll = try #require(views.compactMap { $0 as? NSScrollView }.first)
    #expect(abs(scroll.contentView.documentRect.width - scroll.contentView.bounds.width) <= 1)
    // The former fallback filled only 444 pt of a 710 pt border. Sample past that edge,
    // away from text, so an empty white strip cannot pass simply by resizing the outer frame.
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
    let color = try #require(bitmap.colorAt(x: Int(680 * scale), y: Int(5 * scale))?.usingColorSpace(.sRGB))
    #expect(abs(color.redComponent - 246.0 / 255) < 0.02)
    #expect(color.redComponent < 0.99)
}

@Test @MainActor func markdownCodeLanguageChangeRejectsAnOlderHighlightResult() async throws {
    _ = NSApplication.shared
    let syntax = MarkdownFenceSyntax()
    let text = "let value = 1"
    let host = NSHostingView(rootView: MarkdownCodeBlock(language: "swift", text: text, syntax: syntax))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 500, height: 200),
        styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    for _ in 0..<100 where await syntax.requests.isEmpty {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await syntax.requests == ["swift"])
    host.rootView = MarkdownCodeBlock(language: "js", text: text, syntax: syntax)
    for _ in 0..<100 where await syntax.requests.count < 2 {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await syntax.requests == ["swift", "js"])
    await syntax.finishSwift()
    for _ in 0..<10 {
        host.layoutSubtreeIfNeeded()
        await Task.yield()
    }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let paragraph = try #require(descendants(host).compactMap { $0 as? RichTextParagraphView }.first)
    let color = try #require(
        paragraph.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
    #expect(color == MarkdownPreviewPalette.native(0x42745C))
}

private actor MarkdownFenceSyntax: TestSyntaxProviding {
    private(set) var requests: [String] = []
    private var pending: CheckedContinuation<Void, Never>?
    func highlights(for snapshot: TextSnapshot) async -> [SyntaxSpan] {
        let language = snapshot.url.pathExtension
        requests.append(language)
        if language == "swift" { await withCheckedContinuation { pending = $0 } }
        return [
            SyntaxSpan(range: NSRange(location: 0, length: 3), kind: language == "swift" ? .keyword : .string)
        ]
    }
    func finishSwift() {
        pending?.resume()
        pending = nil
    }
}

@Test @MainActor func markdownInlineCodeDoesNotLeavePaddingOnAnEmptyLine() throws {
    let view = RichTextParagraphView()
    view.update(
        MarkdownPreviewTypography.body.attributed([.init(text: "LoffoDomain", styles: .code)]), wraps: true)
    _ = view.measuredSize(width: 82)
    let manager = try #require(view.layoutManager)
    let container = try #require(view.textContainer)
    let storage = try #require(view.textStorage)
    manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, glyphs, _ in
        let range = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        #expect(!InlineCodeDecoration.plainText(in: storage, range: range).isEmpty)
    }
}

@Test @MainActor func markdownPreviewStopsAtMinimumThenClosesOnContinuedDrag() async throws {
    _ = NSApplication.shared
    let state = MarkdownCollapseState()
    let text = "# Preview\n\nKeep this source selection.\n"
    let host = NSHostingView(rootView: MarkdownCollapseSurface(state: state, text: text))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    func divider() -> PaneResizeHandleView? {
        descendants(host).compactMap { $0 as? PaneResizeHandleView }.first
    }
    func source() -> NSTextView? {
        descendants(host).compactMap { $0 as? NSTextView }.first { $0.string == text }
    }
    func settle() async throws {
        for _ in 0..<30 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    try await settle()
    let handle = try #require(divider())
    let editor = try #require(source())
    let selection = (text as NSString).range(of: "selection")
    editor.setSelectedRange(selection)
    let initialWidth = handle.convert(handle.bounds, to: host).minX
    // The editor's scroll view excludes its line-number gutter; pane width includes it.
    let sourceChrome = initialWidth - (try #require(editor.enclosingScrollView?.frame.width))
    let available = host.bounds.width - MarkdownSplitLayout.dividerWidth
    let stop = available - initialWidth - MarkdownSplitLayout.minimumPreview
    let start = handle.convert(NSPoint(x: handle.bounds.midX, y: 50), to: nil)
    func event(_ type: NSEvent.EventType, delta: CGFloat) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: start.x + delta, y: start.y),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
    }
    handle.mouseDown(with: try event(.leftMouseDown, delta: 0))
    handle.mouseDragged(with: try event(.leftMouseDragged, delta: stop))
    try await settle()
    #expect(state.isPreviewing)
    #expect(editor.enclosingScrollView?.frame.width == available - 280 - sourceChrome)
    handle.mouseDragged(with: try event(.leftMouseDragged, delta: stop + 19))
    try await settle()
    #expect(state.isPreviewing)
    #expect(editor.enclosingScrollView?.frame.width == available - 280 - sourceChrome)
    handle.mouseDragged(with: try event(.leftMouseDragged, delta: stop - 40))
    try await settle()
    #expect(state.isPreviewing)
    #expect(editor.enclosingScrollView?.frame.width == available - 320 - sourceChrome)
    handle.mouseDragged(with: try event(.leftMouseDragged, delta: stop + 24))
    try await settle()
    #expect(!state.isPreviewing)
    #expect(divider() == nil)
    let expanded = try #require(source())
    #expect(expanded.enclosingScrollView?.frame.width == host.bounds.width - sourceChrome)
    #expect(expanded.selectedRange() == selection)
    state.isPreviewing = true
    try await settle()
    #expect(divider() != nil)
    #expect(source()?.enclosingScrollView?.frame.width == available - 320 - sourceChrome)
    #expect(source()?.selectedRange() == selection)
}

@MainActor private final class MarkdownCollapseState: ObservableObject {
    @Published var isPreviewing = true
}

private struct MarkdownCollapseSurface: View {
    @ObservedObject var state: MarkdownCollapseState
    let presentation: CodePresentation

    init(state: MarkdownCollapseState, text: String) {
        self.state = state
        presentation = CodePresentation(text: text)
    }

    var body: some View {
        MarkdownDocumentSurface(
            presentation: presentation, parser: MarkdownPreviewParser(),
            isPreviewing: $state.isPreviewing, isWindowVisible: true, navigationID: nil
        ) { session in
            CodeEditor(presentation: presentation, readingSession: session)
        }
    }
}

@Test @MainActor func longMarkdownTableMountsVisibleRowsAndScrollsToItsLastCell() async throws {
    _ = NSApplication.shared
    let contents = (0..<256).map { row in
        (0..<4).map { [MarkdownInline(text: "Cell \(row)-\($0)")] }
    }
    let table = MarkdownTable(
        alignments: [.leading, .center, .trailing, .leading], header: contents[0], rows: contents)
    let host = NSHostingView(rootView: MarkdownTableView(table: table).frame(width: 640))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.borderless],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    func texts() -> [RichTextParagraphView] { descendants(host).compactMap { $0 as? RichTextParagraphView } }
    for _ in 0..<50 where texts().isEmpty {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    let scroll = try #require(
        descendants(host).compactMap { $0 as? NSScrollView }.first { $0.hasVerticalScroller })
    #expect(texts().count > 0 && texts().count < 200)
    #expect(!texts().contains { $0.string == "Cell 255-3" })
    for _ in 0..<50 where !texts().contains(where: { $0.string == "Cell 255-3" }) {
        let bottom = scroll.contentView.documentRect.maxY - scroll.contentView.bounds.height
        scroll.contentView.scroll(to: CGPoint(x: 0, y: bottom))
        scroll.reflectScrolledClipView(scroll.contentView)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(texts().contains { $0.string == "Cell 255-3" })
}

@Test @MainActor func offscreenMarkdownCodeSpansKeepTheirColumnMinimums() async throws {
    let code = ["namespace." + String(repeating: "member", count: 18), String(repeating: "代码", count: 30)]
        .map { MarkdownInline(text: $0, styles: .code) }
    let plain: [[MarkdownInline]] = [[.init(text: "First")], [.init(text: "Second")]]
    let table = MarkdownTable(
        alignments: [.leading, .trailing], header: plain,
        rows: Array(repeating: plain, count: 100) + [code.map { [$0] }])
    let initial = MarkdownTableColumns(table: table)
    let fonts = MarkdownCodeWidths()
    let widths = try await Task.detached { try initial.refined(for: table, fonts: fonts).widths(400) }.value
    #expect(widths != initial.widths(400))
    for (width, span) in zip(widths, code) {
        #expect(
            width >= ceil(MarkdownPreviewTypography.table(heading: false).attributed([span]).size().width)
                + 30)
    }
}

@Test @MainActor func markdownTableColumnsKeepUnbrokenIdentifierWordsOnOneLine() {
    let identifier = "LoffoDesignSystem"
    let table = MarkdownTable(
        alignments: [.leading, .leading],
        header: [[.init(text: "Module")], [.init(text: "Where to make a change")]],
        rows: [
            [
                [.init(text: identifier)],
                [.init(text: "Shared visual tokens, controls and scroll appearance across the workspace.")],
            ]
        ])
    let widths = MarkdownTableColumns(table: table).widths(460)
    let expected =
        ceil(
            MarkdownPreviewTypography.table(heading: false).attributed([.init(text: identifier)]).size().width
        )
        + 30
    #expect(widths[0] >= expected)
}
