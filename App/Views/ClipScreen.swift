import AVKit
import SteadyCore
import SwiftUI
import UniformTypeIdentifiers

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
        if let reader = try? ClipReader(url) {
            context.coordinator.reader = reader
            view.player = AVPlayer(playerItem: AVPlayerItem(asset: reader.asset))
        }
        view.player?.play()
        return view
    }

    final class Coordinator { var reader: ClipReader? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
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

/// Hands a clip's bytes to the player, which never sees the file: AVKit's player view writes tags of its own on a file it is
/// given (`com.apple.avkit.thumbnailCacheIdentifier`), and on a card they become a hidden `._` file next to the clip.
nonisolated final class ClipReader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let asset: AVURLAsset
    private let file: FileHandle
    private let size: Int64
    private let type: String

    init(_ url: URL) throws {
        file = try FileHandle(forReadingFrom: url)
        size = Int64(try file.seekToEnd())
        type = UTType(filenameExtension: url.pathExtension)?.identifier ?? UTType.mpeg4Movie.identifier
        // Any scheme the system does not know makes it ask the delegate.
        asset = AVURLAsset(url: URL(string: "steady-clip://clip")!)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: DispatchQueue(label: "clip", attributes: .concurrent))
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let about = request.contentInformationRequest {
            (about.contentType, about.contentLength, about.isByteRangeAccessSupported) = (type, size, true)
        }
        if let data = request.dataRequest {
            let end = data.requestsAllDataToEndOfResource ? size : data.requestedOffset + Int64(data.requestedLength)
            var bytes = [UInt8](repeating: 0, count: 1 << 20)
            // The player drops requests as it moves; a dropped one must not go on reading the card.
            while data.currentOffset < end, !request.isCancelled {
                let count = pread(file.fileDescriptor, &bytes, Int(min(end - data.currentOffset, Int64(bytes.count))), data.currentOffset)
                guard count > 0 else {
                    request.finishLoading(with: CocoaError(.fileReadUnknown))
                    return true
                }
                data.respond(with: Data(bytes[..<count]))
            }
        }
        if !request.isCancelled { request.finishLoading() }
        return true
    }
}
