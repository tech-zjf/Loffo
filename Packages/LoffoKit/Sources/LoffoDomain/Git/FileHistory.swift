import Foundation

public struct FileCommit: Identifiable, Sendable {
    public let id: String
    public let subject: String
    public let committedAt: Date?
    public let author: String
    public let parents: [String]
    public let repositoryPath: String?
    public init(
        id: String, subject: String, committedAt: Date? = nil, author: String = "", parents: [String] = [],
        repositoryPath: String? = nil
    ) {
        self.repositoryPath = repositoryPath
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

/// One bounded page of local repository history, read against a fixed local ref snapshot.
public struct RepositoryHistoryPage: Sendable {
    public static let maximumCommitCount = 200
    public static let maximumReferenceCount = 200

    /// In-process pagination token for the fixed HEAD and local ref snapshot.
    public let revision: String?
    /// The checked-out commit, separate from the paging token that pins all displayed refs.
    public let headCommit: String?
    public let commits: [FileCommit]
    /// The symbolic HEAD ref, including an unborn branch, or nil when HEAD is detached.
    public let headReference: String?
    /// Local refs captured with this page. Remote refs are local tracking refs only.
    public let references: [RepositoryReference]
    public let referencesAreLimited: Bool
    public let tracking: RepositoryTracking?
    public let nextOffset: Int
    public let hasMore: Bool
    /// True when additional older commits exist beyond the bounded history budget.
    public let isLimited: Bool

    public init(
        revision: String?, commits: [FileCommit], nextOffset: Int, hasMore: Bool,
        isLimited: Bool = false, headReference: String? = nil,
        references: [RepositoryReference] = [], referencesAreLimited: Bool = false,
        headCommit: String? = nil, tracking: RepositoryTracking? = nil
    ) {
        self.revision = revision
        self.headCommit = headCommit
        self.tracking = tracking
        self.commits = commits
        self.headReference = headReference
        self.references = references
        self.referencesAreLimited = referencesAreLimited
        self.nextOffset = nextOffset
        self.hasMore = hasMore
        self.isLimited = isLimited
    }
}

public enum RepositoryReferenceKind: String, Sendable, CaseIterable {
    case localBranch
    case remoteBranch
    case tag

    package var prefix: String {
        switch self {
        case .localBranch: "refs/heads/"
        case .remoteBranch: "refs/remotes/"
        case .tag: "refs/tags/"
        }
    }

    package func contains(_ name: String) -> Bool {
        name.utf8.starts(with: prefix.utf8)
    }
}

/// Controls which captured references contribute commits to the repository graph.
public struct RepositoryHistoryFilter: Equatable, Sendable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.referenceName.map { Data($0.utf8) } == rhs.referenceName.map { Data($0.utf8) }
            && lhs.direction == rhs.direction && lhs.showsRemoteBranches == rhs.showsRemoteBranches
    }

    /// A fully qualified local reference name. `nil` includes the selected set of references.
    public let referenceName: String?
    public let direction: TrackingDirection?
    public let showsRemoteBranches: Bool

    public init(
        referenceName: String? = nil, showsRemoteBranches: Bool = true, direction: TrackingDirection? = nil
    ) {
        self.direction = direction
        self.referenceName = referenceName
        self.showsRemoteBranches = showsRemoteBranches
    }
}

/// A local Git ref resolved to the commit its graph row should decorate.
public struct RepositoryReference: Identifiable, Sendable {
    public let name: String
    public let targetCommit: String
    public let upstream: String?
    public let kind: RepositoryReferenceKind

    package var shortName: String {
        guard kind.contains(name) else { return name }
        return String(decoding: name.utf8.dropFirst(kind.prefix.utf8.count), as: UTF8.self)
    }

    public var id: Data { Data(name.utf8) }

    package func matches(_ other: String?) -> Bool {
        other.map { name.utf8.elementsEqual($0.utf8) } ?? false
    }

    public init(name: String, targetCommit: String, kind: RepositoryReferenceKind, upstream: String? = nil) {
        self.upstream = upstream
        self.name = name
        self.targetCommit = targetCommit
        self.kind = kind
    }
}

public enum TrackingDirection: String, Sendable {
    case incoming
    case outgoing
}

public struct RepositoryTracking: Sendable {
    public let name: String
    public let ahead: Int
    public let behind: Int
    public init(name: String, ahead: Int, behind: Int) {
        self.name = name
        self.ahead = ahead
        self.behind = behind
    }
}
