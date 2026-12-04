import Foundation

public struct FileCommit: Identifiable, Sendable {
    public let id: String
    public let subject: String
    public let committedAt: Date?
    public let author: String
    public let parents: [String]
    public init(
        id: String, subject: String, committedAt: Date? = nil, author: String = "", parents: [String] = []
    ) {
        self.author = author
        self.parents = parents
        self.id = id
        self.subject = subject
        self.committedAt = committedAt
    }
}

/// Bounded history for one path captured at a verified HEAD revision.
public struct FileHistorySnapshot: Sendable {
    public let commits: [FileCommit]
    /// The complete HEAD identity validated before and after collecting the commits.
    public let revision: String?

    public init(commits: [FileCommit], revision: String?) {
        self.commits = commits
        self.revision = revision
    }
}

/// One bounded page of local repository history, read against a fixed HEAD revision.
public struct RepositoryHistoryPage: Sendable {
    public static let maximumCommitCount = 200

    public let revision: String?
    public let commits: [FileCommit]
    public let nextOffset: Int
    public let hasMore: Bool
    /// True when additional older commits exist beyond the bounded history budget.
    public let isLimited: Bool

    public init(
        revision: String?, commits: [FileCommit], nextOffset: Int, hasMore: Bool,
        isLimited: Bool = false
    ) {
        self.revision = revision
        self.commits = commits
        self.nextOffset = nextOffset
        self.hasMore = hasMore
        self.isLimited = isLimited
    }
}
