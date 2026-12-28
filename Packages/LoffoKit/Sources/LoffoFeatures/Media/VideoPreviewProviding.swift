import AVKit
import Combine
import Foundation
import LoffoDomain

@MainActor public final class VideoPreviewPlayback: ObservableObject {
    public let player: AVPlayer
    @Published public private(set) var isPlaybackRequested = false
    private let closeAction: @MainActor () -> Void
    private var releaseTask: Task<Void, Never>?
    private var releaseAsset: (@Sendable () async -> Void)?
    private var isClosed = false
    private var didReleaseSession = false
    private var itemStatusObservation: NSKeyValueObservation?
    private var itemEndObservers: [NSObjectProtocol] = []
    @Published public private(set) var failureMessage: String?

    public init(player: AVPlayer, onClose: @escaping @MainActor () -> Void) {
        self.player = player
        closeAction = onClose
        if let item = player.currentItem {
            itemStatusObservation = item.observe(\.status, options: [.initial, .new]) {
                [weak self] item, _ in
                guard item.status == .failed else { return }
                let message = item.error?.localizedDescription
                Task { @MainActor [weak self] in self?.recordFailure(message) }
            }
        }
        let observer = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.isPlaybackRequested = false }
        }
        itemEndObservers.append(observer)
    }

    public convenience init(releaseAsset: @escaping @Sendable () async -> Void, player: AVPlayer) {
        self.init(player: player, onClose: {})
        self.releaseAsset = releaseAsset
    }

    func closeAndWait() async {
        close()
        await releaseTask?.value
    }

    public func togglePlayback() {
        guard !isClosed, failureMessage == nil else { return }
        if isPlaybackRequested {
            isPlaybackRequested = false
            player.pause()
        } else {
            isPlaybackRequested = true
            player.play()
        }
    }

    private func recordFailure(_ message: String?) {
        guard !isClosed, failureMessage == nil else { return }
        isPlaybackRequested = false
        failureMessage = message ?? L10n.text("Video preview unavailable")
        itemStatusObservation = nil
        for observer in itemEndObservers { NotificationCenter.default.removeObserver(observer) }
        itemEndObservers.removeAll()
        endSession()
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        itemStatusObservation = nil
        for observer in itemEndObservers { NotificationCenter.default.removeObserver(observer) }
        itemEndObservers.removeAll()
        isPlaybackRequested = false
        failureMessage = nil
        endSession()
    }

    private func endSession() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        guard !didReleaseSession else { return }
        didReleaseSession = true
        closeAction()
        if let releaseAsset {
            releaseTask = Task { await releaseAsset() }
            self.releaseAsset = nil
        }
    }
}

@MainActor public protocol VideoPreviewProviding: AnyObject {
    func open(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> VideoPreviewPlayback
}

@MainActor public enum FilePreviewState {
    case none
    case loading(PreviewMediaKind)
    case image(ImagePreview)
    case imageComparison(ImageComparisonPreview)
    case pdf(PDFPreview)
    case video(VideoPreviewPlayback)
    case unavailable(PreviewMediaKind, String)
}
