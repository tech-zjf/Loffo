import AppKit
import SwiftUI

/// A native NSScroller with a compact thumb and the system's native mouse interaction.
@MainActor final class LoffoScroller: NSScroller {
    static let thumbThickness: CGFloat = 5
    static let idleHideDelay: Duration = .seconds(1)
    private var hideDeadline: ContinuousClock.Instant?
    private(set) var idleTask: Task<Void, Never>?
    private var hasShown = false
    private var isTrackingInteraction = false
    private var trackingArea: NSTrackingArea?

    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override var isOpaque: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        noteActivity()
    }

    override func mouseDown(with event: NSEvent) {
        // AppKit tracks the pointer inside super.mouseDown until release.
        isTrackingInteraction = true
        cancelIdleHide()
        alphaValue = 1
        super.mouseDown(with: event)
        isTrackingInteraction = false
        noteActivity()
    }

    func showInitiallyIfNeeded() {
        if !hasShown { noteActivity() }
    }

    func noteActivity() {
        guard isEnabled else { return }
        hasShown = true
        if idleTask == nil || alphaValue != 1 { alphaValue = 1 }
        guard !isTrackingInteraction else { return }
        let deadline = ContinuousClock.now + Self.idleHideDelay
        hideDeadline = deadline
        guard idleTask == nil else { return }
        idleTask = Task { [weak self] in
            var next = deadline
            while !Task.isCancelled {
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
                guard !Task.isCancelled, let self, let latest = self.hideDeadline else { return }
                if latest > .now {
                    next = latest
                    continue
                }
                self.idleTask = nil
                self.hideDeadline = nil
                self.hideThumb(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                return
            }
        }
    }

    func hideThumb(reduceMotion: Bool) {
        if reduceMotion {
            alphaValue = 0
            return
        }
        NSAnimationContext.runAnimationGroup(
            { context in
                context.duration = 0.18
                self.animator().alphaValue = 0
            }, completionHandler: nil)
    }

    func cancelIdleHide() {
        idleTask?.cancel()
        idleTask = nil
        hideDeadline = nil
        hasShown = false
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        drawKnob()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        let thickness = Self.thumbThickness
        let thumb: NSRect
        if bounds.height > bounds.width {
            thumb = NSRect(
                x: bounds.maxX - thickness, y: knob.minY + 1, width: thickness,
                height: max(0, knob.height - 2))
        } else {
            thumb = NSRect(
                x: knob.minX + 1, y: bounds.minY, width: max(0, knob.width - 2),
                height: thickness)
        }
        NSColor.secondaryLabelColor.withAlphaComponent(isHighlighted ? 0.72 : 0.48).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }
}

/// Installs the shared scrollers and forwards viewport activity from both SwiftUI and TextKit.
@MainActor final class LoffoScrollBehavior {
    private weak var scrollView: NSScrollView?
    private var boundsObserver: NSObjectProtocol?

    func attach(to scrollView: NSScrollView) {
        guard self.scrollView !== scrollView else {
            configure(scrollView)
            return
        }
        detach()
        self.scrollView = scrollView
        configure(scrollView)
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
        scrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        // Legacy scrollers keep a real AppKit hit lane while the thumb is faded out. The lane
        // uses mini control sizing; overlay scrollers are hidden/reshown by AppKit's device policy.
        if scrollView.scrollerStyle != .legacy { scrollView.scrollerStyle = .legacy }
        installScroller(on: scrollView, vertical: true)
        installScroller(on: scrollView, vertical: false)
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
        view.applyAppearance()
    }
    static func dismantleNSView(_ view: ScrollAppearanceView, coordinator: ()) {
        view.disconnect()
    }
}

@MainActor private final class ScrollAppearanceView: NSView {
    var onScrollView: ((NSScrollView) -> Void)?
    private weak var scroll: NSScrollView?
    private let behavior = LoffoScrollBehavior()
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
