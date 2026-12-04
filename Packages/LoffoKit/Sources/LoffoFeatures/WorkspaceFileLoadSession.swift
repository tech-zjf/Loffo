import Foundation
import LoffoDomain
import LoffoProcessing

@MainActor final class WorkspaceFileLoadSession {
    enum MediaPreview {
        case image(ImagePreview)
        case pdf(PDFPreview)
        case video(VideoPreviewPlayback)
    }

    private let workspace: any WorkspaceReading
    private let videoProvider: (any VideoPreviewProviding)?
    private let windowAdmission: WorkAdmission
    private let appAdmission: WorkAdmission
    private var activeRead: CancellableRead?

    init(
        workspace: any WorkspaceReading, videoProvider: (any VideoPreviewProviding)?,
        appAdmission: WorkAdmission
    ) {
        self.workspace = workspace
        self.videoProvider = videoProvider
        self.windowAdmission = WorkAdmission(maximumJobs: 2, maximumBytes: 2)
        self.appAdmission = appAdmission
    }

    func readText(
        root: URL, path: String, allowMissing: Bool, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> TextSnapshot {
        let operation = CancellableRead()
        activeRead = operation
        defer {
            if activeRead === operation { activeRead = nil }
        }
        return try await operation.run(
            workspace: workspace, windowAdmission: windowAdmission, appAdmission: appAdmission,
            root: root, path: path, allowMissing: allowMissing,
            expectedRootIdentity: expectedRootIdentity)
    }

    func loadMedia(
        _ kind: PreviewMediaKind, root: URL, path: String,
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> MediaPreview {
        switch kind {
        case .image:
            let preview = try await workspace.imagePreview(
                in: root, path: path, expectedRootIdentity: expectedRootIdentity)
            try Task.checkCancellation()
            return .image(preview)
        case .pdf:
            let preview = try await workspace.pdfPreview(
                in: root, path: path, expectedRootIdentity: expectedRootIdentity)
            try Task.checkCancellation()
            return .pdf(preview)
        case .video:
            guard let videoProvider else { throw VideoPreviewFailure.providerUnavailable }
            let playback = try await videoProvider.open(
                in: root, path: path, expectedRootIdentity: expectedRootIdentity)
            guard !Task.isCancelled else {
                playback.close()
                throw CancellationError()
            }
            return .video(playback)
        }
    }

    func cancelActiveRead() {
        activeRead?.cancel()
        activeRead = nil
    }
}
