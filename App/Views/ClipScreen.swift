import AVKit
import SteadyCore
import SwiftUI

/// Stand-in: the clip playing. Trim, stabilize, volumes and Previous/Next come with the clip's own screen.
struct ClipScreen: View {
    let clip: Clip

    var body: some View {
        Player(url: clip.url)
            .clipShape(.rect(cornerRadius: Theme.Radius.small, style: .continuous))
            .padding(20)
            .accessibilityLabel(Text(verbatim: clip.name))
    }
}

/// AVKit's own view: SwiftUI's `VideoPlayer` crashes when it is first shown (macOS 26.3).
private struct Player: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = AVPlayer(url: url)
        view.player?.play()
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}
