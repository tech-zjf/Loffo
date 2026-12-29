import AppKit
import LoffoDesignSystem
import SwiftUI

/// A one-point separator with a wider hit region. AppKit delivers individual drag events; there is
/// no nested tracking loop and closing a window cannot leave a pushed cursor or an active timer.
public struct PaneResizeHandle: NSViewRepresentable {
    public let label: String
    public let value: Double
    public let onBegin: () -> Void
    public let onDrag: (CGFloat) -> Void
    public let onEnd: () -> Void
    public let onStep: (CGFloat) -> Void
    public let onReset: () -> Void

    public init(
        label: String, value: Double, onBegin: @escaping () -> Void,
        onDrag: @escaping (CGFloat) -> Void, onEnd: @escaping () -> Void,
        onStep: @escaping (CGFloat) -> Void, onReset: @escaping () -> Void
    ) {
        self.label = label
        self.value = value
        self.onBegin = onBegin
        self.onDrag = onDrag
        self.onEnd = onEnd
        self.onStep = onStep
        self.onReset = onReset
    }

    public func makeNSView(context: Context) -> PaneResizeHandleView { PaneResizeHandleView() }
    public func updateNSView(_ view: PaneResizeHandleView, context: Context) {
        view.actions = self
        view.setAccessibilityLabel(label)
        view.setAccessibilityValue(value)
    }
}

@MainActor public final class PaneResizeHandleView: NSView {
    var actions: PaneResizeHandle?
    private var start: CGFloat?
    public override var acceptsFirstResponder: Bool { true }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
    }
    required init?(coder: NSCoder) { nil }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        NSColor(LoffoPalette.border).setFill()
        NSRect(x: floor(bounds.midX), y: 0, width: 1, height: bounds.height).fill()
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setFill()
            NSRect(x: floor(bounds.midX), y: max(0, bounds.midY - 20), width: 1, height: 40).fill()
        }
    }

    public override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, start != nil {
            start = nil
            actions?.onEnd()
        }
        super.viewWillMove(toWindow: newWindow)
    }
    public override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }
    public override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }
    public override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            actions?.onReset()
            return
        }
        start = event.locationInWindow.x
        actions?.onBegin()
    }
    public override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        actions?.onDrag(event.locationInWindow.x - start)
    }
    public override func mouseUp(with event: NSEvent) {
        start = nil
        actions?.onEnd()
    }
    public override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: actions?.onStep(-20)
        case 124: actions?.onStep(20)
        case 36: actions?.onReset()
        default: super.keyDown(with: event)
        }
    }
    public override func accessibilityPerformIncrement() -> Bool {
        actions?.onStep(20)
        return true
    }
    public override func accessibilityPerformDecrement() -> Bool {
        actions?.onStep(-20)
        return true
    }
}
