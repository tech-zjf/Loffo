import AppKit
import Combine
import Foundation
import LoffoDomain

public struct PendingWindowRequest: Sendable, Equatable {
    public let projectURL: URL
    public let relativeFile: String?
    public let line: Int?
    public let openInDiff: Bool

    public init(
        projectURL: URL, relativeFile: String? = nil, line: Int? = nil, openInDiff: Bool = false
    ) {
        self.projectURL = projectURL
        self.relativeFile = relativeFile
        self.line = line
        self.openInDiff = openInDiff
    }
}

/// App-wide registry tracking live workspace windows by canonical folder path so worktree
/// switches and CLI invocations focus existing windows in 0 ms instead of duplicating them.
/// Instantiated in the composition root (`Apps/Loffo`) and injected explicitly.
@MainActor public final class OpenWindowTracker: ObservableObject {
    private struct Entry {
        weak var window: NSWindow?
        weak var model: WorkspaceModel?
        var standardizedPath: String?
        var openWindow: (@MainActor () -> Void)?
    }

    private var entries: [UUID: Entry] = [:]
    private var queuedRequests: [PendingWindowRequest] = []
    @Published public private(set) var openPaths: Set<String> = []
    /// Optional fallback spawner when no live window entry currently holds an `openWindow` closure.
    public var fallbackSpawnWindow: (@MainActor () -> Void)?

    public init() {}

    public func register(
        id: UUID,
        window: NSWindow?,
        model: WorkspaceModel,
        root: URL?,
        openWindow: (@MainActor () -> Void)? = nil
    ) {
        let canonical = root.map { Self.canonicalPath($0) }
        let preservedOpen = openWindow ?? entries[id]?.openWindow
        entries[id] = Entry(
            window: window,
            model: model,
            standardizedPath: canonical,
            openWindow: preservedOpen)
        pruneAndPublish()
    }

    public func unregister(id: UUID) {
        entries.removeValue(forKey: id)
        pruneAndPublish()
    }

    public func dequeuePendingRequest() -> PendingWindowRequest? {
        guard !queuedRequests.isEmpty else { return nil }
        return queuedRequests.removeFirst()
    }

    public func isOpen(_ url: URL) -> Bool {
        openPaths.contains(Self.canonicalPath(url))
    }

    public func isOpen(standardizedPath: String) -> Bool {
        openPaths.contains(standardizedPath)
    }

    @discardableResult
    public func focusExistingWindow(for url: URL, request: PendingWindowRequest? = nil) -> Bool {
        let target = Self.canonicalPath(url)
        pruneAndPublish()
        for entry in entries.values where entry.standardizedPath == target {
            guard let window = entry.window else { continue }
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp?.activate(ignoringOtherApps: true)
            if let request, let model = entry.model {
                applyNavigation(request, to: model)
            }
            return true
        }
        return false
    }

    public func openOrFocus(_ request: PendingWindowRequest, preferNewWindow: Bool = true) {
        if focusExistingWindow(for: request.projectURL, request: request) {
            return
        }
        pruneAndPublish()
        if !preferNewWindow
            || entries.values.contains(where: { $0.standardizedPath == nil && $0.window != nil }),
            let emptyEntry = entries.values.first(where: { $0.standardizedPath == nil && $0.model != nil }),
            let model = emptyEntry.model
        {
            if let win = emptyEntry.window {
                if win.isMiniaturized { win.deminiaturize(nil) }
                win.makeKeyAndOrderFront(nil)
                NSApp?.activate(ignoringOtherApps: true)
            }
            Task { @MainActor in
                await model.open(request.projectURL)
                self.applyNavigation(request, to: model)
            }
            return
        }
        queuedRequests.append(request)
        if let liveSpawner = activeWindowSpawner() {
            liveSpawner()
        } else {
            fallbackSpawnWindow?()
        }
        NSApp?.activate(ignoringOtherApps: true)
    }

    private func activeWindowSpawner() -> (@MainActor () -> Void)? {
        if let keyed = entries.values.first(where: {
            $0.window?.isKeyWindow == true && $0.openWindow != nil
        })?.openWindow {
            return keyed
        }
        return entries.values.first(where: { $0.window != nil && $0.openWindow != nil })?.openWindow
            ?? entries.values.first(where: { $0.openWindow != nil })?.openWindow
    }

    private func applyNavigation(_ request: PendingWindowRequest, to model: WorkspaceModel) {
        if request.openInDiff {
            model.setDiff(true)
        }
        if let file = request.relativeFile, !file.isEmpty {
            let initialNav = request.line.flatMap { $0 >= 1 ? CodeNavigation.sourceLine($0) : nil }
            model.openEditor(
                EditorDestination(path: file, kind: model.showsDiff ? .changes : .source),
                initialNavigation: initialNav)
        }
    }

    public static func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func pruneAndPublish() {
        entries = entries.filter { $0.value.window != nil || $0.value.model != nil }
        let next = Set(entries.values.compactMap(\.standardizedPath))
        if next != openPaths {
            openPaths = next
        }
    }
}
