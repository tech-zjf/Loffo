import Combine
import Foundation
import LoffoDomain
import LoffoProcessing

/// Coordinates one window's ephemeral, read-only working-tree checkpoint stack and optional
/// branch merge-base scope (`Branch Base → Working Tree`), projecting net changes without
/// writing a single byte to disk or `.git`.
@MainActor public final class WorkingTreeCheckpointSession: ObservableObject {
    public static let maximumRetainedCheckpoints = 5

    private struct ReusablePayloads: Sendable {
        var textByPathAndSHA: [Data: [String: CheckpointCapturedEntry]] = [:]
        var imageByPathAndSHA: [Data: [String: CheckpointCapturedEntry]] = [:]
    }

    @Published public private(set) var checkpoints: [WorkingTreeCheckpoint] = []
    @Published public private(set) var selectedCheckpointID: UUID?
    @Published public private(set) var isComparingCheckpoint = false
    @Published public private(set) var availableBranchBase: BranchBaseTarget?
    @Published public private(set) var isComparingBranchBase = false
    @Published public private(set) var isCapturing = false
    @Published public private(set) var captureError: String?

    private let reader: any WorkspaceCheckpointReading
    private let documentReader: any WorkspaceDocumentReading
    private let retainedBytes: RetainedByteLedger
    private var captureTask: Task<Void, Never>?
    private var captureEpoch = UUID()
    private var nextRoundNumber = 1

    init(
        workspace: any WorkspaceReading,
        retainedBytes: RetainedByteLedger
    ) {
        self.reader = workspace
        self.documentReader = workspace
        self.retainedBytes = retainedBytes
    }

    public var isAvailable: Bool { true }

    public var checkpoint: WorkingTreeCheckpoint? {
        if let selectedCheckpointID,
            let matched = checkpoints.first(where: { $0.id == selectedCheckpointID })
        {
            return matched
        }
        return checkpoints.last
    }

    public var activeCheckpoint: WorkingTreeCheckpoint? {
        isComparingCheckpoint ? checkpoint : nil
    }

    public var activeBranchBase: BranchBaseTarget? {
        (!isComparingCheckpoint && isComparingBranchBase) ? availableBranchBase : nil
    }

    public var hasActiveCustomBaseline: Bool {
        activeCheckpoint != nil || activeBranchBase != nil
    }

    public var activeRevisionToken: String? {
        activeCheckpoint?.revisionToken ?? activeBranchBase?.revisionToken
    }

    public var scopeDisplayLabel: String? {
        if let active = activeCheckpoint {
            if checkpoints.count > 1 {
                return L10n.format(
                    "Checkpoint #%ld (%@) → Working Tree", active.roundNumber, active.timeLabel)
            }
            return L10n.format("Checkpoint (%@) → Working Tree", active.timeLabel)
        }
        if let base = activeBranchBase {
            return L10n.format("Branch Base (%@) → Working Tree", base.referenceName)
        }
        return nil
    }

    /// Concise scope label tailored for the 256 pt sidebar header so neither branch names nor
    /// checkpoint round identifiers truncate into unreadable middle ellipses.
    public var compactSidebarScopeTitle: String? {
        if let active = activeCheckpoint {
            if checkpoints.count > 1 {
                return L10n.format(
                    "Since #%ld (%@)", active.roundNumber, active.shortTimeLabel)
            }
            return L10n.format("Since Pin (%@)", active.shortTimeLabel)
        }
        if let base = activeBranchBase {
            return L10n.format("vs %@", base.referenceName)
        }
        return nil
    }

    public var beforeColumnTitle: String? {
        if let active = activeCheckpoint {
            if checkpoints.count > 1 {
                return L10n.format(
                    "Before · Checkpoint #%ld (%@)", active.roundNumber, active.timeLabel)
            }
            return L10n.format("Before · Checkpoint (%@)", active.timeLabel)
        }
        if let base = activeBranchBase {
            return L10n.format(
                "Before · %@ (%@)", base.referenceName, base.shortMergeBase)
        }
        return nil
    }

    public func resetForWorkspaceChange() {
        clear()
        availableBranchBase = nil
        isComparingBranchBase = false
        nextRoundNumber = 1
    }

    public func clear() {
        captureTask?.cancel()
        captureTask = nil
        captureEpoch = UUID()
        isCapturing = false
        captureError = nil
        isComparingCheckpoint = false
        selectedCheckpointID = nil
        checkpoints.removeAll()
        nextRoundNumber = 1
    }

    public func setComparingCheckpoint(_ enabled: Bool) {
        guard checkpoint != nil || !enabled else { return }
        if enabled && isComparingBranchBase {
            isComparingBranchBase = false
        }
        if isComparingCheckpoint != enabled {
            isComparingCheckpoint = enabled
        }
    }

    @discardableResult
    public func selectCheckpoint(id: UUID) -> Bool {
        guard checkpoints.contains(where: { $0.id == id }) else { return false }
        selectedCheckpointID = id
        isComparingBranchBase = false
        isComparingCheckpoint = true
        return true
    }

    @discardableResult
    public func removeCheckpoint(id: UUID) -> Bool {
        guard let idx = checkpoints.firstIndex(where: { $0.id == id }) else { return false }
        let wasActive = isComparingCheckpoint && selectedCheckpointID == id
        checkpoints.remove(at: idx)
        if checkpoints.isEmpty {
            selectedCheckpointID = nil
            isComparingCheckpoint = false
            nextRoundNumber = 1
        } else if selectedCheckpointID == id {
            selectedCheckpointID = checkpoints.last?.id
        }
        return wasActive || checkpoints.isEmpty
    }

    public func updateAvailableBranchBase(_ target: BranchBaseTarget?) {
        if availableBranchBase != target {
            availableBranchBase = target
        }
        if target == nil && isComparingBranchBase {
            isComparingBranchBase = false
        }
    }

    public func setComparingBranchBase(_ enabled: Bool) {
        guard availableBranchBase != nil || !enabled else { return }
        if enabled && isComparingCheckpoint {
            isComparingCheckpoint = false
        }
        if isComparingBranchBase != enabled {
            isComparingBranchBase = enabled
        }
    }

    /// Captures an immutable snapshot of all dirty working-tree files anchored at `headRevision`,
    /// sharing identical text/image payload leases with earlier checkpoints in the stack.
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
        let assignedRound = nextRoundNumber
        let reusable = makeReusablePayloads()

        captureTask = Task { [weak self] in
            do {
                let built = try await Self.buildCheckpoint(
                    roundNumber: assignedRound,
                    in: opened,
                    headRevision: headRevision,
                    dirtyFiles: gitChanges.files,
                    reusable: reusable,
                    reader: reader,
                    documentReader: documentReader,
                    retainedBytes: retainedBytes)
                guard let self, !Task.isCancelled, self.captureEpoch == token, validateCurrent() else {
                    return
                }
                self.captureTask = nil
                if let latest = self.checkpoints.last, latest.hasIdenticalState(to: built) {
                    self.selectedCheckpointID = latest.id
                    self.isComparingBranchBase = false
                    self.isComparingCheckpoint = true
                    self.isCapturing = false
                    self.captureError = nil
                    onActivated()
                    return
                }
                self.nextRoundNumber = max(self.nextRoundNumber, assignedRound + 1)
                if self.checkpoints.count >= Self.maximumRetainedCheckpoints {
                    self.checkpoints.removeFirst(
                        self.checkpoints.count - Self.maximumRetainedCheckpoints + 1)
                }
                self.checkpoints.append(built)
                self.selectedCheckpointID = built.id
                self.isComparingBranchBase = false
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
                self.captureTask = nil
                self.isCapturing = false
                self.captureError = error.localizedDescription
            }
        }
    }

    private func makeReusablePayloads() -> ReusablePayloads {
        var reusable = ReusablePayloads()
        for cp in checkpoints {
            for (pathKey, entry) in cp.entriesByPath {
                switch entry {
                case .text(_, let digest, _):
                    reusable.textByPathAndSHA[pathKey, default: [:]][digest.sha256Hex] = entry
                case .image(let obs, _):
                    reusable.imageByPathAndSHA[pathKey, default: [:]][obs.sha256Hex] = entry
                case .deleted, .opaque:
                    break
                }
            }
        }
        return reusable
    }

    /// Projects a fresh Git changes listing against the active checkpoint or branch merge-base
    /// so only net changes relative to that baseline appear in the `Changes` file list.
    func projectIncrementalChanges(
        from gitChanges: FileListing,
        in opened: OpenedWorkspaceRoot
    ) async throws -> FileListing {
        let anchorHeadRevision: String
        let revisionToken: String
        let entriesByPath: [Data: CheckpointCapturedEntry]
        let capturedPaths: [String]

        if let active = activeCheckpoint {
            anchorHeadRevision = active.headRevision
            revisionToken = active.revisionToken
            entriesByPath = active.entriesByPath
            capturedPaths = active.capturedPaths
        } else if let branchBase = activeBranchBase {
            anchorHeadRevision = branchBase.mergeBaseRevision
            revisionToken = branchBase.revisionToken
            entriesByPath = [:]
            capturedPaths = []
        } else {
            return gitChanges
        }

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
        for path in capturedPaths {
            let key = Data(path.utf8)
            if seen.insert(key).inserted {
                orderedCandidates.append(path)
            }
        }
        var committedFilesByPath: [Data: ProjectFile] = [:]
        if let currentHead = gitChanges.revision, currentHead != anchorHeadRevision {
            let committedBetween = try await reader.changedPathsBetweenRevisions(
                in: opened.url, from: anchorHeadRevision, to: currentHead)
            for item in committedBetween {
                let key = Data(item.path.utf8)
                committedFilesByPath[key] = item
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

            if let captured = entriesByPath[key] {
                if let currentGitEntry, currentGitEntry.changeKind == .conflicted {
                    incremental.append(currentGitEntry)
                    continue
                }
                let currentDigest = try await reader.fileDigestIfPresent(
                    in: opened.url, path: path, expectedRootIdentity: opened.identity)
                switch (captured, currentDigest) {
                case (.deleted, nil):
                    continue
                case (.deleted, .some):
                    incremental.append(
                        ProjectFile(
                            path: path, changeKind: .added,
                            hasModeChange: currentGitEntry?.hasModeChange ?? false,
                            hasUnsupportedGitType: currentGitEntry?.hasUnsupportedGitType ?? false))
                case (_, nil):
                    incremental.append(ProjectFile(path: path, changeKind: .deleted))
                case (.text(_, let pinDigest, _), .some(let nowDigest)):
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
                case (.image(let pinObs, _), .some(let nowDigest)):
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
            } else if gitChanges.revision == anchorHeadRevision {
                if let currentGitEntry {
                    incremental.append(currentGitEntry)
                }
            } else if currentGitEntry == nil, let committedOnly = committedFilesByPath[key] {
                // Clean in `HEAD → Working Tree`: disk state matches `currentHead` identically,
                // so the single `diff-tree` record from `anchorHeadRevision → currentHead` is exact.
                incremental.append(committedOnly)
            } else {
                // Dirty in `HEAD → Working Tree` while `HEAD` also moved since `anchorHeadRevision`:
                // compare disk digest directly against raw Git blob digest at `anchorHeadRevision`
                // so reverted edits cancel out with exact byte fidelity.
                if let currentGitEntry, currentGitEntry.changeKind == .conflicted {
                    incremental.append(currentGitEntry)
                    continue
                }
                let currentDigest = try await reader.fileDigestIfPresent(
                    in: opened.url, path: path, expectedRootIdentity: opened.identity)
                do {
                    let baseDigest = try await reader.blobDigestAtRevision(
                        in: opened.url, path: path, revision: anchorHeadRevision)
                    switch (baseDigest, currentDigest) {
                    case (nil, nil):
                        continue
                    case (nil, .some):
                        incremental.append(
                            ProjectFile(
                                path: path, changeKind: .added,
                                hasModeChange: currentGitEntry?.hasModeChange ?? false,
                                hasUnsupportedGitType: currentGitEntry?.hasUnsupportedGitType
                                    ?? false))
                    case (.some, nil):
                        incremental.append(ProjectFile(path: path, changeKind: .deleted))
                    case (.some(let old), .some(let now)):
                        let committedMeta = committedFilesByPath[key]
                        let modeChanged =
                            (currentGitEntry?.hasModeChange == true)
                            || (committedMeta?.hasModeChange == true)
                        let unsupported =
                            (currentGitEntry?.hasUnsupportedGitType == true)
                            || (committedMeta?.hasUnsupportedGitType == true)
                        if old == now, !modeChanged, !unsupported {
                            continue
                        }
                        incremental.append(
                            ProjectFile(
                                path: path, changeKind: .modified,
                                hasModeChange: modeChanged,
                                hasUnsupportedGitType: unsupported))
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
                            committedFilesByPath[key]?.changeKind
                            ?? currentGitEntry?.changeKind
                            ?? .modified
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
            revision: revisionToken,
            issue: gitChanges.issue)
    }

    func baseline(
        for path: String, workingText: String, in root: URL
    ) async throws -> ComparisonInput {
        guard !workingText.utf8.contains(13) else {
            throw WorkspaceFailure.unsupportedComparison(
                "CRLF/CR comparison is not yet validated. Use Files to read this document.")
        }
        if let active = activeCheckpoint {
            let label =
                checkpoints.count > 1
                ? L10n.format("Checkpoint #%ld (%@)", active.roundNumber, active.timeLabel)
                : L10n.format("Checkpoint (%@)", active.timeLabel)
            let key = Data(path.utf8)
            if let entry = active.entriesByPath[key] {
                switch entry {
                case .deleted:
                    return ComparisonInput(
                        before: "", after: workingText, label: label,
                        revision: active.revisionToken)
                case .text(let snapshot, _, _):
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

        if let branchBase = activeBranchBase {
            let label = "\(branchBase.referenceName) (\(branchBase.shortMergeBase))"
            let base = try await reader.baselineAtRevision(
                in: root, path: path, revision: branchBase.mergeBaseRevision,
                workingText: workingText)
            return ComparisonInput(
                baseline: base.baseline, after: workingText, label: label,
                revision: branchBase.revisionToken)
        }

        throw WorkspaceFailure.unavailable("No active working-tree checkpoint.")
    }

    func baselineImage(
        for path: String, in root: URL
    ) async throws -> (observation: ImageAssetObservation?, label: String, revision: String) {
        if let active = activeCheckpoint {
            let label =
                checkpoints.count > 1
                ? L10n.format("Checkpoint #%ld (%@)", active.roundNumber, active.timeLabel)
                : L10n.format("Checkpoint (%@)", active.timeLabel)
            let key = Data(path.utf8)
            if let entry = active.entriesByPath[key] {
                switch entry {
                case .deleted:
                    return (nil, label, active.revisionToken)
                case .image(let obs, _):
                    return (obs, label, active.revisionToken)
                case .text, .opaque:
                    throw ImagePreviewFailure.unsupportedFormat
                }
            }
            let resolved = try await reader.baselineImageObservation(
                in: root, path: path, revision: active.headRevision)
            return (resolved.observation, label, active.revisionToken)
        }

        if let branchBase = activeBranchBase {
            let label = "\(branchBase.referenceName) (\(branchBase.shortMergeBase))"
            let resolved = try await reader.baselineImageObservation(
                in: root, path: path, revision: branchBase.mergeBaseRevision)
            return (resolved.observation, label, branchBase.revisionToken)
        }

        throw WorkspaceFailure.unavailable("No active working-tree checkpoint.")
    }

    nonisolated private static func buildCheckpoint(
        roundNumber: Int,
        in opened: OpenedWorkspaceRoot,
        headRevision: String,
        dirtyFiles: [ProjectFile],
        reusable: ReusablePayloads,
        reader: any WorkspaceCheckpointReading,
        documentReader: any WorkspaceDocumentReading,
        retainedBytes: RetainedByteLedger
    ) async throws -> WorkingTreeCheckpoint {
        var entries: [Data: CheckpointCapturedEntry] = [:]
        var capturedPaths: [String] = []
        var totalLogicalBytes = 0
        var metadataOnlyBytes = 0

        func recordEntry(_ entry: CheckpointCapturedEntry, forKey key: Data) throws {
            totalLogicalBytes += entry.estimatedRetainedBytes
            metadataOnlyBytes += entry.metadataBytes
            guard totalLogicalBytes <= WorkingTreeCheckpoint.maximumCheckpointBytes else {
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

            guard
                let digest = try await reader.fileDigestIfPresent(
                    in: opened.url, path: file.path, expectedRootIdentity: opened.identity)
            else {
                try recordEntry(.deleted, forKey: key)
                continue
            }

            if PreviewMediaKind.classify(path: file.path) == .image {
                if let existingImage = reusable.imageByPathAndSHA[key]?[digest.sha256Hex] {
                    try recordEntry(existingImage, forKey: key)
                    continue
                }
                do {
                    if let obs = try await reader.workingImageObservation(
                        in: opened.url, path: file.path, allowMissing: true,
                        expectedRootIdentity: opened.identity)
                    {
                        let payloadBytes = CheckpointCapturedEntry.imagePayloadBytes(obs)
                        guard
                            totalLogicalBytes + payloadBytes
                                <= WorkingTreeCheckpoint.maximumCheckpointBytes
                        else {
                            throw WorkspaceFailure.unavailable(
                                "The working-tree checkpoint exceeds the 16 MB memory budget.")
                        }
                        let lease = try await retainedBytes.retain(
                            bytes: payloadBytes, category: .checkpoint)
                        try recordEntry(.image(obs, payloadLease: lease), forKey: key)
                        continue
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch WorkspaceFailure.workspaceRootChanged {
                    throw WorkspaceFailure.workspaceRootChanged
                } catch let failure as WorkspaceFailure {
                    if case .unavailable(let message) = failure,
                        message == "The working-tree checkpoint exceeds the 16 MB memory budget."
                            || message.contains("retained text memory budget")
                    {
                        throw failure
                    }
                    // Fall through to digest-only opaque tracking for oversized or undecodable images.
                } catch {
                    // Fall through to digest-only opaque tracking for undecodable images.
                }
            }

            if digest.byteCount <= TextLimits.bytes,
                PreviewMediaKind.classify(path: file.path) == nil
            {
                if let existingText = reusable.textByPathAndSHA[key]?[digest.sha256Hex] {
                    try recordEntry(existingText, forKey: key)
                    continue
                }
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
                        let payloadBytes = CheckpointCapturedEntry.textPayloadBytes(detachedContent)
                        guard
                            totalLogicalBytes + payloadBytes
                                <= WorkingTreeCheckpoint.maximumCheckpointBytes
                        else {
                            throw WorkspaceFailure.unavailable(
                                "The working-tree checkpoint exceeds the 16 MB memory budget.")
                        }
                        let lease = try await retainedBytes.retain(
                            bytes: payloadBytes, category: .checkpoint)
                        try recordEntry(
                            .text(detachedContent, digest: digest, payloadLease: lease),
                            forKey: key)
                        continue
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch WorkspaceFailure.workspaceRootChanged {
                    throw WorkspaceFailure.workspaceRootChanged
                } catch let failure as WorkspaceFailure {
                    if case .unavailable(let message) = failure,
                        message == "The working-tree checkpoint exceeds the 16 MB memory budget."
                            || message.contains("retained text memory budget")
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

        let metadataLease =
            metadataOnlyBytes > 0
            ? try await retainedBytes.retain(bytes: metadataOnlyBytes, category: .checkpoint)
            : nil
        return WorkingTreeCheckpoint(
            roundNumber: roundNumber,
            headRevision: headRevision,
            entriesByPath: entries,
            capturedPaths: capturedPaths,
            retainedByteCount: totalLogicalBytes,
            storageLease: metadataLease)
    }
}
