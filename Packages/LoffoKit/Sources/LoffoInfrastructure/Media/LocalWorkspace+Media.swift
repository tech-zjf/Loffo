import Foundation
import LoffoDocument
import LoffoDomain
import LoffoProcessing
import os

extension LocalWorkspace {
    public func imagePreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> ImagePreview {
        try await imagePreview(
            in: root, path: path, expectedRootIdentity: expectedRootIdentity,
            decode: { data, isCancelled in
                try ImagePreviewDecoder.decode(data, isCancelled: isCancelled)
            })
    }

    func imagePreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?,
        decode: @escaping @Sendable (Data, @Sendable () -> Bool) throws -> ImagePreview
    ) async throws -> ImagePreview {
        let reservedBytes = ImagePreviewLimits.maximumFileBytes
        let permit = try await previewAdmission.acquire(bytes: reservedBytes)
        do {
            try Task.checkCancellation()
            let data: Data
            do {
                data = try await documents.readPreviewData(
                    in: root, path: path, limit: ImagePreviewLimits.maximumFileBytes,
                    expectedRootIdentity: expectedRootIdentity)
            } catch let failure as WorkspaceFailure {
                if case .tooLarge = failure { throw ImagePreviewFailure.fileTooLarge }
                throw failure
            }
            try Task.checkCancellation()
            // Keep the admission lease until synchronous decoding really exits. Cancelling the
            // window task marks the bounded decoder but does not release capacity while its
            // synchronous ImageIO operation still retains the source bytes.
            let cancellation = OSAllocatedUnfairLock(initialState: false)
            let isCancelled: @Sendable () -> Bool = { cancellation.withLock { $0 } }
            let worker = Task.detached(priority: .userInitiated) { [io] in
                try await io.run { try decode(data, isCancelled) }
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

    public func pdfPreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> PDFPreview {
        try await pdfPreview(
            in: root, path: path, expectedRootIdentity: expectedRootIdentity,
            decode: PDFPreviewDecoder.decode)
    }

    func pdfPreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?,
        decode: @escaping @Sendable (Data) throws -> PDFPreview
    ) async throws -> PDFPreview {
        let reservedBytes = PDFPreviewLimits.maximumWorkingBytes
        let permit = try await previewAdmission.acquire(bytes: reservedBytes)
        do {
            try Task.checkCancellation()
            let data: Data
            do {
                data = try await documents.readPreviewData(
                    in: root, path: path, limit: PDFPreviewLimits.maximumFileBytes,
                    expectedRootIdentity: expectedRootIdentity)
            } catch let failure as WorkspaceFailure {
                if case .tooLarge = failure { throw PDFPreviewFailure.fileTooLarge }
                throw failure
            }
            try Task.checkCancellation()
            let worker = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try decode(data)
            }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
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

    public func openVideoAsset(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> VerifiedVideoAsset {
        let fileExtension = URL(fileURLWithPath: path).pathExtension.lowercased()
        guard VerifiedVideoAssetLoader.supportedExtensions.contains(fileExtension) else {
            throw VideoPreviewFailure.unsupportedFormat
        }
        guard videoLoaders.count + videoAssetReservations < VideoPreviewLimits.maximumActiveSessions
        else { throw VideoPreviewFailure.tooManySessions }
        videoAssetReservations += 1
        defer { videoAssetReservations -= 1 }

        let lease = try await io.run {
            try VerifiedFileReadLease.open(
                in: root, path: path, expectedRootIdentity: expectedRootIdentity)
        }
        do {
            try Task.checkCancellation()
            let loader = try VerifiedVideoAssetLoader(
                lease: lease, fileExtension: fileExtension, io: io)
            videoLoaders[loader.id] = loader
            return VerifiedVideoAsset(id: loader.id, asset: loader.asset)
        } catch {
            lease.close()
            throw error
        }
    }

    public func releaseVideoAsset(_ id: UUID) async {
        guard let loader = videoLoaders.removeValue(forKey: id) else { return }
        await loader.invalidate()
    }

}
