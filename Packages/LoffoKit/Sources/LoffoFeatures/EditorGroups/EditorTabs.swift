import AppKit
import LoffoDesignSystem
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

    var isIndex: Bool {
        if case .index = kind { return true }
        return false
    }

    var tooltip: String {
        guard case .patch(let target, let base) = kind else { return path }
        return path + "\n" + (base.map { $0 + " → " } ?? "") + target
    }

    var title: String {
        let name = (path as NSString).lastPathComponent
        if case .patch(let id, _) = kind { return name + " · " + id.prefix(8) }
        if case .index(let row) = kind {
            return name + " · " + L10n.text(row.group.rawValue)
        }
        return name
    }
}

/// Only visible panes own readers. Inactive tabs hold a small restoration bookmark.
@MainActor struct EditorTabs {
    @MainActor struct Item: Identifiable {
        let id: EditorDestination
        var pinned: Bool
        let tabWidth: CGFloat

        init(id: EditorDestination, pinned: Bool) {
            self.id = id
            self.pinned = pinned
            // Measure once on creation. Keep the same width when the preview becomes pinned.
            let font = NSFont.systemFont(ofSize: LoffoTypography.metadataSize)
            let text = (id.title as NSString).size(withAttributes: [.font: font]).width
            // Icon, gap, insets and close control occupy 56 points.
            tabWidth = max(96, min(186, ceil(text) + 4) + 56)
        }

        let bookmark = EditorReadingSession(retainsSourceForMapping: false)
        let splitBookmarks = SplitBookmarks()

        @MainActor final class SplitBookmarks {
            lazy var before = EditorReadingSession(retainsSourceForMapping: false)
            lazy var after = EditorReadingSession(retainsSourceForMapping: false)
        }
    }

    private(set) var items: [Item] = []
    // Tab chrome can skip document, Git and syntax publications while its inputs are unchanged.
    private(set) var revision = UUID()
    // Look up the visible document once per tab operation, never on syntax or scroll notifications.
    private(set) var activeIndex: Int?
    var current: Item? { activeIndex.map { items[$0] } }
    var active: EditorDestination? { current?.id }

    mutating func open(_ destination: EditorDestination) {
        guard active != destination else { return }
        revision = UUID()
        if let existing = items.firstIndex(where: { $0.id == destination }) {
            activeIndex = existing
        } else if let preview = items.firstIndex(where: { !$0.pinned }) {
            items[preview] = Item(id: destination, pinned: false)
            activeIndex = preview
        } else {
            activeIndex = items.endIndex
            items.append(Item(id: destination, pinned: false))
        }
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
        if item.id == neighbor, let existing = items.firstIndex(where: { $0.id == item.id }) {
            pin(item.id)
            activeIndex = existing
            revision = UUID()
            return
        }
        let existing = items.first { $0.id == item.id }
        items.removeAll { $0.id == item.id }
        var incoming = existing ?? item
        incoming.pinned = true
        let index = items.firstIndex { $0.id == neighbor } ?? items.endIndex
        items.insert(incoming, at: index)
        activeIndex = index
        revision = UUID()
    }

    mutating func close(_ destination: EditorDestination) {
        guard let index = items.firstIndex(where: { $0.id == destination }) else { return }
        revision = UUID()
        items.remove(at: index)
        if let activeIndex {
            if index == activeIndex {
                self.activeIndex = items.isEmpty ? nil : min(index, items.count - 1)
            } else if index < activeIndex {
                self.activeIndex = activeIndex - 1
            }
        }
    }
}
