import Foundation
import LoffoDomain

struct WorkspaceRevisionKey: Hashable {
    let workspace: OpenedWorkspaceRoot
    let revision: String
    let pathBytes: Data

    init?(workspace: OpenedWorkspaceRoot, revision: String?, path: String) {
        guard workspace.identity != nil, let revision else { return nil }
        self.workspace = workspace
        self.revision = revision
        pathBytes = Data(path.utf8)
    }
}

/// Retains immutable objects from one verified workspace revision within a separate byte budget.
@MainActor final class WorkspaceRevisionCache<Value> {
    private struct Entry {
        let value: Value
        let bytes: Int
    }

    private var entries: [WorkspaceRevisionKey: Entry] = [:]
    private var order: [WorkspaceRevisionKey] = []
    private var bytes = 0
    private let maximumBytes: Int
    private let maximumEntries: Int

    init(maximumBytes: Int, maximumEntries: Int) {
        self.maximumBytes = maximumBytes
        self.maximumEntries = maximumEntries
    }

    var cachedBytes: Int { bytes }

    func value(for key: WorkspaceRevisionKey) -> Value? {
        guard let entry = entries[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return entry.value
    }

    func insert(_ value: Value, for key: WorkspaceRevisionKey, estimatedBytes: Int) {
        let cost = key.pathBytes.count + key.revision.utf8.count + estimatedBytes + 256
        guard cost <= maximumBytes else { return }
        remove(key)
        while bytes + cost > maximumBytes || order.count >= maximumEntries {
            remove(order[0])
        }
        entries[key] = Entry(value: value, bytes: cost)
        order.append(key)
        bytes += cost
    }

    func remove(workspace: OpenedWorkspaceRoot) {
        for key in entries.keys.filter({ $0.workspace == workspace }) { remove(key) }
    }

    func removeAll() {
        entries.removeAll()
        order.removeAll()
        bytes = 0
    }

    private func remove(_ key: WorkspaceRevisionKey) {
        if let entry = entries.removeValue(forKey: key) { bytes -= entry.bytes }
        order.removeAll { $0 == key }
    }
}
