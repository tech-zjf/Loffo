import AppKit
import SwiftUI

/// A native NSScroller with a compact thumb and the system's native mouse interaction.
@MainActor final class LoffoScroller: NSScroller {
    static let thumbThickness: CGFloat = 5
    var onActivity: (() -> Void)?
    private var trackingArea: NSTrackingArea?
    private(set) var isTrackingInteraction = false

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
        onActivity?()
    }

    override func mouseDown(with event: NSEvent) {
        isTrackingInteraction = true
        onActivity?()
        super.mouseDown(with: event)
        isTrackingInteraction = false
        onActivity?()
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

/// Owns the shared visibility and lifetime policy for one scroll view's native scrollers.
@MainActor final class LoffoScrollBehavior {
    static let idleHideDelay: Duration = .seconds(1)

    private weak var scrollView: NSScrollView?
    private var boundsObserver: NSObjectProtocol?
    private var hideTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var generations: [ObjectIdentifier: UUID] = [:]
    private var initialHideScheduled: Set<ObjectIdentifier> = []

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
        for task in hideTasks.values { task.cancel() }
        hideTasks.removeAll()
        generations.removeAll()
        initialHideScheduled.removeAll()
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
        scheduleInitialHide(on: scrollView)
    }

    private func scheduleInitialHide(on scrollView: NSScrollView) {
        for scroller in [scrollView.verticalScroller, scrollView.horizontalScroller].compactMap(
            { $0 as? LoffoScroller })
        where scroller.isEnabled && initialHideScheduled.insert(ObjectIdentifier(scroller)).inserted {
            noteActivity(on: scroller)
        }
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
        scroller.onActivity = { [weak self, weak scroller] in
            guard let self, let scroller else { return }
            self.noteActivity(on: scroller)
        }
    }

    private func showForActivity() {
        guard let scrollView else { return }
        for scroller in [scrollView.verticalScroller, scrollView.horizontalScroller].compactMap(
            { $0 as? LoffoScroller })
        {
            noteActivity(on: scroller)
        }
    }

    private func noteActivity(on scroller: LoffoScroller) {
        guard scroller.isEnabled else { return }
        let key = ObjectIdentifier(scroller)
        hideTasks[key]?.cancel()
        let generation = UUID()
        generations[key] = generation
        scroller.alphaValue = 1
        hideTasks[key] = Task { [weak self, weak scroller] in
            guard let self, let scroller else { return }
            do { try await Task.sleep(for: Self.idleHideDelay) } catch { return }
            guard !Task.isCancelled, self.generations[key] == generation else { return }
            if scroller.isTrackingInteraction {
                self.noteActivity(on: scroller)
                return
            }
            let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            await NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                scroller.animator().alphaValue = 0
            }
            self.hideTasks[key] = nil
        }
    }
}

@MainActor public enum LoffoScrollAppearance {
    static func apply(to scroll: NSScrollView, behavior: LoffoScrollBehavior) {
        behavior.attach(to: scroll)
    }
}

@MainActor public struct LoffoScrollView<Content: View>: View {
    private let content: Content
    private let onScrollView: ((NSScrollView) -> Void)?
    public init(
        onScrollView: ((NSScrollView) -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.onScrollView = onScrollView
        self.content = content()
    }
    public var body: some View {
        ScrollView {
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
    func applyAppearance() {
        guard let enclosing = enclosingScrollView else {
            behavior.detach()
            scroll = nil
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
