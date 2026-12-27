import Foundation

/// The recipe of ADR 0001: HEVC at one constant quality, under a ceiling that follows the source's bitrate.
enum Compression {
    static let markerKey = "dev.hfps.hoard.compressed"
    static let quality = 80
    static let largestResult = 0.8
    static let efficientBitsPerPixel = 0.15
    /// Asked for under the ceiling, since the encoder's average comes out up to 4 % over on clips of a few seconds.
    static let averageMargin = 0.96

    enum Recipe {
        case quality(Int)
        /// An average, in bits per second.
        case bitRate(Int)

        var quality: Int? { if case .quality(let value) = self { value } else { nil } }
        var bitRate: Int? { if case .bitRate(let value) = self { value } else { nil } }
        var arguments: [String] {
            switch self {
            case .quality(let value): ["-q:v", "\(value)"]
            case .bitRate(let value): ["-b:v", "\(value)"]
            }
        }
    }

    static func isEfficient(_ probe: Probe) -> Bool { ["hevc", "av1", "vp9", "vvc"].contains(probe.video?.codec_name) }

    /// The most the result's picture may take, in bits per second: half of the source's, or all of it when the source's codec
    /// is as efficient as the result's. Nil when the source does not say.
    static func ceiling(_ probe: Probe) -> Double? {
        probe.videoBitRate > 0 ? probe.videoBitRate * (isEfficient(probe) ? 1 : 0.5) : nil
    }

    /// `v1, hevc-vt80, <date>`, or `v1, hevc-vt-24600k, <date>` for an average bitrate.
    static func marker(_ recipe: Recipe) -> String {
        let name = switch recipe {
        case .quality(let value): "\(value)"
        case .bitRate(let value): "-\(value / 1000)k"
        }
        return "v1, hevc-vt\(name), \(Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)))"
    }

    /// Why a clip is already as small as the recipe would make it.
    static func copyReason(_ probe: Probe) -> CopyReason? {
        if probe.tags.keys.contains(where: { [markerKey, "com.apple.quicktime." + markerKey].contains($0.lowercased()) }) {
            return .alreadyCompressed
        }
        guard let video = probe.video, ["hevc", "av1"].contains(video.codec_name), let width = video.width, let height = video.height,
              video.fps > 0, probe.videoBitRate > 0 else { return nil }
        let bits = probe.videoBitRate / (Double(width * height) * video.fps)
        return bits < efficientBitsPerPixel ? .efficientAlready(bitsPerPixel: bits) : nil
    }
}

/// Why an export is the original itself, copied byte for byte, and not a compressed file.
public enum CopyReason: Codable, Equatable, Sendable {
    /// It carries the marker of an earlier compression, by Steady or by hoard-server.
    case alreadyCompressed
    /// HEVC or AV1 under 0.15 bits per pixel.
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
