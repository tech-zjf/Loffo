import Darwin
import Foundation
import LoffoDocument
import LoffoDomain
import LoffoProcessing
import os

extension LocalWorkspace: WorkspaceCheckpointReading {
    public func fileDigestIfPresent(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> WorkingTreeFileDigest? {
        try await io.run {
            try Self.streamedFileDigest(
                in: root, path: path, expectedRootIdentity: expectedRootIdentity)
        }
    }

    private nonisolated static func streamedFileDigest(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) throws -> WorkingTreeFileDigest? {
        do {
            let lease = try VerifiedFileReadLease.open(
                in: root, path: path, expectedRootIdentity: expectedRootIdentity)
            defer { lease.close() }
            let totalBytes = Int(min(lease.size, UInt64(Int.max)))
            var hasher = SHA256Hasher()
            var offset: UInt64 = 0
            let chunk = UInt64(VerifiedFileReadLease.maximumReadSize)
            while offset < lease.size {
                let length = Int(min(chunk, lease.size - offset))
                let slice = try lease.read(offset: offset, length: length)
                if slice.isEmpty { break }
                hasher.update(slice)
                offset += UInt64(slice.count)
            }
            let digest = hasher.finalizeHex()
            return WorkingTreeFileDigest(sha256Hex: digest, byteCount: totalBytes)
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSPOSIXErrorDomain,
                [Int(ENOENT), Int(ENOTDIR), Int(EISDIR)].contains(nsError.code)
            {
                return nil
            }
            throw error
        }
    }

    public func blobDigestAtRevision(
        in root: URL, path: String, revision: String
    ) async throws -> WorkingTreeFileDigest? {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        if revision.hasPrefix("unborn:") { return nil }
        guard let blobOID = try await resolveBlobOID(git: git, root: root, revision: revision, path: path)
        else {
            return nil
        }
        let data = try await git.rawBlobData(
            blobOID, at: root, maximumBytes: WorkingTreeCheckpoint.maximumCheckpointBytes)
        return WorkingTreeFileDigest(sha256Hex: Self.sha256Hex(of: data), byteCount: data.count)
    }

    public func baselineAtRevision(
        in root: URL, path: String, revision: String, workingText: String
    ) async throws -> ComparisonInput {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        try await validateComparison(in: root, path: path)
        guard !workingText.utf8.contains(13) else {
            throw WorkspaceFailure.unsupportedComparison(
                "CRLF/CR comparison is not yet validated. Use Files to read this document.")
        }
        if revision.hasPrefix("unborn:") {
            return ComparisonInput(before: "", after: workingText, label: "Initial", revision: revision)
        }
        let shortLabel = String(revision.prefix(7))
        guard let blobOID = try await resolveBlobOID(git: git, root: root, revision: revision, path: path)
        else {
            return ComparisonInput(before: "", after: workingText, label: shortLabel, revision: revision)
        }
        let snapshot = try await git.comparisonBlob(blobOID, at: root)
        return ComparisonInput(
            baseline: snapshot, after: workingText, label: shortLabel, revision: revision)
    }

    public func changedPathsBetweenRevisions(
        in root: URL, from baseRevision: String, to targetRevision: String
    ) async throws -> [ProjectFile] {
        guard baseRevision != targetRevision, let git else { return [] }
        if baseRevision.hasPrefix("unborn:") || targetRevision.hasPrefix("unborn:") {
            if !targetRevision.hasPrefix("unborn:") {
                let out = try await git.run(
                    ["ls-tree", "-r", "--name-only", "-z", targetRevision],
                    at: root, limit: 2 * 1024 * 1024)
                guard out.status == 0 else { return [] }
                return GitPathListing.nulSeparatedRecords(in: out.data).compactMap { raw in
                    guard !raw.isEmpty else { return nil }
                    return ProjectFile(path: String(decoding: raw, as: UTF8.self), changeKind: .added)
                }
            }
            return []
        }
        let output = try await git.run(
            [
                "diff-tree", "-r", "--name-status", "--no-renames", "--no-ext-diff", "-z",
                baseRevision, targetRevision, "--", ".",
            ],
            at: root, limit: 2 * 1024 * 1024)
        guard output.status == 0 else { return [] }
        let fields = GitPathListing.nulSeparatedRecords(in: output.data)
        var results: [ProjectFile] = []
        var idx = 0
        while idx + 1 < fields.count {
            let status = String(decoding: fields[idx], as: UTF8.self)
            let path = String(decoding: fields[idx + 1], as: UTF8.self)
            idx += 2
            guard !path.isEmpty else { continue }
            let kind: FileChangeKind =
                switch status.first {
                case "A": .added
                case "D": .deleted
                default: .modified
                }
            results.append(ProjectFile(path: path, changeKind: kind))
        }
        return results
    }

    public func baselineImageObservation(
        in root: URL, path: String, revision: String?
    ) async throws -> (observation: ImageAssetObservation?, label: String, revision: String) {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        let resolvedRevision: String
        if let revision {
            resolvedRevision = revision
        } else {
            resolvedRevision = try await Self.headRevision(git, in: root)
        }
        if resolvedRevision.hasPrefix("unborn:") {
            return (nil, "Initial", resolvedRevision)
        }
        let shortLabel = String(resolvedRevision.prefix(7))
        guard
            let blobOID = try await resolveBlobOID(
                git: git, root: root, revision: resolvedRevision, path: path)
        else {
            return (nil, shortLabel, resolvedRevision)
        }
        let data: Data
        do {
            data = try await git.rawBlobData(
                blobOID, at: root, maximumBytes: ImagePreviewLimits.maximumFileBytes)
        } catch let failure as WorkspaceFailure {
            if case .tooLarge = failure { throw ImagePreviewFailure.fileTooLarge }
            throw failure
        }
        let preview = try await decodeImageDataAdmitted(data)
        let obs = ImageAssetObservation(
            preview: preview, byteCount: data.count, sha256Hex: Self.sha256Hex(of: data))
        return (obs, shortLabel, resolvedRevision)
    }

    public func workingImageObservation(
        in root: URL, path: String, allowMissing: Bool,
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> ImageAssetObservation? {
        let data: Data
        do {
            data = try await documents.readPreviewData(
                in: root, path: path, limit: ImagePreviewLimits.maximumFileBytes,
                expectedRootIdentity: expectedRootIdentity)
        } catch let failure as WorkspaceFailure {
            if case .tooLarge = failure { throw ImagePreviewFailure.fileTooLarge }
            throw failure
        } catch {
            let nsError = error as NSError
            if allowMissing, nsError.domain == NSPOSIXErrorDomain,
                [Int(ENOENT), Int(ENOTDIR), Int(EISDIR)].contains(nsError.code)
            {
                return nil
            }
            throw error
        }
        let preview = try await decodeImageDataAdmitted(data)
        return ImageAssetObservation(
            preview: preview, byteCount: data.count, sha256Hex: Self.sha256Hex(of: data))
    }

    private func resolveBlobOID(
        git: GitRunner, root: URL, revision: String, path: String
    ) async throws -> String? {
        let (tree, expectedPath) = try await git.treeEntry(at: root, revision: revision, path: path)
        guard tree.status == 0 else {
            throw WorkspaceFailure.unavailable("The baseline tree is not available locally.")
        }
        guard let entry = GitPathListing.nulSeparatedRecords(in: tree.data).first else {
            return nil
        }
        guard let tab = entry.firstIndex(of: 9), entry[(tab + 1)...].elementsEqual(expectedPath.utf8)
        else {
            throw WorkspaceFailure.unavailable("Git returned an invalid baseline tree entry.")
        }
        let metadata = String(decoding: entry[..<tab], as: UTF8.self).split(separator: " ")
        if metadata.count == 3, metadata[0] == "040000", metadata[1] == "tree" {
            return nil
        }
        guard metadata.count == 3, metadata[1] == "blob", metadata[0] != "120000" else {
            throw WorkspaceFailure.binary
        }
        return String(metadata[2])
    }

    private func decodeImageDataAdmitted(_ data: Data) async throws -> ImagePreview {
        let permit = try await previewAdmission.acquire(bytes: ImagePreviewLimits.maximumFileBytes)
        do {
            try Task.checkCancellation()
            let cancellation = OSAllocatedUnfairLock(initialState: false)
            let isCancelled: @Sendable () -> Bool = { cancellation.withLock { $0 } }
            let worker = Task.detached(priority: .userInitiated) { [io] in
                try await io.run {
                    try ImagePreviewDecoder.decode(data, isCancelled: isCancelled)
                }
            }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                cancellation.withLock { $0 = true }
            }
            try Task.checkCancellation()
            let preview = try result.get()
            await permit.release()
            return preview
        } catch {
            await permit.release()
            throw error
        }
    }

    private nonisolated static func sha256Hex(of data: Data) -> String {
        SHA256Hasher.hex(of: data)
    }
}
