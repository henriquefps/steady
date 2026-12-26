import CryptoKit
import Foundation

public struct Camera: Codable, Hashable, Sendable {
    public var make: String
    public var model: String
}

/// A video clip of a source, with what a grid shows. The first listing fills what is cheap to read; the optional
/// values it leaves out come with `Source.details`.
public struct Clip: Identifiable, Codable, Hashable, Sendable {
    public let url: URL
    /// The clip's content, not its place: the same after the card is mounted elsewhere or the file is renamed. Edits are
    /// saved under it, so two copies of a clip share them.
    public let fingerprint: String
    public var date: Date
    public let size: Int64
    public var duration: Double?
    /// As shown, after the rotation the file asks for.
    public var width: Int?
    public var height: Int?
    public var camera: Camera?
    /// Motion data Gyroflow reads, so the clip can be stabilized.
    public var hasMotionData = false
    /// The camera's own recording, when the clip's sound is an external microphone's and there is something to mix.
    public var cameraSound: URL?
    /// The camera's own picture of the clip.
    public var thumbnail: URL?
    public var isReadable = true

    public var id: URL { url }
    public var name: String { url.deletingPathExtension().lastPathComponent }

    /// Reads a clip without running any tool: a few small reads of the file and its neighbours.
    public init(at url: URL) throws {
        self.url = url
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        size = Int64(values.fileSize ?? 0)
        date = values.contentModificationDate ?? .distantPast

        let piece = 65_536
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let head = try file.read(upToCount: piece) ?? Data()
        try file.seek(toOffset: UInt64(max(0, size - Int64(piece))))
        let tail = try file.read(upToCount: piece) ?? Data()
        fingerprint = SHA256.hash(data: Data("\(size)".utf8) + head + tail)
            .prefix(16).map { String(format: "%02x", $0) }.joined()

        let folder = url.deletingLastPathComponent()
        if let sidecar = try? String(contentsOf: folder.appending(path: name + "M01.XML"), encoding: .utf8) {
            readSony(sidecar)
        } else if let found = tail.range(of: Data("<NonRealTimeMeta".utf8)) {
            readSony(String(decoding: tail[found.lowerBound...], as: UTF8.self))
        } else if let found = head.range(of: Data("DJI Osmo".utf8)) {
            camera = Camera(djiEncoder: String(decoding: head[found.lowerBound...].prefix { (32..<127).contains($0) }, as: UTF8.self))
        }
        // DJI names a clip by the camera's clock: DJI_<yyyyMMddHHmmss>_<n>_D.
        if let match = name.firstMatch(of: /^DJI_(\d{14})_/) {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyyMMddHHmmss"
            date = format.date(from: String(match.1)) ?? date
        }

        thumbnail = [
            folder.deletingLastPathComponent().appending(path: "THMBNL/\(name)T01.JPG"),
            // The .SCR is a 720p JPEG, the .THM next to it only 160 points wide.
            folder.deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "MISC/THM/\(folder.lastPathComponent)/\(name).SCR"),
        ].first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private mutating func readSony(_ xml: String) {
        if let device = xml.firstMatch(of: /<Device manufacturer="([^"]+)" modelName="([^"]+)"/) {
            camera = Camera(make: String(device.1), model: String(device.2))
        }
        if let recorded = xml.firstMatch(of: /<CreationDate value="([^"]+)"/),
           let parsed = try? Date(String(recorded.1), strategy: .iso8601) {
            date = parsed
        }
        if let layout = xml.firstMatch(of: /<VideoLayout pixel="(\d+)" numOfVerticalLine="(\d+)"/) {
            (width, height) = (Int(layout.1), Int(layout.2))
        }
        if let frames = xml.firstMatch(of: /<Duration value="(\d+)"/), let rate = xml.firstMatch(of: /formatFps="([\d.]+)/),
           let count = Double(frames.1), let fps = Double(rate.1), fps > 0 {
            // "29.97p" is 30000/1001.
            duration = count / (fps == fps.rounded() ? fps : fps.rounded(.up) * 1000 / 1001)
        }
        hasMotionData = xml.contains("name=\"Gyroscope\"")
    }

    mutating func add(_ probe: Probe) {
        duration = probe.duration
        if let video = probe.video, let w = video.width, let h = video.height {
            let turned = Int(video.side_data_list?.compactMap(\.rotation).first ?? 0) % 180 != 0
            (width, height) = turned ? (h, w) : (w, h)
        }
        let tags = probe.tags
        if let stamp = tags["creation_time"], let recorded = try? Date(stamp, strategy: .iso8601.time(includingFractionalSeconds: true)) {
            date = recorded
        }
        if camera == nil {
            let make = tags["com.apple.quicktime.make"] ?? tags["make"] ?? tags["com.android.manufacturer"]
            let model = tags["com.apple.quicktime.model"] ?? tags["model"] ?? tags["com.android.model"]
            if make != nil || model != nil { camera = Camera(make: make ?? "", model: model ?? "") }
        }
        hasMotionData = probe.streams.contains { $0.codec_tag_string == "rtmd" }
        if name.hasPrefix("DJI_"), probe.audio.first?.channels == 1 {
            let wav = url.deletingPathExtension().appendingPathExtension("WAV")
            if FileManager.default.fileExists(atPath: wav.path) { cameraSound = wav }
        }
    }
}

extension Camera {
    /// "DJI OsmoPocket3" is an Osmo Pocket 3 by DJI.
    init(djiEncoder: String) {
        make = "DJI"
        model = String(djiEncoder.dropFirst(4)).replacing(/([a-z])([A-Z0-9])/) { "\($0.1) \($0.2)" }
    }
}
