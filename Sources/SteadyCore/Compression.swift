import Foundation

/// The recipe of ADR 0001: HEVC at the lowest quality step that VMAF accepts.
enum Compression {
    static let markerKey = "dev.hfps.hoard.compressed"
    static let qualities = [60, 65, 70, 75]
    static let vmafTarget = 93.0
    static let largestResult = 0.8
    static let efficientBitsPerPixel = 0.15

    /// The one place that chooses how a size is judged; `vmaf_4k_v0.6.1` is the candidate for 4K.
    static func vmafModel(width: Int, height: Int) -> String { "vmaf_v0.6.1" }

    static func marker(quality: Int) -> String {
        "v1, hevc-vt\(quality), \(Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)))"
    }

    /// Why a clip is already as small as the recipe would make it.
    static func skipReason(_ probe: Probe) -> SkipReason? {
        if probe.tags.keys.contains(where: { [markerKey, "com.apple.quicktime." + markerKey].contains($0.lowercased()) }) {
            return .alreadyCompressed
        }
        guard let video = probe.video, ["hevc", "av1"].contains(video.codec_name), let width = video.width, let height = video.height,
              video.fps > 0, probe.videoBitRate > 0 else { return nil }
        let bits = probe.videoBitRate / (Double(width * height) * video.fps)
        return bits < efficientBitsPerPixel ? .efficientAlready(bitsPerPixel: bits) : nil
    }

    /// Five pieces of a clip longer than `limit`, or all of a shorter one.
    static func pieces(of picture: Media, seconds: Double, above limit: Double) -> [Media] {
        guard picture.duration > limit else { return [picture] }
        return (0..<5).map { index in
            let middle = picture.duration * (Double(index) + 0.5) / 5
            return Media(url: picture.url, start: picture.start + middle - seconds / 2, duration: seconds)
        }
    }
}

public enum SkipReason: Codable, Equatable, Sendable {
    /// It carries the marker of an earlier compression, by Steady or by hoard-server.
    case alreadyCompressed
    case efficientAlready(bitsPerPixel: Double)
    /// The recipe's result, `ratio` of the original's size, saves less than 20 %.
    case notSmaller(ratio: Double)
}

/// A stretch of a file.
struct Media: Equatable {
    var url: URL
    var start: Double
    var duration: Double

    /// Half a millisecond early, so that rounding never drops the first frame.
    var input: [String] {
        (start > 0 ? ["-ss", String(format: "%.6f", max(0, start - 0.0005))] : [])
            + ["-t", String(format: "%.6f", duration), "-noautorotate", "-i", url.path]
    }
}
