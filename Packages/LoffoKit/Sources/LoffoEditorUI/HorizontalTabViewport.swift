import AppKit
import SwiftUI

/// A one-line document. Wheel mice pan the same axis as horizontal trackpad gestures.
public struct HorizontalTabViewport<Selection: Hashable, Content: View>: NSViewRepresentable {
    let selection: Selection
    let content: Content

    public init(selection: Selection, @ViewBuilder content: () -> Content) {
        self.selection = selection
        self.content = content()
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scroll = TabScrollView()
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.documentView = NSHostingView(rootView: content)
        scroll.behavior.attach(to: scroll)
        return scroll
    }

    public func updateNSView(_ view: NSScrollView, context: Context) {
        guard let scroll = view as? TabScrollView,
            let host = scroll.documentView as? NSHostingView<Content>
        else { return }
        host.rootView = content
        host.frame.size = host.fittingSize
        if scroll.selection != AnyHashable(selection) {
            scroll.selection = AnyHashable(selection)
            scroll.needsReveal = true
        }
        scroll.needsLayout = true
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize?
    {
        CGSize(width: proposal.width ?? 0, height: 32)
    }

    public static func dismantleNSView(_ view: NSScrollView, coordinator: ()) {
        (view as? TabScrollView)?.behavior.detach()
    }
}

@MainActor private final class TabScrollView: NSScrollView {
    let behavior = LoffoScrollBehavior()
    var selection: AnyHashable?
    var needsReveal = true
    weak var selectedMarker: NSView?
    private var previousWidth: CGFloat = -1

    override var isFlipped: Bool { true }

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
        let resized = bounds.width != previousWidth
        previousWidth = bounds.width
        if resized { needsReveal = true }
        revealSelection()
    }

    func revealSelection() {
        guard needsReveal, let marker = selectedMarker, let doc = documentView,
            marker.window != nil, marker.bounds.width > 0, contentSize.width > 0
        else { return }
        needsReveal = false
        doc.scrollToVisible(doc.convert(marker.bounds, from: marker))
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

public struct SelectedTabMarker: NSViewRepresentable {
    public init() {}
    public func makeNSView(context: Context) -> NSView { TabMarkerView() }
    public func updateNSView(_ nsView: NSView, context: Context) { nsView.needsLayout = true }
}

@MainActor private final class TabMarkerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        guard let scroll = enclosingScrollView as? TabScrollView else { return }
        if scroll.selectedMarker !== self {
            scroll.needsReveal = true
            scroll.selectedMarker = self
        }
        scroll.revealSelection()
    }
}
