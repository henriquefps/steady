import Foundation

/// What to do to a clip.
public struct Edits: Codable, Hashable, Sendable {
    /// Seconds into the clip; nil is the clip's own start or end.
    public var start: Double?
    public var end: Double?
    public var stabilize = false
    /// Only with `stabilize`.
    public var levelHorizon = false
    /// 1 is as recorded, 0 is silent. The camera's sound applies to clips with a `cameraSound`.
    public var microphoneVolume = 1.0
    public var cameraVolume = 0.0
    public var compress = true

    /// The camera's volume when its sound is added without choosing one, under the microphone at 1.
    public static let addedCameraVolume = 0.35

    public init(start: Double? = nil, end: Double? = nil, stabilize: Bool = false, levelHorizon: Bool = false,
                microphoneVolume: Double = 1, cameraVolume: Double = 0, compress: Bool = true) {
        (self.start, self.end, self.stabilize, self.levelHorizon) = (start, end, stabilize, levelHorizon)
        (self.microphoneVolume, self.cameraVolume, self.compress) = (microphoneVolume, cameraVolume, compress)
    }

    var mixesAudio: Bool { microphoneVolume != 1 || cameraVolume != 0 }
}

/// The edits saved for each clip and when it was exported: one small file per clip, on the Mac.
public final class EditStore: Sendable {
    public struct Record: Codable, Equatable, Sendable {
        public var edits: Edits?
        public var editedAt: Date?
        public var exportedAt: Date?
        /// Between the clip's two recordings, once something asked for it.
        public var audioOffset: AudioOffset?

        /// The clip has edits that have not gone out to a folder yet.
        public var hasUnexportedEdits: Bool {
            guard edits != nil, let editedAt else { return false }
            return exportedAt.map { editedAt > $0 } ?? true
        }
    }

    /// Where the app keeps the owner's edits.
    public static var ownersFolder: URL { .applicationSupportDirectory.appending(path: "Steady/Edits") }

    private let folder: URL
    private let lock = NSLock()

    /// The folder is always named by the caller, so nothing reaches the owner's edits by accident.
    public init(folder: URL) { self.folder = folder }

    public func record(for clip: Clip) throws -> Record {
        try lock.withLock { try read(clip) }
    }

    /// Saves a clip's edits; nil forgets them.
    public func save(_ edits: Edits?, for clip: Clip) throws {
        try change(clip) { record in
            record.edits = edits
            record.editedAt = edits == nil ? nil : Date()
        }
    }

    /// The offset between a clip's two recordings: measured the first time, then read. Nil when it has one recording.
    public func audioOffset(for clip: Clip, tools: Tools) async throws -> AudioOffset? {
        guard let wav = clip.cameraSound else { return nil }
        if let known = try record(for: clip).audioOffset { return known }
        let offset = try await AudioOffset.measure(clip: clip.url, wav: wav, tools: tools)
        try change(clip) { $0.audioOffset = offset }
        return offset
    }

    func markExported(_ clip: Clip, at date: Date) throws {
        try change(clip) { $0.exportedAt = date }
    }

    private func change(_ clip: Clip, _ body: (inout Record) -> Void) throws {
        try lock.withLock {
            var record = try read(clip)
            body(&record)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(record).write(to: file(clip), options: .atomic)
        }
    }

    private func read(_ clip: Clip) throws -> Record {
        guard FileManager.default.fileExists(atPath: file(clip).path) else { return Record() }
        return try JSONDecoder().decode(Record.self, from: Data(contentsOf: file(clip)))
    }

    private func file(_ clip: Clip) -> URL { folder.appending(path: clip.fingerprint + ".json") }
}
