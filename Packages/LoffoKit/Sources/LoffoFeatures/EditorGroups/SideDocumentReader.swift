import Foundation
import LoffoDomain

/// An additional visible source owns one file subscription. Repository scans, byte budgets,
/// versioned snapshots and highlights are shared with the workspace's primary reader.
@MainActor struct SideDocumentReader {
    enum Content {
        case text(CodePresentation)
        case media(WorkspaceFileLoadSession.MediaPreview)
        case error(String)
    }

    let root: OpenedWorkspaceRoot
    let loader: WorkspaceFileLoadSession
    let observer: any FileObserving
    let syntax: any SyntaxProviding
    let cache: PreviewCache

    let observation: WorkspaceObservationSession
    let statusChanged: @MainActor @Sendable () -> Void

    func read(_ path: String, publish: (Content) -> Void) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        var playback: VideoPreviewPlayback?
        let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let lease = observer.observeFileChanges(
            root.url.appendingPathComponent(path),
            onChange: { _ in
                events.continuation.yield(())
            },
            onStatusChange: {
                statusChanged()
                events.continuation.yield(())
            })
        observation.trackCompanion(lease, id: id)
        await lease.waitUntilReady()
        statusChanged()
        defer {
            playback?.close()
            observation.clearCompanion(id)
            lease.cancel()
            statusChanged()
            events.continuation.finish()
        }
        events.continuation.yield(())
        for await _ in events.stream {
            guard !Task.isCancelled else { return }
            do {
                if let kind = PreviewMediaKind.classify(path: path) {
                    if let old = playback {
                        playback = nil
                        await old.closeAndWait()
                        try Task.checkCancellation()
                    }
                    let media = try await loader.loadMedia(
                        kind, root: root.url, path: path, expectedRootIdentity: root.identity)
                    if case .video(let video) = media { playback = video }
                    publish(.media(media))
                } else {
                    let version = cache.generation(for: root)
                    let snapshot = try await loader.readText(
                        root: root.url, path: path, allowMissing: false, expectedRootIdentity: root.identity)
                    try Task.checkCancellation()
                    if let cached = cache.refinedReading(workspace: root, path: path, snapshot: snapshot) {
                        publish(.text(cached))
                        continue
                    }
                    publish(.text(CodePresentation(reading: snapshot)))
                    let spans = await syntax.highlightsWithStatus(for: snapshot)
                    try Task.checkCancellation()
                    let value = CodePresentation(reading: snapshot, highlights: spans)
                    if let version {
                        cache.insert(
                            value, workspace: root, path: path, comparison: false, expanded: false,
                            version: snapshot.version, refinement: 1, generation: version)
                    }
                    publish(.text(value))
                }
            } catch {
                if Task.isCancelled { return }
                publish(.error(error.localizedDescription))
            }
        }
    }
}
