import Combine
import Foundation
import LoffoDomain
import LoffoEditorUI

/// Both groups resolve their label, toolbar, commands and editor from this same document.
/// The working-tree review owns a validated display receipt. Read-only tabs never create one.
@MainActor struct EditorPane {
    enum Route {
        case graph, staging, workspace, tab
    }

    let side: Bool
    let route: Route
    let item: EditorTabs.Item?
    let destination: EditorDestination?
    let presentation: CodePresentation?
    var preview: FilePreviewState = .none
    var failure: String?
    var loading = false
    var stale = false
    var navigation: CodeNavigation?
    var cursor = 0
    var baseline: String?

    var path: String? { destination?.path }
    var isSource: Bool { destination?.kind == .source }
    /// Reuse the plain source reader. Media viewports and review receipts are document-specific.
    var surfaceIdentity: EditorDestination? {
        if isSource, case .none = preview { return nil }
        return destination
    }

    var isComparison: Bool { route == .staging || (destination != nil && !isSource) }
    var scopeLabel: String? {
        switch destination?.kind {
        case .index(let row):
            return L10n.text(
                row.group == .staged
                    ? "HEAD → Index"
                    : row.group == .conflicts ? "Conflicts" : "Index → Working Tree")
        case .changes: return baseline ?? L10n.text("Compare files to HEAD")
        case .patch(let id, let base):
            guard let base else { return String(id.prefix(10)) }
            return String(base.prefix(8)) + " → " + id.prefix(8)
        default: return nil
        }
    }
}

/// Only visible standalone tabs use a reader. Switching destinations invalidates older
/// publishers, including callbacks from an earlier appearance of the same path.
@MainActor final class EditorPaneSession {
    let didChange = PassthroughSubject<Void, Never>()
    private var intent = UUID()
    private(set) var reloadID = UUID()

    func requestReload() {
        didChange.send()
        reloadID = UUID()
    }
    private(set) var destination: EditorDestination?
    private(set) var presentation: CodePresentation?
    private(set) var preview: FilePreviewState = .none
    private(set) var failure: String?
    private(set) var loading = false
    private(set) var cursor = 0
    private(set) var navigation: CodeNavigation?
    private var pendingInitialNavigation: (destination: EditorDestination, navigation: CodeNavigation)?

    func clear() {
        intent = UUID()
        if case .video(let video) = preview { video.close() }
        destination = nil
        preview = .none
        presentation = nil
        failure = nil
        navigation = nil
        cursor = 0
        loading = false
    }

    func setPendingInitialNavigation(_ value: CodeNavigation?, for target: EditorDestination) {
        if let value {
            pendingInitialNavigation = (target, value)
            if destination == target {
                didChange.send()
                navigation = value
            }
        } else if pendingInitialNavigation?.destination == target {
            pendingInitialNavigation = nil
        }
    }

    func applyNavigation(_ value: CodeNavigation) {
        didChange.send()
        navigation = value
    }

    func navigate(to line: Int) {
        applyNavigation(CodeNavigation(line: line))
    }

    func navigateHunk(_ delta: Int) {
        guard let lines = presentation?.hunkStarts, !lines.isEmpty else { return }
        cursor = (cursor + delta % lines.count + lines.count) % lines.count
        applyNavigation(CodeNavigation.hunk(index: cursor, unifiedRow: lines[cursor]))
    }

    func load(_ target: EditorDestination, model: WorkspaceModel) async {
        guard !Task.isCancelled else { return }
        didChange.send()
        let initialNav: CodeNavigation? =
            if let queued = pendingInitialNavigation, queued.destination == target {
                queued.navigation
            } else {
                nil
            }
        pendingInitialNavigation = nil
        if destination != target || target.kind == .source { clear() }
        let token = UUID()
        intent = token
        destination = target
        if let initialNav { navigation = initialNav }
        loading = true
        failure = nil
        do {
            switch target.kind {
            case .source:
                guard let reader = model.sideReader() else { throw CancellationError() }
                defer { if token == intent { clear() } }
                await reader.read(target.path) { [weak self] value in
                    guard let self, self.intent == token, !Task.isCancelled else {
                        if case .media(.video(let video)) = value { video.close() }
                        return
                    }
                    self.didChange.send()
                    self.loading = false
                    self.preview = .none
                    self.failure = nil
                    self.presentation = nil
                    switch value {
                    case .text(let text): self.presentation = text
                    case .media(.image(let image)): self.preview = .image(image)
                    case .media(.pdf(let pdf)): self.preview = .pdf(pdf)
                    case .media(.video(let video)): self.preview = .video(video)
                    case .error(let message): self.failure = message
                    }
                }
                return
            case .patch, .index, .changes:
                let value: CodePresentation
                if case .patch(let id, let parent) = target.kind {
                    let commit = FileCommit(id: id, subject: "", parents: parent.map { [$0] } ?? [])
                    value = try await model.historicalPatch(commit, parent: parent, path: target.path)
                } else {
                    value = try await model.tabComparison(target)
                }
                guard token == intent, !Task.isCancelled else { return }
                didChange.send()
                presentation = value
                loading = false
                if cursor >= value.hunkStarts.count { cursor = 0 }
            }
        } catch {
            guard token == intent, !Task.isCancelled else { return }
            didChange.send()
            loading = false
            presentation = nil
            failure = error.localizedDescription
        }
    }
}

extension WorkspaceModel {
    var focusedPane: EditorPane { pane(side: focusesSideEditor) }

    func pane(side: Bool) -> EditorPane {
        let item = (side ? sideTabs : tabs).current
        if graphVisible(side: side) {
            return EditorPane(side: side, route: .graph, item: nil, destination: nil, presentation: nil)
        }
        if !side, staging.active {
            let target = staging.selection.flatMap { id in
                staging.rows.byID[id].map { EditorDestination(path: $0.path, kind: .index(id)) }
            }
            return EditorPane(
                side: false, route: .staging, item: nil, destination: target,
                presentation: staging.presentation, failure: staging.error ?? staging.splitError,
                loading: staging.loading, navigation: staging.navigation, cursor: staging.cursor)
        }
        if !side, item == nil || item?.id.kind == .source || item?.id.kind == .changes {
            let target = selected.map { EditorDestination(path: $0, kind: showsDiff ? .changes : .source) }
            return EditorPane(
                side: false, route: .workspace, item: item, destination: target,
                presentation: presentation, preview: filePreview, failure: error, loading: isUpdating,
                stale: isPresentationStale, navigation: navigation, cursor: hunkCursor,
                baseline: displayedBaselineLabel)
        }
        let session = side ? companionPane : primaryPane
        guard let item, session.destination == item.id else {
            return EditorPane(
                side: side, route: .tab, item: item, destination: item?.id,
                presentation: nil, loading: item != nil)
        }
        return EditorPane(
            side: side, route: .tab, item: item, destination: item.id,
            presentation: session.presentation, preview: session.preview, failure: session.failure,
            loading: session.loading, navigation: session.navigation, cursor: session.cursor)
    }
}
