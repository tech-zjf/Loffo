import Foundation

public struct WorkingTreeFileDigest: Sendable, Equatable {
    public let sha256Hex: String
    public let byteCount: Int

    public init(sha256Hex: String, byteCount: Int) {
        self.sha256Hex = sha256Hex
        self.byteCount = max(0, byteCount)
    }
}

package enum CheckpointCapturedEntry: Sendable {
    case deleted
    case text(SnapshotText, digest: WorkingTreeFileDigest)
    case image(ImageAssetObservation)
    case opaque(
        digest: WorkingTreeFileDigest,
        hasModeChange: Bool,
        hasUnsupportedGitType: Bool)

    package var estimatedRetainedBytes: Int {
        switch self {
        case .deleted:
            return 32
        case .text(let snapshot, _):
            return snapshot.text.utf8.count
                + (snapshot.lineStarts?.count ?? 0) * MemoryLayout<Int>.stride + 64
        case .image(let obs):
            return obs.preview.thumbnailData.count + 96
        case .opaque:
            return 96
        }
    }
}

/// Immutable, strictly in-memory snapshot of a working tree's dirty paths anchored to a
/// specific Git `HEAD` revision. Untouched paths at pin time implicitly reference `headRevision`,
/// achieving exact full-repository incremental diffs between AI agent turns in O(|dirty|) memory.
public final class WorkingTreeCheckpoint: Sendable {
    public static let maximumCheckpointBytes = 16 * 1_024 * 1_024

    public let id: UUID
    public let pinnedAt: Date
    public let headRevision: String
    public let capturedFileCount: Int
    public let retainedByteCount: Int
    package let entriesByPath: [Data: CheckpointCapturedEntry]
    package let capturedPaths: [String]
    private let storageLease: (any RetainedStorageLease)?

    package init(
        id: UUID = UUID(),
        pinnedAt: Date = Date(),
        headRevision: String,
        entriesByPath: [Data: CheckpointCapturedEntry],
        capturedPaths: [String],
        retainedByteCount: Int,
        storageLease: (any RetainedStorageLease)?
    ) {
        self.id = id
        self.pinnedAt = pinnedAt
        self.headRevision = headRevision
        self.entriesByPath = entriesByPath
        self.capturedPaths = capturedPaths
        self.capturedFileCount = entriesByPath.count
        self.retainedByteCount = max(0, retainedByteCount)
        self.storageLease = storageLease
    }

    public var revisionToken: String {
        "checkpoint:\(id.uuidString)"
    }

    public var timeLabel: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: pinnedAt)
    }
}

/// Capability protocol for read-only working-tree checkpoint capture and incremental projection.
public protocol WorkspaceCheckpointReading: WorkspaceImageComparing {
    func fileDigestIfPresent(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> WorkingTreeFileDigest?

    func blobDigestAtRevision(
        in root: URL, path: String, revision: String
    ) async throws -> WorkingTreeFileDigest?

    func baselineAtRevision(
        in root: URL, path: String, revision: String, workingText: String
    ) async throws -> ComparisonInput

    func changedPathsBetweenRevisions(
        in root: URL, from baseRevision: String, to targetRevision: String
    ) async throws -> [ProjectFile]
}
