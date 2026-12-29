import AppKit
import SwiftUI

struct WorkspaceWindowLifecycle: NSViewRepresentable {
    let visibilityChanged: @MainActor (Bool) -> Void
    var windowChanged: (@MainActor (NSWindow?) -> Void)? = nil
    let closing: @MainActor () -> Void

    func makeNSView(context: Context) -> WorkspaceWindowView {
        WorkspaceWindowView(
            visibilityChanged: visibilityChanged, windowChanged: windowChanged, closing: closing)
    }
    func updateNSView(_ view: WorkspaceWindowView, context: Context) {
        view.visibilityChanged = visibilityChanged
        view.windowChanged = windowChanged
        view.closing = closing
    }
    static func dismantleNSView(_ view: WorkspaceWindowView, coordinator: ()) { view.disconnect() }
}

@MainActor final class WorkspaceWindowView: NSView {
    var visibilityChanged: @MainActor (Bool) -> Void
    var windowChanged: (@MainActor (NSWindow?) -> Void)?
    var closing: @MainActor () -> Void
    private weak var observedWindow: NSWindow?

    init(
        visibilityChanged: @escaping @MainActor (Bool) -> Void,
        windowChanged: (@MainActor (NSWindow?) -> Void)? = nil,
        closing: @escaping @MainActor () -> Void
    ) {
        self.visibilityChanged = visibilityChanged
        self.windowChanged = windowChanged
        self.closing = closing
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        disconnect()
        guard let window else { return }
        observedWindow = window
        windowChanged?(window)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = false
        }
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(publishVisibility), name: NSWindow.didChangeOcclusionStateNotification,
            object: window)
        center.addObserver(
            self, selector: #selector(willClose), name: NSWindow.willCloseNotification, object: window)
        Task { @MainActor [weak self] in self?.publishVisibility() }
    }

    @objc private func publishVisibility() {
        guard let observedWindow else { return }
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--preview-visible") {
                visibilityChanged(true)
                return
            }
        #endif
        visibilityChanged(observedWindow.occlusionState.contains(.visible))
    }

    @objc private func willClose() {
        // AppKit can keep the hosting hierarchy attached after its window closes.
        disconnect()
        closing()
    }

    func disconnect() {
        guard let observedWindow else { return }
        let center = NotificationCenter.default
        center.removeObserver(
            self, name: NSWindow.didChangeOcclusionStateNotification, object: observedWindow)
        center.removeObserver(self, name: NSWindow.willCloseNotification, object: observedWindow)
        windowChanged?(nil)
        self.observedWindow = nil
    }
}
