import Foundation

/// Small stabilized pictures of clips, for looking at before exporting: the export's movement and crop, on the Mac's disk
/// and never more than `limit` bytes of it.
public actor Previews {
    private let folder: URL
    private let limit: Int64
    /// The oldest first.
    private var kept: [URL] = []

    /// Empties the folder: previews last as long as the app runs.
    public init(folder: URL, limit: Int64 = 2_000_000_000) {
        (self.folder, self.limit) = (folder, limit)
        try? FileManager.default.removeItem(at: folder)
    }

    /// The part of the clip the edits keep, stabilized, from the start of the cut. Made the first time, which cancelling the
    /// task stops, and then read. The edits' volumes and compression do not matter.
    public func file(of clip: Clip, _ edits: Edits, tools: Tools, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard let duration = clip.duration, let fps = clip.frameRate else { throw SteadyError.unreadableClip(clip.name) }
        let frames = try edits.kept(duration: duration, fps: fps)
        let name = [clip.fingerprint, frames.map { "\($0.lowerBound)-\($0.upperBound)" } ?? "whole", edits.levelHorizon ? "level" : ""].joined(separator: "_")
        let file = folder.appending(path: name + ".mp4")
        if let place = kept.firstIndex(of: file) {
            kept.append(kept.remove(at: place))
            return file
        }
        let part = Media(url: clip.url, start: Double(frames?.lowerBound ?? 0) / fps, duration: frames.map { Double($0.count) / fps } ?? duration)
        // A long clip gets a coarser picture instead of the whole disk.
        let rate = min(20_000_000, Double(limit) * 0.7 * 8 / part.duration)
        let work = folder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        var tools = tools
        tools.workFolder = work
        makeRoom(for: Int64(rate * part.duration / 8))
        let new = work.appending(path: "preview.mp4")
        try await tools.stabilize(part, isCut: frames != nil, try await Probe.read(clip.url, tools), levelHorizon: edits.levelHorizon,
                                  small: .init(pixels: 1080, bitRate: rate), to: new, progress: progress)
        if !kept.contains(file) {
            try FileManager.default.moveItem(at: new, to: file)
            kept.append(file)
        }
        makeRoom(for: 0)
        return file
    }

    private func makeRoom(for bytes: Int64) {
        while !kept.isEmpty, kept.map(size).reduce(bytes, +) > limit { try? FileManager.default.removeItem(at: kept.removeFirst()) }
    }

    private func size(_ file: URL) -> Int64 { Int64((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0) }
}
