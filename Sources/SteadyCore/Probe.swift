import Foundation

/// What ffprobe says about a file.
struct Probe: Decodable {
    struct Stream: Decodable {
        var codec_type: String?
        var codec_name: String?
        var codec_tag_string: String?
        var width: Int?
        var height: Int?
        var pix_fmt: String?
        var avg_frame_rate: String?
        var bit_rate: String?
        var duration: String?
        var channels: Int?
        var nb_frames: String?
        var duration_ts: Int?
        var color_range: String?
        var color_space: String?
        var color_transfer: String?
        var color_primaries: String?
        var disposition: [String: Int]?
        var side_data_list: [SideData]?

        var is10Bit: Bool { pix_fmt?.contains(/1[0-6](le|be)$/) ?? false }
        var fps: Double {
            let parts = (avg_frame_rate ?? "").split(separator: "/").compactMap { Double($0) }
            return parts.count == 2 && parts[1] > 0 ? parts[0] / parts[1] : 0
        }
        /// AAC starts with a delay, of a frame or more, that the file should declare. Without a word about it all of its frames count
        /// as sound: FFmpeg then plays the delay, and the system's player guesses one and leaves it out.
        var hidesItsDelay: Bool {
            guard codec_name == "aac", let duration_ts, let frames = nb_frames.flatMap(Int.init) else { return false }
            return frames * 1024 - duration_ts < 1024
        }
        /// As shown, after the rotation the file asks for.
        var shownSize: [Int] {
            let turned = Int(side_data_list?.compactMap(\.rotation).first ?? 0) % 180 != 0
            return turned ? [height ?? 0, width ?? 0] : [width ?? 0, height ?? 0]
        }
        /// Range, matrix, transfer, primaries; nil where the file does not say.
        var colour: [String?] {
            [color_range, color_space, color_transfer, color_primaries].map { $0 == "unknown" ? nil : $0 }
        }
    }
    struct SideData: Decodable { var rotation: Double? }
    struct Format: Decodable {
        var duration: String?
        var bit_rate: String?
        var tags: [String: String]?
    }

    var streams: [Stream]
    var format: Format

    /// The picture, not a thumbnail stored as a video stream.
    var video: Stream? { streams.first { $0.codec_type == "video" && $0.disposition?["attached_pic"] != 1 } }
    var audio: [Stream] { streams.filter { $0.codec_type == "audio" } }
    var tags: [String: String] { format.tags ?? [:] }
    var duration: Double { Double(video?.duration ?? format.duration ?? "") ?? Double(format.duration ?? "") ?? 0 }
    var videoBitRate: Double { Double(video?.bit_rate ?? format.bit_rate ?? "") ?? 0 }

    /// The most the sound of a compressed file takes: AAC is copied and the rest becomes AAC at 256 kb/s, which it can go a little over.
    var resultSoundBitRate: Double { audio.map { $0.codec_name?.hasPrefix("pcm_") == true ? 300_000 : max(300_000, Double($0.bit_rate ?? "") ?? 0) }.reduce(0, +) }

    static func read(_ url: URL, _ tools: Tools) async throws -> Probe {
        do {
            let lines = try await tools.run(
                .ffprobe, ["-v", "error", "-show_format", "-show_streams", "-of", "json", url.path], errors: false)
            let probe = try JSONDecoder().decode(Probe.self, from: Data(lines.joined(separator: "\n").utf8))
            guard probe.video != nil, probe.duration > 0 else { throw SteadyError.unreadableClip(url.lastPathComponent) }
            return probe
        } catch SteadyError.toolFailed {
            throw SteadyError.unreadableClip(url.lastPathComponent)
        } catch is DecodingError {
            throw SteadyError.unreadableClip(url.lastPathComponent)
        }
    }
}
