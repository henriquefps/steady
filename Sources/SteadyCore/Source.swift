import Foundation

/// A camera, its card, or a folder of videos. Steady only ever reads from it.
public struct Source: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case sony, dji, folder }

    public let url: URL
    public let kind: Kind
    /// Where the clips are.
    private let clipsFolder: URL

    public var id: URL { url }

    public init(at url: URL) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw SteadyError.notAFolder(url.path)
        }
        self.url = url
        kind = Self.cameraKind(url) ?? .folder
        clipsFolder = switch kind {
        case .sony: url.appending(path: "PRIVATE/M4ROOT/CLIP")
        case .dji: url.appending(path: "DCIM")
        case .folder: url
        }
    }

    /// The cameras and cards connected now. While the Mac is locked macOS does not mount them.
    public static func connected() -> [Source] {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        return volumes.compactMap { try? Source(at: $0) }.filter { $0.kind != .folder }
    }

    /// The clips, newest first, without running any tool.
    public func clips() async throws -> [Clip] {
        let videos: Set = ["mp4", "mov", "m4v", "mkv", "avi", "mts", "m2ts", "webm"]
        let files = FileManager.default.enumerator(
            at: clipsFolder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var urls: [URL] = []
        while let url = files?.nextObject() as? URL {
            if videos.contains(url.pathExtension.lowercased()), (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                urls.append(url)
            }
        }
        var clips: [Clip] = []
        for await clip in inParallel(urls, { try? Clip(at: $0) }) { if let clip { clips.append(clip) } }
        return clips.sorted { ($0.date, $0.name) > ($1.date, $1.name) }
    }

    /// The same clips with everything known about them, each as soon as it is read.
    public static func details(of clips: [Clip], tools: Tools) -> AsyncStream<Clip> {
        inParallel(clips) { clip in
            var clip = clip
            do { await clip.add(try await Probe.read(clip.url, tools), tools) } catch { clip.isReadable = false }
            return clip
        }
    }

    private static func cameraKind(_ url: URL) -> Kind? {
        let files = FileManager.default
        if files.fileExists(atPath: url.appending(path: "PRIVATE/M4ROOT/CLIP").path) { return .sony }
        let folders = (try? files.contentsOfDirectory(atPath: url.appending(path: "DCIM").path)) ?? []
        return folders.contains { $0.hasPrefix("DJI_") } ? .dji : nil
    }

    /// Whether a folder is on a camera or card, however deep, so that nothing is ever written there.
    public static func isOnCamera(_ url: URL) -> Bool {
        var folder = url.resolvingSymlinksInPath().standardizedFileURL
        while true {
            if cameraKind(folder) != nil || FileManager.default.fileExists(atPath: folder.appending(path: "DCIM").path) { return true }
            if folder.path == "/" { return false }
            folder.deleteLastPathComponent()
        }
    }
}

/// Four reads at a time: enough to hide a cable's latency, few enough not to choke it.
private func inParallel<In: Sendable, Out: Sendable>(_ items: [In], _ work: @escaping @Sendable (In) async -> Out) -> AsyncStream<Out> {
    AsyncStream { stream in
        let task = Task {
            await withTaskGroup(of: Out.self) { group in
                for (index, item) in items.enumerated() {
                    if index >= 4, let done = await group.next() { stream.yield(done) }
                    if Task.isCancelled { break }
                    group.addTask { await work(item) }
                }
                for await done in group { stream.yield(done) }
            }
            stream.finish()
        }
        stream.onTermination = { _ in task.cancel() }
    }
}
