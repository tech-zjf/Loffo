import AppKit
import SwiftUI

/// Each workspace shares one restore point across its title bar, tab strips and status bar.
@MainActor final class WindowFill {
    private var restore: (original: NSRect, available: NSRect)?

    func toggle(_ window: NSWindow) {
        guard window.styleMask.contains(.resizable), !window.styleMask.contains(.fullScreen),
            !window.inLiveResize, window.attachedSheet == nil, let screen = window.screen
        else { return }
        let target = nextFrame(current: window.frame, available: screen.visibleFrame)
        window.setFrame(target, display: true)
    }

    func nextFrame(current: NSRect, available: NSRect) -> NSRect {
        guard let restore,
            current == available || current == restore.available
                || (available != restore.available && current.size == restore.available.size)
        else {
            // Resizing manually establishes a new restore point on the next double-click.
            self.restore = (current, available)
            return available
        }
        self.restore = nil
        guard available != restore.available else { return restore.original }
        // Displays may have negative origins and different menu/Dock insets. Transfer the old
        // top-left offset to the current display, keeping the restored window on screen.
        let width = min(restore.original.width, available.width)
        let height = min(restore.original.height, available.height)
        let x = available.minX + (restore.original.minX - restore.available.minX)
        let top = available.maxY - (restore.available.maxY - restore.original.maxY)
        return NSRect(
            x: min(max(x, available.minX), available.maxX - width),
            y: min(max(top - height, available.minY), available.maxY - height),
            width: width, height: height)
    }
}

private enum WindowFillKey: EnvironmentKey {
    static let defaultValue: WindowFill? = nil
}

extension EnvironmentValues {
    var windowFill: WindowFill? {
        get { self[WindowFillKey.self] }
        set { self[WindowFillKey.self] = newValue }
    }
}

/// Mounted only behind unused chrome, never over editor text, tab buttons or title bar controls.
struct WindowTitleBarBackground: NSViewRepresentable {
    @Environment(\.windowFill) private var fill

    func makeNSView(context: Context) -> DragArea { DragArea() }

    func updateNSView(_ view: DragArea, context: Context) { view.fill = fill }

    final class DragArea: NSView {
        var fill: WindowFill?

        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let window, !event.modifierFlags.contains(.control) else {
                super.mouseDown(with: event)
                return
            }
            if event.clickCount == 2 {
                fill?.toggle(window)
            } else if event.clickCount == 1 {
                window.performDrag(with: event)
            }
        }
    }
}
