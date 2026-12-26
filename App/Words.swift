import Foundation
import SteadyCore

// The engine's states and errors in the user's language.

extension Double {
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
    /// "0:08 · 56 MB · 1080p"
    var facts: String {
        let short = width.flatMap { w in height.map { min(w, $0) } }
        let picture = short.map { $0 == 2160 ? "4K" : "\($0)p" }
        return [duration?.asClock, size.asSize, picture].compactMap(\.self).joined(separator: " · ")
    }
}

extension ExportStep {
    var words: String {
        switch self {
        case .stabilize: String(localized: "Stabilizing")
        case .mixAudio: String(localized: "Mixing the sound")
        case .compress: String(localized: "Compressing")
        case .measure: String(localized: "Checking the quality")
        case .write: String(localized: "Writing")
        }
    }
}

extension CopyReason {
    var words: String {
        switch self {
        case .alreadyCompressed: String(localized: "Already compressed")
        case .efficientAlready: String(localized: "Already small for its quality")
        case .notSmaller: String(localized: "Would not get smaller")
        }
    }
}

extension ExportQueue.Item {
    /// Why it failed, in one line.
    var problem: String? {
        guard case .failed(let error) = state else { return nil }
        if !FileManager.default.fileExists(atPath: clip.url.path) { return String(localized: "The camera or folder is not connected") }
        return switch error {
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

    /// The technical part, for a tooltip.
    var problemDetail: String? {
        switch state {
        case .failed(.toolFailed(_, let detail)), .failed(.badResult(let detail)): detail
        default: nil
        }
    }
}
