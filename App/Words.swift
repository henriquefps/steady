import Foundation
import SteadyCore

// The engine's states and errors in the user's language.

extension Double {
    /// As `asPreciseClock` shows it, so that what is worked out from times on screen adds up.
    var inTenths: Double { (self * 10).rounded() / 10 }

    /// 0:42.3, for places in a clip.
    var asPreciseClock: String {
        let time = Duration.seconds(inTenths)
        return time.formatted(.time(pattern: self >= 3600 ? .hourMinuteSecond(padHourToLength: 1, fractionalSecondsLength: 1)
            : .minuteSecond(padMinuteToLength: 1, fractionalSecondsLength: 1)))
    }

    /// 0:42, 1:02:07.
    var asClock: String {
        let time = Duration.seconds(rounded())
        return time.formatted(.time(pattern: self >= 3600 ? .hourMinuteSecond : .minuteSecond(padMinuteToLength: 1)))
    }
}

extension Int64 {
    var asSize: String { formatted(.byteCount(style: .file)) }
}

extension URL {
    /// "Trip · Day 1": the folder with the one it is in, which is what tells two "Day 1" apart.
    var folderName: String {
        let parent = deletingLastPathComponent().lastPathComponent
        return ["/", "Volumes", ""].contains(parent) ? lastPathComponent : "\(parent) · \(lastPathComponent)"
    }
}

extension Clip {
    /// "0:08.5 · 56 MB · 1080p"
    var facts: String {
        let short = width.flatMap { w in height.map { min(w, $0) } }
        let picture = short.map { lines in
            switch lines {
            case 2160: "4K"
            // The Pocket 3's own name for it.
            case 1512: String(localized: "2.7K")
            default: "\(lines)p"
            }
        }
        return [duration?.asPreciseClock, size.asSize, picture].compactMap(\.self).joined(separator: " · ")
    }
}

extension ExportStep {
    var words: String {
        switch self {
        case .stabilize: String(localized: "Stabilizing")
        case .mixAudio: String(localized: "Mixing the sound")
        case .compress: String(localized: "Compressing")
        case .write: String(localized: "Writing")
        }
    }
}

extension CopyReason {
    var words: String {
        switch self {
        case .alreadyCompressed: String(localized: "Already compressed")
        case .efficientAlready: String(localized: "Already small")
        case .notSmaller: String(localized: "Would not get smaller")
        }
    }
}

extension SteadyError {
    var words: String {
        switch self {
        case .missingTool(.gyroflow): String(localized: "Gyroflow is not installed")
        case .missingTool: String(localized: "FFmpeg is not installed")
        case .toolFailed(.gyroflow, _): String(localized: "Gyroflow could not stabilize it")
        case .toolFailed: String(localized: "FFmpeg could not export it")
        case .unreadableClip: String(localized: "This file cannot be read as a video")
        case .notAFolder: String(localized: "The destination folder is gone")
        case .destinationIsSource: String(localized: "The destination is where the original is")
        case .invalidCut: String(localized: "The cut leaves nothing")
        case .noMotionData: String(localized: "No motion data to stabilize it with")
        case .badResult: String(localized: "The result did not pass the check")
        case .fileProblem(let detail): detail
        }
    }
}

extension ExportQueue.Item {
    /// Why it failed, in one line.
    var problem: String? {
        guard case .failed(let error) = state else { return nil }
        return FileManager.default.fileExists(atPath: clip.url.path) ? error.words : String(localized: "The camera or folder is not connected")
    }

    /// The technical part, for a tooltip.
    var problemDetail: String? {
        switch state {
        case .failed(.toolFailed(_, let detail)), .failed(.badResult(let detail)): detail
        default: nil
        }
    }
}
