import AVFoundation
import SwiftUI

/// A player's picture and nothing else: no controls and no gestures. The whole picture shows, with bars
/// beside it where its shape isn't the view's.
struct StreamPicture {
    let player: AVPlayer
}

#if os(macOS)
extension StreamPicture: NSViewRepresentable {

    func makeNSView(context: Context) -> StreamPictureView {
        StreamPictureView()
    }

    func updateNSView(_ view: StreamPictureView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
    }

    static func dismantleNSView(_ view: StreamPictureView, coordinator: ()) {
        view.playerLayer.player = nil
    }
}

/// A view whose own layer is the player's, so the picture is always the view's size and never animates
/// toward it as a pane is resized.
final class StreamPictureView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { playerLayer }

    /// Clicks go to the pane underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#else
extension StreamPicture: UIViewRepresentable {

    func makeUIView(context: Context) -> StreamPictureView {
        StreamPictureView()
    }

    func updateUIView(_ view: StreamPictureView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
    }

    static func dismantleUIView(_ view: StreamPictureView, coordinator: ()) {
        view.playerLayer.player = nil
    }
}

/// A view whose own layer is the player's, so the picture is always the view's size.
final class StreamPictureView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        // Touches go to the pane underneath.
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }
}
#endif
