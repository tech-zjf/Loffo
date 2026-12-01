import AVKit
import SwiftUI

/// Displays AVPlayerLayer in AppKit without wrapping AVKit's SwiftUI VideoPlayer implementation.
struct NativeVideoPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerLayerHost {
        let view = AVPlayerLayerHost(frame: .zero)
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerLayerHost, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerLayerHost, coordinator: ()) {
        view.player = nil
    }
}

@MainActor final class AVPlayerLayerHost: NSView {
    var player: AVPlayer? {
        didSet { playerLayer?.player = player }
    }

    private var playerLayer: AVPlayerLayer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func makeBackingLayer() -> CALayer {
        let layer = AVPlayerLayer()
        layer.videoGravity = .resizeAspect
        layer.player = player
        playerLayer = layer
        return layer
    }
}
