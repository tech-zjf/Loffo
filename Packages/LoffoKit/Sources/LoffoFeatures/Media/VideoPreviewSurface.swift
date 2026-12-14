import LoffoDesignSystem
import SwiftUI

/// Owns the SwiftUI subscription to the per-window video playback state.
struct VideoPreviewSurface: View {
    @ObservedObject var playback: VideoPreviewPlayback
    let showsDiff: Bool

    var body: some View {
        VStack(spacing: 12) {
            NativeVideoPlayerView(player: playback.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(L10n.text("Video preview"))

            if let failureMessage = playback.failureMessage {
                Label(failureMessage, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(LoffoPalette.secondary)
                    .textSelection(.enabled)
            }

            Button {
                playback.togglePlayback()
            } label: {
                Label(
                    L10n.text(playback.isPlaybackRequested ? "Pause video" : "Play video"),
                    systemImage: playback.isPlaybackRequested ? "pause.fill" : "play.fill"
                )
            }
            .disabled(playback.failureMessage != nil)

            if showsDiff {
                Text(L10n.text("Current video. Visual comparison is not available."))
                    .font(.system(size: 11)).foregroundStyle(LoffoPalette.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
