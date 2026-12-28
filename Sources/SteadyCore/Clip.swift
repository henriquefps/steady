import Accelerate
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
    /// The picture's frames in a second. Known once the clip was read whole, with everything below.
    public var frameRate: Double?
    /// Why compressing has nothing to gain; the clip is then copied, unless something else is asked of it.
    public var copyReason: CopyReason?
    /// The most a compressed file of it takes, in bits per second of what is kept, sound included.
    var largestBitRate: Double?
    var isEfficient: Bool?
    var hidesSoundDelay: Bool?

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

    /// The most bytes a compressed export with these edits takes, or nil when that cannot be told. How much less it will be only
    /// the encoder can say.
    public func largestSize(_ edits: Edits) -> Int64? {
        guard let duration, let frameRate, let frames = try? edits.kept(duration: duration, fps: frameRate) ?? 0..<Int((duration * frameRate).rounded(.up)) else { return nil }
        let asked = edits.applied(to: self)
        let isWhole = asked.start == nil && asked.end == nil && !asked.stabilize && !asked.mixesAudio
        // Then the original is copied when that is the smaller one, and an efficient one has no ceiling to stay under.
        if isWhole, isEfficient == true || largestBitRate == nil { return size }
        // The 1 % and the 50 kB are for what a file holds besides picture and sound.
        let most = largestBitRate.map { Int64($0 * Double(frames.count) / frameRate / 8 * 1.01) + 50_000 }
        return isWhole ? most.map { min($0, size) } : most
    }

    /// Writes a small JPEG of one of the clip's frames, for clips whose camera left no picture of them. The only place
    /// FFmpeg can write in is `folder`.
    public func writeFrame(in folder: URL, tools: Tools) async throws -> URL {
        var tools = tools
        tools.workFolder = folder
        let file = folder.appending(path: "frame.jpg")
        // Not the first frame, which is often black.
        try await tools.run(.ffmpeg, [
            "-y", "-nostdin", "-v", "error", "-ss", "\(min(1, (duration ?? 0) / 2))", "-i", url.path,
            "-map", "0:V:0", "-frames:v", "1", "-vf", "scale=640:-2", "-pix_fmt", "yuvj420p", "-q:v", "4", "-f", "mjpeg", file.path])
        return file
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

    mutating func add(_ probe: Probe, _ tools: Tools) async {
        duration = probe.duration
        frameRate = probe.video.flatMap { $0.fps > 0 ? $0.fps : nil }
        copyReason = Compression.copyReason(probe)
        hidesSoundDelay = probe.audio.first?.hidesItsDelay
        isEfficient = Compression.isEfficient(probe)
        largestBitRate = Compression.ceiling(probe).map { $0 + probe.resultSoundBitRate }
        if let shown = probe.video?.shownSize { (width, height) = (shown[0], shown[1]) }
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
        let wav = url.deletingPathExtension().appendingPathExtension("WAV")
        if name.hasPrefix("DJI_"), FileManager.default.fileExists(atPath: wav.path), await hasMicrophoneSound(probe, wav, tools) { cameraSound = wav }
    }

    /// An external microphone's sound is mono, or the same in both channels. The camera's own can also be the same in
    /// both, and is then told apart by being the WAV's sound as well.
    private func hasMicrophoneSound(_ probe: Probe, _ wav: URL, _ tools: Tools) async -> Bool {
        guard let audio = probe.audio.first else { return false }
        guard audio.channels == 2 else { return audio.channels == 1 }
        let work = FileManager.default.temporaryDirectory.appending(path: "steady-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            var tools = tools
            tools.workFolder = work
            func samples(_ file: URL, seconds: Double, mix: String) async throws -> [Float] {
                let output = work.appending(path: "samples")
                try await tools.run(.ffmpeg, [
                    "-y", "-nostdin", "-v", "error", "-ss", "\(max(0, probe.duration / 2 - 1))", "-t", "\(seconds)", "-vn", "-i", file.path,
                    "-map", "0:a:0", "-af", "pan=mono|" + mix, "-ar", "8000", "-f", "f32le", output.path])
                return try Data(contentsOf: output).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            }
            guard try await samples(url, seconds: 0.5, mix: "c0=c0-c1").allSatisfy({ abs($0) < 0.001 }) else { return false }
            let both = "c0=0.5*c0+0.5*c1"
            return Self.similarity(try await samples(url, seconds: 2, mix: both), try await samples(wav, seconds: 2, mix: both), within: 800) < 0.8
        } catch {
            return false
        }
    }

    /// The best normalized correlation of two sounds when one is shifted by up to `within` samples: 1 is the same sound.
    private static func similarity(_ a: [Float], _ b: [Float], within: Int) -> Float {
        let count = min(a.count, b.count) - 2 * within
        guard count > 0 else { return 1 }
        let middle = Array(a[within..<within + count]), energy = vDSP.sumOfSquares(middle)
        return (0...2 * within).map { shift in
            let other = b[shift..<shift + count]
            let both = (energy * vDSP.sumOfSquares(other)).squareRoot()
            return both > 0 ? abs(vDSP.dot(middle, other)) / both : 1
        }.max() ?? 1
    }
}

extension Camera {
    /// "DJI OsmoPocket3" is an Osmo Pocket 3 by DJI.
    init(djiEncoder: String) {
        make = "DJI"
        model = String(djiEncoder.dropFirst(4)).replacing(/([a-z])([A-Z0-9])/) { "\($0.1) \($0.2)" }
    }
}
