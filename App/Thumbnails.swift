import AppKit
import ImageIO
import SteadyCore

/// Small pictures of the clips, kept on the Mac, so that they are there again at once and after the camera is gone.
final class Thumbnails {
    var tools: Tools?
    private let folder: URL
    private let ready = NSCache<NSString, CGImage>()
    private let gate = Gate()

    init(folder: URL) {
        self.folder = folder
        ready.totalCostLimit = 60_000_000
    }

    func ready(_ clip: Clip) -> CGImage? { ready.object(forKey: clip.fingerprint as NSString) }

    /// nil when there is no picture, or not yet: a frame is only taken once the clip's duration is known.
    func image(of clip: Clip) async -> CGImage? {
        if let image = ready(clip) { return image }
        await gate.enter()
        defer { Task { await gate.leave() } }
        if Task.isCancelled { return nil }
        guard let image = await Self.make(clip, in: folder, tools) else { return nil }
        ready.setObject(image, forKey: clip.fingerprint as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    @concurrent private static func make(_ clip: Clip, in folder: URL, _ tools: Tools?) async -> CGImage? {
        let kept = folder.appending(path: clip.fingerprint + ".jpg")
        if let image = read(kept) { return image }
        let work = folder.appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        if let picture = clip.thumbnail, let image = read(picture) {
            let new = work.appending(path: "picture.jpg")
            if let file = CGImageDestinationCreateWithURL(new as CFURL, "public.jpeg" as CFString, 1, nil) {
                CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
                if CGImageDestinationFinalize(file) { try? FileManager.default.moveItem(at: new, to: kept) }
            }
            return image
        }
        guard clip.isReadable, clip.duration != nil, let tools, let frame = try? await clip.writeFrame(in: work, tools: tools) else { return nil }
        try? FileManager.default.moveItem(at: frame, to: kept)
        return read(kept)
    }

    nonisolated private static func read(_ file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 640,
        ] as CFDictionary)
    }
}

/// Four pictures at a time, the last one asked for first: that is where the grid is now.
private actor Gate {
    private var free = 4
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
    }

    func leave() {
        if let next = waiting.popLast() { next.resume() } else { free += 1 }
    }
}
