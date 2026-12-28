import Foundation

public struct WorktreeActivitySummary: Sendable, Hashable {
    /// Seconds within which recent file writes indicate an active AI agent burst.
    public static let activeWritingWindowSeconds: TimeInterval = 25

    public let changedFileCount: Int
    public let untrackedFileCount: Int
    public let latestModificationAt: Date?

    public init(
        changedFileCount: Int,
        untrackedFileCount: Int = 0,
        latestModificationAt: Date? = nil
    ) {
        self.changedFileCount = max(0, changedFileCount)
        self.untrackedFileCount = max(0, untrackedFileCount)
        self.latestModificationAt = latestModificationAt
    }

    public var isClean: Bool { changedFileCount == 0 }

    public func isActivelyWriting(now: Date = Date()) -> Bool {
        guard changedFileCount > 0, let latest = latestModificationAt else { return false }
        return now.timeIntervalSince(latest) <= Self.activeWritingWindowSeconds
    }

    public func relativeAgeLabel(now: Date = Date()) -> String? {
        guard let latest = latestModificationAt else { return nil }
        let elapsed = max(0, Int(now.timeIntervalSince(latest)))
        if elapsed < 5 { return DomainStrings.text("now") }
        if elapsed < 60 { return DomainStrings.format("%lds", elapsed) }
        let minutes = elapsed / 60
        if minutes < 60 { return DomainStrings.format("%ldm", minutes) }
        let hours = minutes / 60
        if hours < 24 { return DomainStrings.format("%ldh", hours) }
        return DomainStrings.format("%ldd", hours / 24)
    }
}

public struct RepositoryWorktree: Sendable, Hashable, Identifiable {
    public var id: String { standardizedPath }
    public let url: URL
    public let standardizedPath: String
    public let headCommit: String?
    public let branch: String?
    public let isBare: Bool
    public let isDetached: Bool
    public let isLocked: Bool
    public let isPrunable: Bool
    public let isMain: Bool
    public let activity: WorktreeActivitySummary?

    public init(
        url: URL,
        standardizedPath: String,
        headCommit: String? = nil,
        branch: String? = nil,
        isBare: Bool = false,
        isDetached: Bool = false,
        isLocked: Bool = false,
        isPrunable: Bool = false,
        isMain: Bool = false,
        activity: WorktreeActivitySummary? = nil
    ) {
        self.url = url
        self.standardizedPath = standardizedPath
        self.headCommit = headCommit
        self.branch = branch
        self.isBare = isBare
        self.isDetached = isDetached
        self.isLocked = isLocked
        self.isPrunable = isPrunable
        self.isMain = isMain
        self.activity = activity
    }

    public func withActivity(_ summary: WorktreeActivitySummary?) -> Self {
        RepositoryWorktree(
            url: url,
            standardizedPath: standardizedPath,
            headCommit: headCommit,
            branch: branch,
            isBare: isBare,
            isDetached: isDetached,
            isLocked: isLocked,
            isPrunable: isPrunable,
            isMain: isMain,
            activity: summary)
    }

    public var folderName: String {
        url.lastPathComponent.isEmpty ? standardizedPath : url.lastPathComponent
    }

    public var shortCommit: String? {
        guard let headCommit, !headCommit.isEmpty else { return nil }
        return String(headCommit.prefix(7))
    }

    public var displayBranch: String {
        if let branch, !branch.isEmpty { return branch }
        if isBare { return DomainStrings.text("bare") }
        if let shortCommit { return "HEAD @ \(shortCommit)" }
        return DomainStrings.text("Detached HEAD")
    }

    public var abbreviatedPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        if standardizedPath == home { return "~" }
        if standardizedPath.hasPrefix(home + "/") {
            return "~" + String(standardizedPath.dropFirst(home.count))
        }
        return standardizedPath
    }
}

/// Discovers sibling Git worktrees sharing the current repository's common directory.
public protocol WorkspaceWorktreeReading: Sendable {
    func worktrees(in root: URL) async throws -> [RepositoryWorktree]
}
