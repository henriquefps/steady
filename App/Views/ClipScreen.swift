import AVKit
import SteadyCore
import SwiftUI

/// Stand-in: the clip playing. Trim, stabilize, volumes and Previous/Next come with the clip's own screen.
struct ClipScreen: View {
    let clip: Clip
    let close: () -> Void

    var body: some View {
        Player(url: clip.url, close: close)
            .clipShape(.rect(cornerRadius: Theme.Radius.small, style: .continuous))
            .padding(20)
            .accessibilityLabel(Text(verbatim: clip.name))
    }
}

/// AVKit's own view: SwiftUI's `VideoPlayer` crashes when it is first shown (macOS 26.3).
private struct Player: NSViewRepresentable {
    let url: URL
    let close: () -> Void

    func makeNSView(context: Context) -> AVPlayerView {
        let view = KeyboardPlayerView()
        view.close = close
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

/// Takes the keyboard from the clips behind it: Escape goes back, the rest is the player's.
private final class KeyboardPlayerView: AVPlayerView {
    var close: () -> Void = {}

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\u{1B}" { close() } else { super.keyDown(with: event) }
    }
}
