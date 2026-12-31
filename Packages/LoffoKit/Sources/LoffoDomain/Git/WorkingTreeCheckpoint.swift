import Foundation

public struct WorkingTreeFileDigest: Sendable, Equatable {
    public let sha256Hex: String
    public let byteCount: Int

    public init(sha256Hex: String, byteCount: Int) {
        self.sha256Hex = sha256Hex
        self.byteCount = max(0, byteCount)
    }
}

/// Identifies a read-only merge-base anchor between `HEAD` and a trunk or upstream reference
/// so an entire feature branch (committed + uncommitted edits) can be reviewed as one net diff.
public struct BranchBaseTarget: Sendable, Equatable {
    public let referenceName: String
    public let mergeBaseRevision: String
    public let headRevision: String

    public init(referenceName: String, mergeBaseRevision: String, headRevision: String) {
        self.referenceName = referenceName
        self.mergeBaseRevision = mergeBaseRevision
        self.headRevision = headRevision
    }

    public var shortMergeBase: String {
        String(mergeBaseRevision.prefix(7))
    }

    public var revisionToken: String {
        "branch-base:\(referenceName):\(mergeBaseRevision)"
    }
}

package enum CheckpointCapturedEntry: Sendable {
    case deleted
    case text(
        SnapshotText,
        digest: WorkingTreeFileDigest,
        payloadLease: (any RetainedStorageLease)?)
    case image(
        ImageAssetObservation,
        payloadLease: (any RetainedStorageLease)?)
    case opaque(
        digest: WorkingTreeFileDigest,
        hasModeChange: Bool,
        hasUnsupportedGitType: Bool)

    package static func textPayloadBytes(_ snapshot: SnapshotText) -> Int {
        snapshot.text.utf8.count
            + (snapshot.lineStarts?.count ?? 0) * MemoryLayout<Int>.stride + 64
    }

    package static func imagePayloadBytes(_ obs: ImageAssetObservation) -> Int {
        obs.preview.thumbnailData.count + 96
    }

    package var metadataBytes: Int {
        switch self {
        case .deleted: 32
        case .text, .image: 0
        case .opaque: 96
        }
    }

    package var estimatedRetainedBytes: Int {
        switch self {
        case .deleted:
            return 32
        case .text(let snapshot, _, _):
            return Self.textPayloadBytes(snapshot)
        case .image(let obs, _):
            return Self.imagePayloadBytes(obs)
        case .opaque:
            return 96
        }
    }
}

/// Immutable, strictly in-memory snapshot of a working tree's dirty paths anchored to a
/// specific Git `HEAD` revision. Untouched paths at pin time implicitly reference `headRevision`,
/// achieving exact full-repository incremental diffs between AI agent turns in O(|dirty|) memory.
/// Identical text/image entries across consecutive rounds share ARC-backed payload leases.
public final class WorkingTreeCheckpoint: Sendable, Identifiable {
    public static let maximumCheckpointBytes = 16 * 1_024 * 1_024

    public let id: UUID
    public let roundNumber: Int
    public let pinnedAt: Date
    public let headRevision: String
    public let capturedFileCount: Int
    public let retainedByteCount: Int
    package let entriesByPath: [Data: CheckpointCapturedEntry]
    package let capturedPaths: [String]
    private let metadataLease: (any RetainedStorageLease)?

    package init(
        id: UUID = UUID(),
        roundNumber: Int = 1,
        pinnedAt: Date = Date(),
        headRevision: String,
        entriesByPath: [Data: CheckpointCapturedEntry],
        capturedPaths: [String],
        retainedByteCount: Int,
        storageLease: (any RetainedStorageLease)?
    ) {
        self.id = id
        self.roundNumber = max(1, roundNumber)
        self.pinnedAt = pinnedAt
        self.headRevision = headRevision
        self.entriesByPath = entriesByPath
        self.capturedPaths = capturedPaths
        self.capturedFileCount = entriesByPath.count
        self.retainedByteCount = max(0, retainedByteCount)
        self.metadataLease = storageLease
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

    public var shortTimeLabel: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: pinnedAt)
    }

    package func hasIdenticalState(to other: WorkingTreeCheckpoint) -> Bool {
        guard headRevision == other.headRevision,
            entriesByPath.count == other.entriesByPath.count
        else { return false }
        for (key, lhs) in entriesByPath {
            guard let rhs = other.entriesByPath[key] else { return false }
            switch (lhs, rhs) {
            case (.deleted, .deleted):
                continue
            case (.text(_, let d1, _), .text(_, let d2, _)) where d1 == d2:
                continue
            case (.image(let i1, _), .image(let i2, _))
            where i1.byteCount == i2.byteCount && i1.sha256Hex == i2.sha256Hex:
                continue
            case (.opaque(let d1, let m1, let u1), .opaque(let d2, let m2, let u2))
            where d1 == d2 && m1 == m2 && u1 == u2:
                continue
            default:
                return false
            }
        }
        return true
    }
}

/// Capability protocol for read-only working-tree checkpoint capture, branch merge-base
/// discovery, and incremental projection.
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

    func resolveBranchBase(in root: URL) async throws -> BranchBaseTarget?
}
