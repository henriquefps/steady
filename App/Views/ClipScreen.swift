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

/// Escape goes back. AVKit gives the keyboard to its own buttons, which swallow the key, so it is caught before them.
private final class KeyboardPlayerView: AVPlayerView {
    var close: () -> Void = {}
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard let window else { return }
        window.makeFirstResponder(self)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard event.charactersIgnoringModifiers == "\u{1B}", event.window === window else { return event }
            self?.close()
            return nil
        }
    }
}
