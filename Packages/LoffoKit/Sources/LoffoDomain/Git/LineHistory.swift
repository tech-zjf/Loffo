import Foundation

/// A one-based line in the displayed working file. Only an uncommitted line returns nil.
package protocol LineHistoryReading: Sendable {
    func lineHistory(in root: URL, path: String, line: Int, content: SnapshotText) async throws -> FileCommit?
}
