import AppKit
import SwiftUI

/// Geometry belongs to the strip, not the hosted buttons. An offscreen selection can be
/// revealed before any of its SwiftUI controls exist.
struct TabStripLayout {
    let frames: [CGRect]
    var width: CGFloat { frames.last?.maxX ?? 0 }

    init(widths: [CGFloat], spacing: CGFloat) {
        var x: CGFloat = 0
        frames = widths.map { width in
            defer { x += width + spacing }
            return CGRect(x: x, y: 0, width: width, height: 27)
        }
    }

    func visibleRange(in rect: CGRect) -> Range<Int> {
        guard rect.width > 0, !frames.isEmpty else { return 0..<0 }
        func first(_ matches: (CGRect) -> Bool) -> Int {
            var lower = 0
            var upper = frames.count
            while lower < upper {
                let mid = lower + (upper - lower) / 2
                if matches(frames[mid]) { upper = mid } else { lower = mid + 1 }
            }
            return lower
        }
        // One neighbour on each end keeps controls mounted while crossing a tab boundary.
        let lower = first { $0.maxX > rect.minX }
        let upper = first { $0.minX >= rect.maxX }
        return max(0, lower - 1)..<min(frames.count, upper + 1)
    }
}

/// The full-width document owns only geometry. A single hosting view follows the visible slice.
public struct HorizontalTabViewport<Selection: Hashable, Content: View>: NSViewRepresentable {
    let selection: Selection
    let selectedIndex: Int?
    let layout: TabStripLayout
    let content: @MainActor (Range<Int>) -> Content
    let doubleClickBackground: (@MainActor (NSWindow) -> Void)?

    public init(
        widths: [CGFloat], spacing: CGFloat, selection: Selection, selectedIndex: Int?,
        doubleClickBackground: (@MainActor (NSWindow) -> Void)? = nil,
        @ViewBuilder content: @escaping @MainActor (Range<Int>) -> Content
    ) {
        self.selection = selection
        self.selectedIndex = selectedIndex
        self.layout = TabStripLayout(widths: widths, spacing: spacing)
        self.doubleClickBackground = doubleClickBackground
        self.content = content
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scroll = TabScrollView<Content>()
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.documentView = NSView()
        scroll.behavior.attach(to: scroll)
        return scroll
    }

    public func updateNSView(_ view: NSScrollView, context: Context) {
        guard let scroll = view as? TabScrollView<Content> else { return }
        scroll.doubleClickBackground = doubleClickBackground
        scroll.update(
            layout: layout, content: content, selection: AnyHashable(selection),
            selectedIndex: selectedIndex)
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize?
    {
        CGSize(width: proposal.width ?? 0, height: 32)
    }

    public static func dismantleNSView(_ view: NSScrollView, coordinator: ()) {
        (view as? TabScrollView<Content>)?.behavior.detach()
    }
}

@MainActor private final class TabScrollView<Content: View>: NSScrollView {
    let behavior = LoffoScrollBehavior()
    var doubleClickBackground: (@MainActor (NSWindow) -> Void)?
    private var selection: AnyHashable?
    private var selectedFrame: CGRect?
    private var strip = TabStripLayout(widths: [], spacing: 0)
    private var content: (@MainActor (Range<Int>) -> Content)?
    private var previousWidth: CGFloat = -1
    private var mounted: Range<Int>?
    private var host: NSHostingView<Content>?
    private var updating = false

    func update(
        layout: TabStripLayout, content: @escaping @MainActor (Range<Int>) -> Content,
        selection: AnyHashable, selectedIndex: Int?
    ) {
        let frame = selectedIndex.flatMap { layout.frames.indices.contains($0) ? layout.frames[$0] : nil }
        let changed = self.selection != selection || selectedFrame != frame
        self.selection = selection
        selectedFrame = frame
        strip = layout
        self.content = content
        mounted = nil
        updating = true
        documentView?.setFrameSize(CGSize(width: layout.width, height: 27))
        if changed { revealSelection() }
        updating = false
        updateVisibleTabs()
        needsLayout = true
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        // Leave the entire hosted row (including tab gaps and close buttons) and scrollers alone.
        guard target === contentView, doubleClickBackground != nil, let documentView,
            contentView.convert(point, from: superview).x >= documentView.frame.maxX
        else { return target }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2, !event.modifierFlags.contains(.control),
            let window, let documentView, let doubleClickBackground,
            contentView.convert(event.locationInWindow, from: nil).x >= documentView.frame.maxX
        else {
            super.mouseDown(with: event)
            return
        }
        doubleClickBackground(window)
    }

    override func tile() {
        super.tile()
        // Keep the same tab baseline when the native scroller becomes necessary.
        guard let bar = horizontalScroller, !bar.isHidden, let doc = documentView,
            doc.frame.width > bounds.width
        else { return }
        let lane: CGFloat = 5
        let y = isFlipped ? bounds.maxY - lane : bounds.minY
        bar.frame = CGRect(x: bounds.minX, y: y, width: bounds.width, height: lane)
        contentView.frame = CGRect(
            x: bounds.minX, y: isFlipped ? bounds.minY : bounds.minY + lane,
            width: bounds.width, height: max(0, bounds.height - lane))
    }

    override func layout() {
        super.layout()
        if previousWidth != contentSize.width {
            previousWidth = contentSize.width
            revealSelection()
        }
        updateVisibleTabs()
    }

    private func revealSelection() {
        guard let selectedFrame, contentSize.width > 0 else { return }
        documentView?.scrollToVisible(selectedFrame)
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        updateVisibleTabs()
    }

    private func updateVisibleTabs() {
        guard !updating, let content, let documentView else { return }
        let range = strip.visibleRange(in: contentView.bounds)
        guard range != mounted else { return }
        mounted = range
        guard let start = range.first, let end = range.last else {
            host?.removeFromSuperview()
            host = nil
            return
        }
        let frame = strip.frames[start].union(strip.frames[end])
        if let host {
            host.frame = frame
            host.rootView = content(range)
        } else {
            let hosting = NSHostingView(rootView: content(range))
            hosting.sizingOptions = []
            hosting.frame = frame
            documentView.addSubview(hosting)
            host = hosting
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let doc = documentView, doc.frame.width > contentSize.width,
            abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
        else {
            super.scrollWheel(with: event)
            return
        }
        let distance = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : horizontalLineScroll)
        let x = min(max(0, contentView.bounds.minX - distance), doc.frame.width - contentSize.width)
        contentView.scroll(to: CGPoint(x: x, y: contentView.bounds.minY))
        reflectScrolledClipView(contentView)
    }
}
