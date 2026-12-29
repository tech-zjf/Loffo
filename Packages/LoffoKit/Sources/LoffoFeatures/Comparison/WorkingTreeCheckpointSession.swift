import Combine
import Foundation
import LoffoDomain
import LoffoProcessing

/// Coordinates one window's ephemeral, read-only working-tree checkpoint and projects
/// incremental changes since that checkpoint without writing a single byte to disk or `.git`.
@MainActor public final class WorkingTreeCheckpointSession: ObservableObject {
    @Published public private(set) var checkpoint: WorkingTreeCheckpoint?
    @Published public private(set) var isComparingCheckpoint = false
    @Published public private(set) var isCapturing = false
    @Published public private(set) var captureError: String?

    private let reader: any WorkspaceCheckpointReading
    private let documentReader: any WorkspaceDocumentReading
    private let retainedBytes: RetainedByteLedger
    private var captureTask: Task<Void, Never>?
    private var captureEpoch = UUID()

    init(
        workspace: any WorkspaceReading,
        retainedBytes: RetainedByteLedger
    ) {
        self.reader = workspace
        self.documentReader = workspace
        self.retainedBytes = retainedBytes
    }

    public var isAvailable: Bool { true }

    public var activeCheckpoint: WorkingTreeCheckpoint? {
        isComparingCheckpoint ? checkpoint : nil
    }

    public var scopeDisplayLabel: String? {
        guard let active = activeCheckpoint else { return nil }
        return L10n.format("Checkpoint (%@) → Working Tree", active.timeLabel)
    }

    public func clear() {
        captureTask?.cancel()
        captureTask = nil
        captureEpoch = UUID()
        isCapturing = false
        captureError = nil
        isComparingCheckpoint = false
        checkpoint = nil
    }

    public func setComparingCheckpoint(_ enabled: Bool) {
        guard checkpoint != nil || !enabled else { return }
        if isComparingCheckpoint != enabled {
            isComparingCheckpoint = enabled
        }
    }

    /// Captures an immutable snapshot of all dirty working-tree files anchored at `headRevision`.
    public func pin(
        in opened: OpenedWorkspaceRoot,
        gitChanges: FileListing,
        validateCurrent: @escaping @MainActor () -> Bool,
        onActivated: @escaping @MainActor () -> Void
    ) {
        guard let headRevision = gitChanges.revision else {
            captureError = L10n.text("Checkpoint capture requires an active Git repository.")
            return
        }
        let reader = self.reader
        captureTask?.cancel()
        let token = UUID()
        captureEpoch = token
        isCapturing = true
        captureError = nil
        let documentReader = self.documentReader
        let retainedBytes = self.retainedBytes

        captureTask = Task { [weak self] in
            do {
                let built = try await Self.buildCheckpoint(
                    in: opened,
                    headRevision: headRevision,
                    dirtyFiles: gitChanges.files,
                    reader: reader,
                    documentReader: documentReader,
                    retainedBytes: retainedBytes)
                guard let self, !Task.isCancelled, self.captureEpoch == token, validateCurrent() else {
                    return
                }
                self.checkpoint = built
                self.isComparingCheckpoint = true
                self.isCapturing = false
                self.captureError = nil
                onActivated()
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.captureEpoch == token, validateCurrent() else {
                    return
                }
                self.isCapturing = false
                self.captureError = error.localizedDescription
            }
        }
    }

    /// Projects a fresh Git changes listing against `checkpoint` so only edits made *after*
    /// pinning appear in the `Checkpoint → Working Tree` file list.
    func projectIncrementalChanges(
        from gitChanges: FileListing,
        in opened: OpenedWorkspaceRoot
    ) async throws -> FileListing {
        guard let active = activeCheckpoint else { return gitChanges }
        var gitByPath: [Data: ProjectFile] = [:]
        var orderedCandidates: [String] = []
        var seen = Set<Data>()

        for file in gitChanges.files {
            let key = Data(file.path.utf8)
            gitByPath[key] = file
            if seen.insert(key).inserted {
                orderedCandidates.append(file.path)
            }
        }
        for path in active.capturedPaths {
            let key = Data(path.utf8)
            if seen.insert(key).inserted {
                orderedCandidates.append(path)
            }
        }
        var committedKindsByPath: [Data: FileChangeKind] = [:]
        if let currentHead = gitChanges.revision, currentHead != active.headRevision {
            let committedBetween = try await reader.changedPathsBetweenRevisions(
                in: opened.url, from: active.headRevision, to: currentHead)
            for item in committedBetween {
                let key = Data(item.path.utf8)
                committedKindsByPath[key] = item.changeKind
                if seen.insert(key).inserted {
                    orderedCandidates.append(item.path)
                }
            }
        }

        var incremental: [ProjectFile] = []
        for (idx, path) in orderedCandidates.enumerated() {
            if idx.isMultiple(of: 32) { try Task.checkCancellation() }
            let key = Data(path.utf8)
            let currentGitEntry = gitByPath[key]

            if let captured = active.entriesByPath[key] {
                if let currentGitEntry, currentGitEntry.changeKind == .conflicted {
                    incremental.append(currentGitEntry)
                    continue
                }
                let currentDigest = try await reader.fileDigestIfPresent(
                    in: opened.url, path: path, expectedRootIdentity: opened.identity)
                switch (captured, currentDigest) {
                case (.deleted, nil):
                    // Still deleted since checkpoint — zero incremental change.
                    continue
                case (.deleted, .some):
                    incremental.append(
                        ProjectFile(
                            path: path, changeKind: .added,
                            hasModeChange: currentGitEntry?.hasModeChange ?? false,
                            hasUnsupportedGitType: currentGitEntry?.hasUnsupportedGitType ?? false))
                case (_, nil):
                    incremental.append(ProjectFile(path: path, changeKind: .deleted))
                case (.text(_, let pinDigest), .some(let nowDigest)):
                    if pinDigest == nowDigest,
                        currentGitEntry?.hasModeChange != true,
                        currentGitEntry?.hasUnsupportedGitType != true
                    {
                        continue
                    }
                    incremental.append(
                        ProjectFile(
                            path: path, changeKind: .modified,
                            hasModeChange: currentGitEntry?.hasModeChange ?? false,
                            hasUnsupportedGitType: currentGitEntry?.hasUnsupportedGitType ?? false))
                case (.image(let pinObs), .some(let nowDigest)):
                    if pinObs.byteCount == nowDigest.byteCount,
                        pinObs.sha256Hex == nowDigest.sha256Hex,
                        currentGitEntry?.hasModeChange != true
                    {
                        continue
                    }
                    incremental.append(
                        ProjectFile(
                            path: path, changeKind: .modified,
                            hasModeChange: currentGitEntry?.hasModeChange ?? false,
                            hasUnsupportedGitType: currentGitEntry?.hasUnsupportedGitType ?? false))
                case (.opaque(let pinDigest, let pinMode, let pinUnsupported), .some(let nowDigest)):
                    let nowMode = currentGitEntry?.hasModeChange ?? false
                    let nowUnsupported = currentGitEntry?.hasUnsupportedGitType ?? false
                    if pinDigest == nowDigest, pinMode == nowMode, pinUnsupported == nowUnsupported {
                        continue
                    }
                    incremental.append(
                        ProjectFile(
                            path: path, changeKind: .modified,
                            hasModeChange: nowMode,
                            hasUnsupportedGitType: nowUnsupported))
                }
            } else if gitChanges.revision == active.headRevision {
                // Clean at pin time (`== headRevision`), and `HEAD` hasn't moved: any current Git
                // change against `HEAD` is guaranteed to be a post-pin change.
                if let currentGitEntry {
                    incremental.append(currentGitEntry)
                }
            } else {
                // `HEAD` moved since pin time (e.g. a commit occurred). Compare disk digest directly
                // against the raw Git blob digest at `headRevision` so binary, image, CRLF, and
                // 0-byte empty files are classified with exact byte fidelity.
                let currentDigest = try await reader.fileDigestIfPresent(
                    in: opened.url, path: path, expectedRootIdentity: opened.identity)
                do {
                    let baseDigest = try await reader.blobDigestAtRevision(
                        in: opened.url, path: path, revision: active.headRevision)
                    switch (baseDigest, currentDigest) {
                    case (nil, nil):
                        continue
                    case (nil, .some):
                        incremental.append(ProjectFile(path: path, changeKind: .added))
                    case (.some, nil):
                        incremental.append(ProjectFile(path: path, changeKind: .deleted))
                    case (.some(let old), .some(let now)):
                        if old == now,
                            currentGitEntry?.hasModeChange != true,
                            currentGitEntry?.hasUnsupportedGitType != true
                        {
                            continue
                        }
                        incremental.append(
                            ProjectFile(
                                path: path, changeKind: .modified,
                                hasModeChange: currentGitEntry?.hasModeChange ?? false,
                                hasUnsupportedGitType: currentGitEntry?.hasUnsupportedGitType ?? false))
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch WorkspaceFailure.workspaceRootChanged {
                    throw WorkspaceFailure.workspaceRootChanged
                } catch {
                    if currentDigest == nil {
                        incremental.append(ProjectFile(path: path, changeKind: .deleted))
                    } else {
                        let inferredKind =
                            committedKindsByPath[key] ?? currentGitEntry?.changeKind ?? .modified
                        incremental.append(ProjectFile(path: path, changeKind: inferredKind))
                    }
                }
            }
        }

        incremental.sort { $0.path < $1.path }
        return FileListing(
            files: incremental,
            isLimited: gitChanges.isLimited,
            usesGitIgnore: gitChanges.usesGitIgnore,
            revision: active.revisionToken,
            issue: gitChanges.issue)
    }

    func baseline(
        for path: String, workingText: String, in root: URL
    ) async throws -> ComparisonInput {
        guard let active = activeCheckpoint else {
            throw WorkspaceFailure.unavailable("No active working-tree checkpoint.")
        }
        guard !workingText.utf8.contains(13) else {
            throw WorkspaceFailure.unsupportedComparison(
                "CRLF/CR comparison is not yet validated. Use Files to read this document.")
        }
        let label = L10n.format("Checkpoint (%@)", active.timeLabel)
        let key = Data(path.utf8)
        if let entry = active.entriesByPath[key] {
            switch entry {
            case .deleted:
                return ComparisonInput(
                    before: "", after: workingText, label: label, revision: active.revisionToken)
            case .text(let snapshot, _):
                try snapshot.validateComparisonLineEndings()
                return ComparisonInput(
                    baseline: snapshot, after: workingText, label: label,
                    revision: active.revisionToken)
            case .image, .opaque:
                throw WorkspaceFailure.binary
            }
        }
        let base = try await reader.baselineAtRevision(
            in: root, path: path, revision: active.headRevision, workingText: workingText)
        return ComparisonInput(
            baseline: base.baseline, after: workingText, label: label,
            revision: active.revisionToken)
    }

    func baselineImage(
        for path: String, in root: URL
    ) async throws -> (observation: ImageAssetObservation?, label: String, revision: String) {
        guard let active = activeCheckpoint else {
            throw WorkspaceFailure.unavailable("No active working-tree checkpoint.")
        }
        let label = L10n.format("Checkpoint (%@)", active.timeLabel)
        let key = Data(path.utf8)
        if let entry = active.entriesByPath[key] {
            switch entry {
            case .deleted:
                return (nil, label, active.revisionToken)
            case .image(let obs):
                return (obs, label, active.revisionToken)
            case .text, .opaque:
                throw ImagePreviewFailure.unsupportedFormat
            }
        }
        let resolved = try await reader.baselineImageObservation(
            in: root, path: path, revision: active.headRevision)
        return (resolved.observation, label, active.revisionToken)
    }

    nonisolated private static func buildCheckpoint(
        in opened: OpenedWorkspaceRoot,
        headRevision: String,
        dirtyFiles: [ProjectFile],
        reader: any WorkspaceCheckpointReading,
        documentReader: any WorkspaceDocumentReading,
        retainedBytes: RetainedByteLedger
    ) async throws -> WorkingTreeCheckpoint {
        var entries: [Data: CheckpointCapturedEntry] = [:]
        var capturedPaths: [String] = []
        var totalEstimatedBytes = 0

        func recordEntry(_ entry: CheckpointCapturedEntry, forKey key: Data) throws {
            totalEstimatedBytes += entry.estimatedRetainedBytes
            guard totalEstimatedBytes <= WorkingTreeCheckpoint.maximumCheckpointBytes else {
                throw WorkspaceFailure.unavailable(
                    "The working-tree checkpoint exceeds the 16 MB memory budget.")
            }
            entries[key] = entry
        }

        for (idx, file) in dirtyFiles.enumerated() {
            if idx.isMultiple(of: 16) { try Task.checkCancellation() }
            let key = Data(file.path.utf8)
            guard entries[key] == nil else { continue }
            capturedPaths.append(file.path)

            if file.changeKind == .deleted {
                try recordEntry(.deleted, forKey: key)
                continue
            }

            if file.hasUnsupportedGitType || file.hasModeChange || file.changeKind == .conflicted {
                if let digest = try await reader.fileDigestIfPresent(
                    in: opened.url, path: file.path, expectedRootIdentity: opened.identity)
                {
                    let entry = CheckpointCapturedEntry.opaque(
                        digest: digest,
                        hasModeChange: file.hasModeChange,
                        hasUnsupportedGitType: file.hasUnsupportedGitType)
                    try recordEntry(entry, forKey: key)
                } else {
                    try recordEntry(.deleted, forKey: key)
                }
                continue
            }

            if PreviewMediaKind.classify(path: file.path) == .image {
                do {
                    if let obs = try await reader.workingImageObservation(
                        in: opened.url, path: file.path, allowMissing: true,
                        expectedRootIdentity: opened.identity)
                    {
                        try recordEntry(.image(obs), forKey: key)
                        continue
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch WorkspaceFailure.workspaceRootChanged {
                    throw WorkspaceFailure.workspaceRootChanged
                } catch let failure as WorkspaceFailure {
                    if case .unavailable(let message) = failure,
                        message == "The working-tree checkpoint exceeds the 16 MB memory budget."
                    {
                        throw failure
                    }
                    // Fall through to digest-only opaque tracking for oversized or undecodable images.
                } catch {
                    // Fall through to digest-only opaque tracking for undecodable images.
                }
            }

            guard
                let digest = try await reader.fileDigestIfPresent(
                    in: opened.url, path: file.path, expectedRootIdentity: opened.identity)
            else {
                try recordEntry(.deleted, forKey: key)
                continue
            }

            if digest.byteCount <= TextLimits.bytes,
                PreviewMediaKind.classify(path: file.path) == nil
            {
                do {
                    let textSnap = try await documentReader.read(
                        in: opened.url, path: file.path, allowMissing: false,
                        expectedRootIdentity: opened.identity)
                    if !textSnap.content.containsCarriageReturn {
                        let detachedContent = SnapshotText(
                            textSnap.text,
                            lineStarts: textSnap.content.lineStarts,
                            containsCarriageReturn: false,
                            validatedLineCount: textSnap.content.validatedLineCount,
                            validatedUTF16Length: textSnap.content.validatedUTF16Length)
                        try recordEntry(.text(detachedContent, digest: digest), forKey: key)
                        continue
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch WorkspaceFailure.workspaceRootChanged {
                    throw WorkspaceFailure.workspaceRootChanged
                } catch let failure as WorkspaceFailure {
                    if case .unavailable(let message) = failure,
                        message == "The working-tree checkpoint exceeds the 16 MB memory budget."
                    {
                        throw failure
                    }
                    // Binary, non-UTF8, or line-limit files stay tracked as digest-only opaque entries.
                } catch {
                    // Unreadable transient file falls back to digest-only opaque entry.
                }
            }
            let entry = CheckpointCapturedEntry.opaque(
                digest: digest,
                hasModeChange: file.hasModeChange,
                hasUnsupportedGitType: file.hasUnsupportedGitType)
            try recordEntry(entry, forKey: key)
        }

        let lease = try await retainedBytes.retain(
            bytes: totalEstimatedBytes, category: .checkpoint)
        return WorkingTreeCheckpoint(
            headRevision: headRevision,
            entriesByPath: entries,
            capturedPaths: capturedPaths,
            retainedByteCount: totalEstimatedBytes,
            storageLease: lease)
    }
}
