import Foundation
import LoffoEditorUI

/// A tab identifies what to reopen. File identity uses Git's spelling even on a normalizing volume.
struct EditorDestination: Hashable {
    enum Kind: Hashable {
        case source, changes
        case index(StagingRow.ID)
        case patch(commit: String, parent: String?)
    }
    let path: String
    let kind: Kind

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.path.utf8.elementsEqual(rhs.path.utf8)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(path)
    }

    var title: String {
        let name = (path as NSString).lastPathComponent
        if case .patch(let id, _) = kind { return name + " · " + id.prefix(8) }
        return name
    }
}

/// Only visible panes own readers. Inactive tabs hold a small restoration bookmark.
@MainActor struct EditorTabs {
    @MainActor struct Item: Identifiable {
        let id: EditorDestination
        var pinned: Bool
        let bookmark = EditorReadingSession(retainsSourceForMapping: false)
    }

    private(set) var items: [Item] = []
    // Tab chrome can skip document, Git and syntax publications while its inputs are unchanged.
    private(set) var revision = UUID()
    private(set) var active: EditorDestination?
    var current: Item? { items.first { $0.id == active } }

    mutating func open(_ destination: EditorDestination) {
        guard active != destination else { return }
        revision = UUID()
        if !items.contains(where: { $0.id == destination }) {
            let item = Item(id: destination, pinned: false)
            if let preview = items.firstIndex(where: { !$0.pinned }) {
                items[preview] = item
            } else {
                items.append(item)
            }
        }
        active = destination
    }

    mutating func pin(_ destination: EditorDestination) {
        guard let index = items.firstIndex(where: { $0.id == destination }), !items[index].pinned else {
            return
        }
        items[index].pinned = true
        revision = UUID()
    }

    /// A deliberate drop keeps the existing preview and the transferred reading position.
    mutating func insert(_ item: Item, before neighbor: EditorDestination? = nil) {
        if item.id == neighbor {
            pin(item.id)
            active = item.id
            revision = UUID()
            return
        }
        let existing = items.first { $0.id == item.id }
        items.removeAll { $0.id == item.id }
        var incoming = existing ?? item
        incoming.pinned = true
        let index = items.firstIndex { $0.id == neighbor } ?? items.endIndex
        items.insert(incoming, at: index)
        active = item.id
        revision = UUID()
    }

    mutating func close(_ destination: EditorDestination) {
        guard let index = items.firstIndex(where: { $0.id == destination }) else { return }
        revision = UUID()
        items.remove(at: index)
        if active == destination { active = items.isEmpty ? nil : items[min(index, items.count - 1)].id }
    }
}
