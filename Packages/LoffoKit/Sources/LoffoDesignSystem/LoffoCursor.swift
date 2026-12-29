import AppKit
import SwiftUI

public enum LoffoCursorKind: Sendable, Equatable {
    case arrow
    case pointingHand
    case resizeLeftRight

    var nsCursor: NSCursor {
        switch self {
        case .arrow: .arrow
        case .pointingHand: .pointingHand
        case .resizeLeftRight: .resizeLeftRight
        }
    }
}

private struct LoffoCursorModifier: ViewModifier {
    let kind: LoffoCursorKind
    @Environment(\.isEnabled) private var isEnabled

    private var effectiveKind: LoffoCursorKind {
        isEnabled ? kind : .arrow
    }

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(pointerStyle(for: effectiveKind))
        } else {
            content.overlay {
                LoffoLegacyCursorView(kind: effectiveKind)
            }
        }
    }

    @available(macOS 15.0, *)
    private func pointerStyle(for kind: LoffoCursorKind) -> PointerStyle {
        switch kind {
        case .arrow: .default
        case .pointingHand: .link
        case .resizeLeftRight: .columnResize
        }
    }
}

/// AppKit fallback for macOS 14 using `NSTrackingArea.cursorUpdate` so view teardown or scrolling
/// can never leave a mismatched `NSCursor.push()` stack behind.
private struct LoffoLegacyCursorView: NSViewRepresentable {
    let kind: LoffoCursorKind

    func makeNSView(context: Context) -> CursorTrackingNSView {
        CursorTrackingNSView(kind: kind)
    }

    func updateNSView(_ view: CursorTrackingNSView, context: Context) {
        view.update(kind: kind)
    }
}

/// Transparent AppKit shield that prevents underlying `NSTextView` cursor rects (such as I-beam)
/// from bleeding through SwiftUI overlays (Settings, Command Palette, Find Bar, modal cards).
public struct LoffoCursorShield: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> CursorTrackingNSView {
        CursorTrackingNSView(kind: .arrow)
    }

    public func updateNSView(_ view: CursorTrackingNSView, context: Context) {
        view.update(kind: .arrow)
    }
}

@MainActor public final class CursorTrackingNSView: NSView {
    private var kind: LoffoCursorKind
    private var trackingArea: NSTrackingArea?

    init(kind: LoffoCursorKind) {
        self.kind = kind
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(kind: LoffoCursorKind) {
        guard self.kind != kind else { return }
        self.kind = kind
        window?.invalidateCursorRects(for: self)
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: kind.nsCursor)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    public override func cursorUpdate(with event: NSEvent) {
        kind.nsCursor.set()
    }
}

extension View {
    /// Applies a native macOS cursor style (`pointingHand`, `arrow`, or `resizeLeftRight`),
    /// automatically falling back to `.arrow` when the control is disabled.
    public func loffoCursor(_ kind: LoffoCursorKind) -> some View {
        modifier(LoffoCursorModifier(kind: kind))
    }
}
