import LoffoDomain
import SwiftUI

public struct ThumbnailSurface: View {
    private let thumbnail: PreviewThumbnail
    private let store: ThumbnailDisplayStore
    private let label: String
    private let onReady: (() -> Void)?

    public init(
        _ thumbnail: PreviewThumbnail,
        store: ThumbnailDisplayStore,
        label: String,
        onReady: (() -> Void)? = nil
    ) {
        self.thumbnail = thumbnail
        self.store = store
        self.label = label
        self.onReady = onReady
    }

    public var body: some View {
        VisibleThumbnail(thumbnail: thumbnail, store: store, label: label, onReady: onReady)
            .id(thumbnail.id)
    }
}

private struct VisibleThumbnail: View {
    let thumbnail: PreviewThumbnail
    let store: ThumbnailDisplayStore
    let label: String
    let onReady: (() -> Void)?
    @State private var entry: ThumbnailDisplayStore.Entry?

    var body: some View {
        ZStack {
            if let entry {
                ThumbnailContent(entry: entry, label: label, onReady: onReady)
            } else {
                ProgressView().accessibilityLabel(label)
            }
        }
        .onAppear { if entry == nil { entry = store.acquire(thumbnail) } }
        .onDisappear {
            if let entry { store.release(entry) }
            entry = nil
        }
    }
}

private struct ThumbnailContent: View {
    @ObservedObject var entry: ThumbnailDisplayStore.Entry
    let label: String
    let onReady: (() -> Void)?

    private var isReady: Bool {
        if case .ready = entry.state { return true }
        return false
    }

    var body: some View {
        Group {
            switch entry.state {
            case .loading:
                ProgressView().accessibilityLabel(label)
            case .ready(let image):
                Image(image, scale: 1, label: Text(label))
                    .resizable().scaledToFit()
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.circle")
                    .accessibilityLabel(Text(verbatim: "\(label). \(message)"))
            }
        }
        .onChange(of: isReady, initial: true) { _, ready in
            if ready { onReady?() }
        }
    }
}
