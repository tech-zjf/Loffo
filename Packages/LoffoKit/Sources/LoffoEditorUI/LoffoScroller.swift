import AppKit
import SwiftUI

/// A native NSScroller with a compact thumb and the system's native mouse interaction.
@MainActor final class LoffoScroller: NSScroller {
    static let thumbThickness: CGFloat = 5
    static let idleHideDelay: Duration = .seconds(1)
    var trackInsets = EdgeInsets()
    private var hideDeadline: ContinuousClock.Instant?
    private(set) var idleTask: Task<Void, Never>?
    private var hasShown = false
    private var isTrackingInteraction = false
    private var trackingArea: NSTrackingArea?

    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override var isOpaque: Bool { false }

    private var isVertical: Bool {
        if let scrollView = superview as? NSScrollView { return scrollView.verticalScroller === self }
        return bounds.height > bounds.width
    }

    override var frame: NSRect {
        get { super.frame }
        set {
            guard trackInsets != EdgeInsets(), let scrollView = superview as? NSScrollView,
                newValue.intersects(scrollView.bounds)
            else {
                super.frame = newValue
                return
            }
            // AppKit tiles both axes together. Intersect its proposed track with the straight
            // panel edge so the native junction and any existing inset count toward clearance.
            var track = newValue
            let viewport = scrollView.bounds
            if isVertical {
                track.origin.y = max(track.minY, viewport.minY + trackInsets.top)
                track.size.height = max(
                    0, min(newValue.maxY, viewport.maxY - trackInsets.bottom) - track.minY)
            } else {
                track.origin.x = max(track.minX, viewport.minX + trackInsets.leading)
                track.size.width = max(
                    0, min(newValue.maxX, viewport.maxX - trackInsets.trailing) - track.minX)
            }
            super.frame = track
        }
    }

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

    override func rect(for part: NSScroller.Part) -> NSRect {
        var rect = super.rect(for: part)
        guard !rect.isEmpty, part == .knob || part == .knobSlot else { return rect }
        // Native hit testing uses these rects. Include the outer edge where the thumb is drawn.
        if isVertical {
            rect.origin.x = bounds.minX
            rect.size.width = bounds.width
        } else {
            rect.origin.y = bounds.minY
            rect.size.height = bounds.height
        }
        return rect
    }

    override func drawKnob() {
        var thumb = rect(for: .knob)
        guard isEnabled, !thumb.isEmpty else { return }
        if isVertical {
            thumb.size.width = min(thumb.width, Self.thumbThickness)
            thumb.origin.x = bounds.maxX - thumb.width
        } else {
            thumb.size.height = min(thumb.height, Self.thumbThickness)
            thumb.origin.y = bounds.maxY - thumb.height
        }
        NSColor.secondaryLabelColor.withAlphaComponent(isHighlighted ? 0.72 : 0.48).setFill()
        backingAlignedRect(thumb, options: .alignAllEdgesInward).fill()
    }
}
