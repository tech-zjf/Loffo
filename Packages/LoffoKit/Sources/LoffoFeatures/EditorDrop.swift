import AppKit
import LoffoDesignSystem
import SwiftUI
import UniformTypeIdentifiers

/// Only the drag token crosses the pasteboard. Paths and Git versions stay in the originating window.
@MainActor final class EditorDragSession {
    static let type = UTType(exportedAs: "app.loffo.editor-item")
    enum Origin {
        case file(EditorDestination)
        case tab(EditorDestination, side: Bool)
        case graph
    }
    private(set) var pending: (UUID, Origin)?

    func begin(_ origin: Origin) -> NSItemProvider {
        let token = UUID()
        pending = (token, origin)
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: Self.type.identifier, visibility: .ownProcess
        ) { complete in
            complete(Data(token.uuidString.utf8), nil)
            return nil
        }
        return provider
    }

    func take(_ bytes: Data) -> Origin? {
        guard let (token, source) = pending, Data(token.uuidString.utf8) == bytes else { return nil }
        clear()
        return source
    }

    func clear() { pending = nil }
}

extension WorkspaceModel {
    func dropEditor(
        _ origin: EditorDragSession.Origin, side: Bool, before: EditorDestination? = nil, copy: Bool = false
    ) {
        switch origin {
        case .graph:
            placeGraph(toSide: side)
        case .file(let id):
            let item = EditorTabs.Item(id: id, pinned: true)
            if side { sideTabs.insert(item, before: before) } else { tabs.insert(item, before: before) }
            openEditor(id, toSide: side)
        case .tab(let id, let sourceSide):
            let source = sourceSide ? sideTabs : tabs
            guard let old = source.items.first(where: { $0.id == id }) else { return }
            let item = copy && sourceSide != side ? EditorTabs.Item(id: id, pinned: true) : old
            if side { sideTabs.insert(item, before: before) } else { tabs.insert(item, before: before) }
            if sourceSide != side && !copy {
                if sourceSide {
                    sideTabs.close(id)
                } else {
                    let wasCurrent = tabs.active == id
                    tabs.close(id)
                    if wasCurrent {
                        restorePrimaryAfterTransfer()
                    }
                }
            }
            openEditor(id, toSide: side)
            if !hasSideGroup { sideLeads = false }
        }
    }
}

struct EditorDropArea: ViewModifier {
    let model: WorkspaceModel
    let side: Bool
    var before: EditorDestination?
    var tab = false
    @State private var highlight: EditorDropDelegate.Zone?

    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        .contentShape(Rectangle())
        .overlay(alignment: highlight == .leading || tab ? .leading : .trailing) {
            if let highlight {
                Rectangle().fill(LoffoPalette.accent.opacity(tab ? 0.8 : 0.12))
                    .frame(width: tab ? 2 : (highlight == .group ? width : width / 2))
                    .allowsHitTesting(false)
            }
        }
        .onDrop(
            of: [EditorDragSession.type],
            delegate: EditorDropDelegate(
                model: model, side: side, before: before, tab: tab, width: width,
                highlight: $highlight))
    }
}

@MainActor private struct EditorDropDelegate: DropDelegate {
    enum Zone { case group, leading, trailing }
    let model: WorkspaceModel
    let side: Bool
    let before: EditorDestination?
    let tab: Bool
    let width: CGFloat
    @Binding var highlight: Zone?

    private func zone(_ x: CGFloat) -> Zone {
        guard !tab, !side else { return .group }
        if x < width * 0.22 { return .leading }
        if x > width * 0.78 { return .trailing }
        return .group
    }

    func validateDrop(info: DropInfo) -> Bool { model.editorDrag.pending != nil }
    func dropEntered(info: DropInfo) { highlight = zone(info.location.x) }
    func dropExited(info: DropInfo) { highlight = nil }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        highlight = zone(info.location.x)
        if case .tab = model.editorDrag.pending?.1, !NSEvent.modifierFlags.contains(.option) {
            return DropProposal(operation: .move)
        }
        return DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        highlight = nil
        guard let provider = info.itemProviders(for: [EditorDragSession.type]).first else { return false }
        let target = zone(info.location.x)
        let copy = NSEvent.modifierFlags.contains(.option)
        provider.loadDataRepresentation(forTypeIdentifier: EditorDragSession.type.identifier) { data, _ in
            guard let data else { return }
            Task { @MainActor in
                guard let origin = model.editorDrag.take(data) else { return }
                if target != .group { model.sideLeads = target == .leading }
                model.dropEditor(origin, side: target == .group ? side : true, before: before, copy: copy)
            }
        }
        return true
    }
}
