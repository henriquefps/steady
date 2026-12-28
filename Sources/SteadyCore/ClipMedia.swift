import AVFoundation
import UniformTypeIdentifiers

/// A clip for the system's player: its picture, and its one sound or its two recordings aligned as an export aligns them.
/// The player reads through `ClipReader` and never gets a file of the source.
@MainActor public final class ClipMedia {
    /// The clip as it is, for its picture and for frames of it.
    public let clip: AVURLAsset
    /// What to play.
    public let asset: AVAsset
    /// The sound of the camera's own file, which a composition does not keep by itself.
    private let wav: AVURLAsset?
    private var microphone: AVCompositionTrack?
    private var camera: AVCompositionTrack?

    public var hasCameraSound: Bool { camera != nil }

    /// `offset` adds the camera's own recording to a clip that has one.
    public init(of clip: Clip, offset: AudioOffset? = nil) async throws {
        let source = try ClipReader.asset(clip.url)
        self.clip = source
        guard let offset, let recording = clip.cameraSound else {
            (asset, wav) = (source, nil)
            guard try await source.load(.isPlayable) else { throw SteadyError.unreadableClip(clip.name) }
            return
        }
        let other = try ClipReader.asset(recording), both = AVMutableComposition()
        (asset, wav) = (both, other)
        func add(_ type: AVMediaType, of file: AVURLAsset, late: Double = 0, stretch: Double = 1) async throws -> AVMutableCompositionTrack? {
            guard let track = try await file.loadTracks(withMediaType: type).first else { return nil }
            let new = both.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
            var range = try await track.load(.timeRange)
            func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 480_000) }
            if late < 0 { range = CMTimeRange(start: range.start + time(-late), end: range.end) }
            try new?.insertTimeRange(range, of: track, at: time(max(0, late) * stretch))
            if stretch != 1, let whole = new?.timeRange {
                new?.scaleTimeRange(CMTimeRange(start: time(max(0, late) * stretch), end: whole.end), toDuration: time(range.duration.seconds * stretch))
            }
            if type == .video { new?.preferredTransform = try await track.load(.preferredTransform) }
            return new
        }
        _ = try await add(.video, of: source)
        // An export mixes what FFmpeg reads, with the delay the system's player guessed and left out.
        let guessed = clip.hidesSoundDelay == true ? try await source.loadTracks(withMediaType: .audio).first?.load(.segments).first?.timeMapping.source.start.seconds : nil
        microphone = try await add(.audio, of: source, late: guessed ?? 0)
        // The same move as `AudioMix.filter`.
        camera = try await add(.audio, of: other, late: offset.start, stretch: 1 / (1 - offset.drift))
    }

    /// The volumes, for a player's item: they can change while it plays. Nil for a clip with one sound.
    public func mix(_ edits: Edits) -> AVAudioMix? {
        guard let microphone, let camera else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = [(microphone, edits.microphoneVolume), (camera, edits.cameraVolume)].map { track, volume in
            let input = AVMutableAudioMixInputParameters(track: track)
            input.setVolume(Float(volume), at: .zero)
            return input
        }
        return mix
    }
}

/// Hands a file's bytes to the player, which never sees the file: AVKit's player view writes tags of its own on a file it is
/// given (`com.apple.avkit.thumbnailCacheIdentifier`), and on a card they become a hidden `._` file next to the clip.
final class ClipReader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let file: FileHandle
    private let size: Int64
    private let type: String

    nonisolated(unsafe) private static var key: UInt8 = 0

    /// A file as an asset that reads through here. The asset keeps its reader, since it only knows it weakly: without one, whoever
    /// asks the asset for something waits forever.
    static func asset(_ url: URL) throws -> AVURLAsset {
        let reader = try ClipReader(url)
        // Any scheme the system does not know makes it ask the delegate.
        let asset = AVURLAsset(url: URL(string: "steady-clip://\(UUID().uuidString)")!)
        asset.resourceLoader.setDelegate(reader, queue: DispatchQueue(label: "clip", attributes: .concurrent))
        objc_setAssociatedObject(asset, &key, reader, .OBJC_ASSOCIATION_RETAIN)
        return asset
    }

    private init(_ url: URL) throws {
        file = try FileHandle(forReadingFrom: url)
        size = Int64(try file.seekToEnd())
        type = UTType(filenameExtension: url.pathExtension)?.identifier ?? UTType.mpeg4Movie.identifier
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let about = request.contentInformationRequest {
            (about.contentType, about.contentLength, about.isByteRangeAccessSupported) = (type, size, true)
        }
        if let data = request.dataRequest {
            // The player keeps in memory all it is given, and asks for the whole rest of the file: it gets a piece, and asks again.
            let end = data.requestedOffset + min(size - data.requestedOffset, data.requestsAllDataToEndOfResource ? size : Int64(data.requestedLength), 16 << 20)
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
