import Foundation

public struct RecentProjectEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: String { standardizedPath }
    public let standardizedPath: String
    public let displayName: String
    public let lastOpenedAt: Date

    public init(standardizedPath: String, displayName: String, lastOpenedAt: Date = Date()) {
        self.standardizedPath = standardizedPath
        self.displayName = displayName
        self.lastOpenedAt = lastOpenedAt
    }

    public var url: URL { URL(fileURLWithPath: standardizedPath) }

    public var abbreviatedPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        if standardizedPath == home { return "~" }
        if standardizedPath.hasPrefix(home + "/") {
            return "~" + String(standardizedPath.dropFirst(home.count))
        }
        return standardizedPath
    }
}

/// Versioned recent-project list stored in `UserDefaults`. Corrupt data falls back cleanly.
/// Instantiated in the composition root (`Apps/Loffo`) and injected explicitly.
@MainActor public final class RecentProjectsStore: ObservableObject {
    private struct Payload: Codable {
        static let currentSchema = 1
        let schemaVersion: Int
        let entries: [RecentProjectEntry]
    }

    public static let maximumEntries = 12
    private static let storageKey = "Loffo.recentProjects.v1"

    @Published public private(set) var entries: [RecentProjectEntry] = []
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.entries = Self.load(from: defaults)
    }

    public func record(_ url: URL, now: Date = Date()) {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        let path = canonical.path
        guard !path.isEmpty, path != "/" else { return }
        let name = canonical.lastPathComponent.isEmpty ? path : canonical.lastPathComponent
        var updated = entries.filter { $0.standardizedPath != path }
        updated.insert(
            RecentProjectEntry(standardizedPath: path, displayName: name, lastOpenedAt: now),
            at: 0)
        if updated.count > Self.maximumEntries {
            updated = Array(updated.prefix(Self.maximumEntries))
        }
        entries = updated
        persist()
    }

    public func remove(_ standardizedPath: String) {
        entries.removeAll { $0.standardizedPath == standardizedPath }
        persist()
    }

    public func clear() {
        entries = []
        defaults.removeObject(forKey: Self.storageKey)
    }

    private func persist() {
        let payload = Payload(schemaVersion: Payload.currentSchema, entries: entries)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    private static func load(from defaults: UserDefaults) -> [RecentProjectEntry] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
            payload.schemaVersion == Payload.currentSchema
        else {
            defaults.removeObject(forKey: storageKey)
            return []
        }
        return Array(payload.entries.prefix(maximumEntries))
    }
}
