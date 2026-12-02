import AppKit
import LoffoDesignSystem
import SwiftUI

/// Installs the shared scrollers and forwards viewport activity from both SwiftUI and TextKit.
@MainActor final class LoffoScrollBehavior {
    private weak var scrollView: NSScrollView?
    private var boundsObserver: NSObjectProtocol?
    var trackInsets = EdgeInsets() {
        didSet {
            guard trackInsets != oldValue, let scrollView else { return }
            updateTracks(in: scrollView)
        }
    }

    func attach(to scrollView: NSScrollView) {
        guard self.scrollView !== scrollView else {
            configure(scrollView)
            return
        }
        detach()
        self.scrollView = scrollView
        configure(scrollView)
        updateTracks(in: scrollView)
        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.showForActivity() }
        }
    }

    func detach() {
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        boundsObserver = nil
        (scrollView?.verticalScroller as? LoffoScroller)?.cancelIdleHide()
        (scrollView?.horizontalScroller as? LoffoScroller)?.cancelIdleHide()
        scrollView = nil
    }

    private func configure(_ scrollView: NSScrollView) {
        if scrollView.borderType != .noBorder { scrollView.borderType = .noBorder }
        if scrollView.drawsBackground { scrollView.drawsBackground = false }
        if !NSEdgeInsetsEqual(scrollView.scrollerInsets, NSEdgeInsets()) {
            scrollView.scrollerInsets = NSEdgeInsets()
        }
        // Legacy scrollers keep a real AppKit hit lane while the thumb is faded out. The lane
        // uses mini control sizing; overlay scrollers are hidden/reshown by AppKit's device policy.
        if scrollView.scrollerStyle != .legacy { scrollView.scrollerStyle = .legacy }
        installScroller(on: scrollView, vertical: true)
        installScroller(on: scrollView, vertical: false)
    }

    private func updateTracks(in scrollView: NSScrollView) {
        let vertical = scrollView.verticalScroller as? LoffoScroller
        let horizontal = scrollView.horizontalScroller as? LoffoScroller
        vertical?.trackInsets = trackInsets
        horizontal?.trackInsets = trackInsets
        scrollView.tile()
    }

    private func installScroller(on scrollView: NSScrollView, vertical: Bool) {
        let current = vertical ? scrollView.verticalScroller : scrollView.horizontalScroller
        guard current != nil else { return }
        let scroller: LoffoScroller
        if let current = current as? LoffoScroller {
            scroller = current
        } else {
            scroller = LoffoScroller()
            scroller.controlSize = .mini
            scroller.trackInsets = trackInsets
            if vertical {
                scrollView.verticalScroller = scroller
            } else {
                scrollView.horizontalScroller = scroller
            }
        }
        scroller.showInitiallyIfNeeded()
    }

    private func showForActivity() {
        (scrollView?.verticalScroller as? LoffoScroller)?.noteActivity()
        (scrollView?.horizontalScroller as? LoffoScroller)?.noteActivity()
    }
}

@MainActor public enum LoffoScrollAppearance {
    static func apply(to scroll: NSScrollView, behavior: LoffoScrollBehavior) {
        behavior.attach(to: scroll)
    }
}

@MainActor public struct LoffoScrollView<Content: View>: View {
    private let axes: Axis.Set
    private let content: Content
    private let onScrollView: ((NSScrollView) -> Void)?
    public init(
        axes: Axis.Set = .vertical,
        onScrollView: ((NSScrollView) -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.axes = axes
        self.onScrollView = onScrollView
        self.content = content()
    }
    public var body: some View {
        ScrollView(axes) {
            content.background(ScrollAppearanceBinding(onScrollView: onScrollView))
        }
    }
}

@MainActor private struct ScrollAppearanceBinding: NSViewRepresentable {
    let onScrollView: ((NSScrollView) -> Void)?
    func makeNSView(context: Context) -> ScrollAppearanceView {
        ScrollAppearanceView(onScrollView: onScrollView)
    }
    func updateNSView(_ view: ScrollAppearanceView, context: Context) {
        view.onScrollView = onScrollView
        view.behavior.trackInsets = context.environment.loffoScrollTrackInsets
        view.applyAppearance()
    }
    static func dismantleNSView(_ view: ScrollAppearanceView, coordinator: ()) {
        view.disconnect()
    }
}

@MainActor private final class ScrollAppearanceView: NSView {
    var onScrollView: ((NSScrollView) -> Void)?
    private weak var scroll: NSScrollView?
    let behavior = LoffoScrollBehavior()
    init(onScrollView: ((NSScrollView) -> Void)?) {
        self.onScrollView = onScrollView
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyAppearance()
    }
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        applyAppearance()
    }
    override func layout() {
        super.layout()
        applyAppearance()
    }
    func disconnect() {
        behavior.detach()
        scroll = nil
    }

    func applyAppearance() {
        guard window != nil, let enclosing = enclosingScrollView else {
            disconnect()
            return
        }
        if scroll !== enclosing {
            scroll = enclosing
            Task { @MainActor [weak self, weak enclosing] in
                guard let self, let enclosing, self.scroll === enclosing else { return }
                self.onScrollView?(enclosing)
            }
        }
        LoffoScrollAppearance.apply(to: enclosing, behavior: behavior)
    }
}
