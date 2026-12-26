import Foundation

/// The recipe of ADR 0001: HEVC at the lowest quality that VMAF accepts.
enum Compression {
    static let markerKey = "dev.hfps.hoard.compressed"
    /// The encoder's real steps: a value between two of them makes the same file as one of them. Only 4K may go under 60.
    static func qualities(width: Int, height: Int) -> [Int] {
        (is4K(width: width, height: height) ? [51, 53, 55, 57] : []) + [60, 62, 64, 66, 68, 70, 72, 74]
    }
    static let vmafTarget = 93.0
    static let largestResult = 0.8
    static let efficientBitsPerPixel = 0.15

    /// The one place that chooses how a size is judged, the same as hoard-server's: above 2.7K the 4K model.
    static func vmafModel(width: Int, height: Int) -> String {
        is4K(width: width, height: height) ? "vmaf_4k_v0.6.1" : "vmaf_v0.6.1"
    }

    static func is4K(width: Int, height: Int) -> Bool { width * height > 2720 * 1530 }

    static func marker(quality: Int) -> String {
        "v1, hevc-vt\(quality), \(Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)))"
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

    /// What one step is worth in VMAF around the target, and how far off that can be, as measured on real clips.
    static let stepWorth = 0.78, stepError = 0.1

    /// From the scores measured so far, by step: the lowest step that reaches the target, and whether that is certain or
    /// which step to measure to make it so.
    static func choice(among count: Int, scores: [Int: Double]) -> (step: Int, measure: Int?) {
        func estimate(_ step: Int) -> (score: Double, error: Double) {
            guard let near = scores.min(by: { abs($0.key - step) < abs($1.key - step) }) else { return (0, .infinity) }
            return (near.value + Double(step - near.key) * stepWorth, Double(abs(step - near.key)) * stepError)
        }
        let best = (0..<count).first { estimate($0).score >= vmafTarget } ?? count - 1
        let isEnough = estimate(best), isShort = estimate(best - 1)
        if isEnough.error > 0, isEnough.score - vmafTarget < isEnough.error { return (best, best) }
        if best > 0, isShort.error > 0, vmafTarget - isShort.score < isShort.error { return (best, best - 1) }
        return (best, nil)
    }

    /// Five pieces of 1 s, spread over the picture; all of a very short one.
    static func pieces(of picture: Media) -> [Media] {
        guard picture.duration > 6 else { return [picture] }
        return (0..<5).map { index in
            Media(url: picture.url, start: picture.start + picture.duration * (Double(index) + 0.5) / 5 - 0.5, duration: 1)
        }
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

    /// The start of a filter graph: the pictures of the first `count` inputs, one after the other.
    static func joined(_ count: Int) -> String {
        count == 1 ? "[0:V:0]null" : (0..<count).map { "[\($0):V:0]" }.joined() + "concat=n=\(count)"
    }
}
