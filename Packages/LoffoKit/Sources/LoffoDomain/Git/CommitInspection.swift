import Foundation

public struct CommitFileChange: Identifiable, Sendable {
    public let path: String
    public let added: Int?
    public let removed: Int?
    public var id: Data { Data(path.utf8) }
    public init(path: String, added: Int?, removed: Int?) {
        self.path = path
        self.added = added
        self.removed = removed
    }
}

public struct CommitInspection: Sendable {
    public let author: String
    public let committer: String
    public let message: String
    public let files: [CommitFileChange]
    public init(author: String, committer: String, message: String, files: [CommitFileChange]) {
        self.author = author
        self.committer = committer
        self.message = message
        self.files = files
    }
}

public protocol CommitInspecting: Sendable {
    func inspectCommit(in root: URL, commit: FileCommit, parent: String?) async throws -> CommitInspection
    /// A directed comparison between two explicit local commit IDs, independent of ancestry.
    func compareCommits(in root: URL, from base: String, to target: String) async throws -> CommitInspection
    func commitPatch(in root: URL, commit: FileCommit, parent: String?, path: String) async throws -> String
}
