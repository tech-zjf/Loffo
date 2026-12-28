import AppKit
import LoffoDesignSystem
import SwiftUI

private final class PopoverAnchorView: NSView {
    var moved: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        moved?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PopoverWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct PopoverPlacement {
    let edge: Edge
    let frame: NSRect

    static func resolve(
        anchor: NSRect, size: NSSize, visibleFrame: NSRect, preferredEdge: Edge,
        alignment: HorizontalAlignment = .center, spacing: CGFloat = 0
    ) -> PopoverPlacement {
        let width = min(max(1, size.width), max(1, visibleFrame.width))
        let height = min(max(1, size.height), max(1, visibleFrame.height))
        var edge = preferredEdge
        switch edge {
        case .top where anchor.minY - height - spacing < visibleFrame.minY:
            if anchor.maxY + height + spacing <= visibleFrame.maxY { edge = .bottom }
        case .bottom where anchor.maxY + height + spacing > visibleFrame.maxY:
            if anchor.minY - height - spacing >= visibleFrame.minY { edge = .top }
        case .leading where anchor.maxX + width + spacing > visibleFrame.maxX:
            if anchor.minX - width - spacing >= visibleFrame.minX { edge = .trailing }
        case .trailing where anchor.minX - width - spacing < visibleFrame.minX:
            if anchor.maxX + width + spacing <= visibleFrame.maxX { edge = .leading }
        default:
            break
        }

        let horizontalOrigin: CGFloat
        switch alignment {
        case .leading:
            horizontalOrigin = anchor.minX
        case .trailing:
            horizontalOrigin = anchor.maxX - width
        default:
            horizontalOrigin = anchor.midX - width / 2
        }

        let origin: NSPoint
        switch edge {
        case .top:
            origin = NSPoint(x: horizontalOrigin, y: anchor.minY - height - spacing)
        case .bottom:
            origin = NSPoint(x: horizontalOrigin, y: anchor.maxY + spacing)
        case .leading:
            origin = NSPoint(x: anchor.maxX + spacing, y: anchor.midY - height / 2)
        case .trailing:
            origin = NSPoint(x: anchor.minX - width - spacing, y: anchor.midY - height / 2)
        }
        let x = min(max(visibleFrame.minX, origin.x), visibleFrame.maxX - width)
        let y = min(max(visibleFrame.minY, origin.y), visibleFrame.maxY - height)
        return PopoverPlacement(edge: edge, frame: NSRect(x: x, y: y, width: width, height: height))
    }
}

private struct PopoverAnchor<Panel: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let arrowEdge: Edge
    let alignment: HorizontalAlignment
    let showsArrow: Bool
    let spacing: CGFloat
    let accessibilityTitle: String?
    let cornerRadius: CGFloat
    let keyDown: ((NSEvent) -> Bool)?
    let content: () -> Panel

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PopoverAnchorView {
        let view = PopoverAnchorView()
        view.moved = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.showIfNeeded(anchor: view)
        }
        return view
    }

    func updateNSView(_ view: PopoverAnchorView, context: Context) {
        context.coordinator.binding = $isPresented
        context.coordinator.arrowEdge = arrowEdge
        context.coordinator.alignment = alignment
        context.coordinator.showsArrow = showsArrow
        context.coordinator.spacing = spacing
        context.coordinator.accessibilityTitle = accessibilityTitle
        context.coordinator.cornerRadius = cornerRadius
        context.coordinator.keyDown = keyDown
        context.coordinator.content = content
        context.coordinator.showIfNeeded(anchor: view)
    }

    static func dismantleNSView(_ view: PopoverAnchorView, coordinator: Coordinator) {
        view.moved = nil
        coordinator.close()
    }

    @MainActor final class Coordinator {
        var binding: Binding<Bool>?
        var arrowEdge: Edge = .top
        var alignment: HorizontalAlignment = .center
        var showsArrow = true
        var spacing: CGFloat = 0
        var accessibilityTitle: String?
        var cornerRadius: CGFloat = LoffoMetrics.cardRadius
        var content: (() -> Panel)?
        var keyDown: ((NSEvent) -> Bool)?
        private var panel: PopoverWindow?
        private var host: NSHostingView<LoffoPopoverSurface<Panel>>?
        private var eventMonitor: Any?
        private var moveObserver: NSObjectProtocol?
        private var resizeObserver: NSObjectProtocol?
        private var scrollObserver: NSObjectProtocol?
        private var resignObserver: NSObjectProtocol?
        private var closeObserver: NSObjectProtocol?
        private weak var anchor: PopoverAnchorView?
        private weak var scrollView: NSClipView?
        private var originalPostsBoundsChangedNotifications: Bool?
        private weak var parent: NSWindow?

        func showIfNeeded(anchor: PopoverAnchorView) {
            guard binding?.wrappedValue == true, let content, let window = anchor.window else {
                close()
                return
            }
            self.anchor = anchor
            if panel == nil || parent !== window {
                close()
                parent = window
                let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
                let maximumSize = Self.maximumPopoverSize(in: visibleFrame)
                let host = NSHostingView(
                    rootView: LoffoPopoverSurface(
                        edge: .top, maximumSize: maximumSize, cornerRadius: cornerRadius,
                        showsArrow: showsArrow, content: content))
                let panel = PopoverWindow(
                    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                    defer: false)
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = true
                panel.isReleasedWhenClosed = false
                panel.contentView = host
                panel.appearance = window.effectiveAppearance
                panel.becomesKeyOnlyIfNeeded = true
                window.addChildWindow(panel, ordered: .above)
                self.host = host
                self.panel = panel
                let center = NotificationCenter.default
                moveObserver = center.addObserver(
                    forName: NSWindow.didMoveNotification, object: window, queue: .main
                ) { [weak self] _ in MainActor.assumeIsolated { self?.reposition() } }
                resizeObserver = center.addObserver(
                    forName: NSWindow.didResizeNotification, object: window, queue: .main
                ) { [weak self] _ in MainActor.assumeIsolated { self?.reposition() } }
                closeObserver = center.addObserver(
                    forName: NSWindow.willCloseNotification, object: window, queue: .main
                ) { [weak self] _ in MainActor.assumeIsolated { self?.dismiss() } }
                resignObserver = center.addObserver(
                    forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
                ) { [weak self] _ in MainActor.assumeIsolated { self?.dismiss() } }
                scrollView =
                    sequence(first: anchor.superview, next: { $0?.superview })
                    .compactMap { $0 as? NSClipView }
                    .first
                if let scrollView {
                    originalPostsBoundsChangedNotifications = scrollView.postsBoundsChangedNotifications
                    scrollView.postsBoundsChangedNotifications = true
                    scrollObserver = center.addObserver(
                        forName: NSView.boundsDidChangeNotification, object: scrollView, queue: .main
                    ) { [weak self] _ in MainActor.assumeIsolated { self?.reposition() } }
                }
                eventMonitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.leftMouseDown, .rightMouseDown, .keyDown]
                ) { [weak self] event in
                    guard let self, let panel = self.panel else { return event }
                    if event.type == .keyDown {
                        guard event.window === panel || event.window === self.parent else { return event }
                        if event.keyCode == 53 {
                            self.dismiss()
                            return nil
                        }
                        if self.keyDown?(event) == true { return nil }
                        if event.keyCode == 48 { self.dismiss() }
                        return event
                    }
                    if event.type != .keyDown, event.window !== panel,
                        let anchor = self.anchor, let window = anchor.window
                    {
                        let location = NSEvent.mouseLocation
                        let anchorRect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
                        if !anchorRect.contains(location) { self.dismiss() }
                    }
                    return event
                }
            }
            panel?.appearance = window.effectiveAppearance
            panel?.setAccessibilityTitle(accessibilityTitle)
            reposition()
            panel?.orderFront(nil)
        }

        private func reposition() {
            guard let anchor, let window = anchor.window, let panel, let host, let content,
                let screen = window.screen ?? NSScreen.main
            else { return }
            let anchorRect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            if anchor.isHiddenOrHasHiddenAncestor {
                dismiss()
                return
            }
            if let scrollView {
                let visibleRect = window.convertToScreen(scrollView.convert(scrollView.bounds, to: nil))
                if !visibleRect.intersects(anchorRect) {
                    dismiss()
                    return
                }
            }
            let bounds = screen.visibleFrame.intersection(window.frame)
            guard !bounds.isEmpty, bounds.intersects(anchorRect) else {
                dismiss()
                return
            }
            var edge: Edge
            switch arrowEdge {
            case .top: edge = .top
            case .bottom: edge = .bottom
            case .leading: edge = .trailing
            case .trailing: edge = .leading
            }
            let visibleSize = bounds.size
            let maximumSize = Self.maximumPopoverSize(in: bounds)
            host.rootView = LoffoPopoverSurface(
                edge: edge, maximumSize: maximumSize, cornerRadius: cornerRadius,
                showsArrow: showsArrow, content: content)
            var size = host.fittingSize
            let arrowPad: CGFloat = showsArrow ? 5 : 0
            size.width = min(size.width, min(visibleSize.width, maximumSize.width + arrowPad))
            size.height = min(size.height, min(visibleSize.height, maximumSize.height + arrowPad))
            let placement = PopoverPlacement.resolve(
                anchor: anchorRect, size: size, visibleFrame: bounds, preferredEdge: edge,
                alignment: alignment, spacing: spacing)
            if placement.edge != edge {
                host.rootView = LoffoPopoverSurface(
                    edge: placement.edge, maximumSize: maximumSize, cornerRadius: cornerRadius,
                    showsArrow: showsArrow, content: content)
            }
            panel.setFrame(placement.frame, display: true)
        }

        private static func maximumPopoverSize(in visibleFrame: NSRect) -> CGSize {
            CGSize(
                width: max(1, min(420, visibleFrame.width - 24)),
                height: max(1, min(560, visibleFrame.height - 24)))
        }

        func close() {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            eventMonitor = nil
            let center = NotificationCenter.default
            if let moveObserver { center.removeObserver(moveObserver) }
            if let resizeObserver { center.removeObserver(resizeObserver) }
            if let scrollObserver { center.removeObserver(scrollObserver) }
            if let resignObserver { center.removeObserver(resignObserver) }
            if let closeObserver { center.removeObserver(closeObserver) }
            moveObserver = nil
            resizeObserver = nil
            scrollObserver = nil
            resignObserver = nil
            closeObserver = nil
            if let panel {
                parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            }
            panel = nil
            host = nil
            if let scrollView, let originalPostsBoundsChangedNotifications {
                scrollView.postsBoundsChangedNotifications = originalPostsBoundsChangedNotifications
            }
            scrollView = nil
            originalPostsBoundsChangedNotifications = nil
            parent = nil
        }

        private func dismiss() {
            binding?.wrappedValue = false
            close()
        }
    }
}

extension View {
    /// Anchors an application-styled panel to the source view and keeps it within the visible part of the parent window.
    public func loffoPopover<Content: View>(
        isPresented: Binding<Bool>,
        arrowEdge: Edge = .top,
        alignment: HorizontalAlignment = .center,
        showsArrow: Bool = true,
        spacing: CGFloat = 0,
        accessibilityTitle: String? = nil,
        cornerRadius: CGFloat = LoffoMetrics.cardRadius,
        keyDown: ((NSEvent) -> Bool)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        background(
            PopoverAnchor(
                isPresented: isPresented,
                arrowEdge: arrowEdge,
                alignment: alignment,
                showsArrow: showsArrow,
                spacing: spacing,
                accessibilityTitle: accessibilityTitle,
                cornerRadius: cornerRadius,
                keyDown: keyDown,
                content: content))
    }
}
