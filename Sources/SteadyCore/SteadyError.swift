import Foundation

/// What went wrong with a clip or a request. The window words these in the user's language; `description` is the
/// command's English.
public enum SteadyError: Error, Equatable, Sendable {
    case missingTool(Tool)
    case toolFailed(Tool, detail: String)
    case unreadableClip(String)
    case notAFolder(String)
    /// The chosen folder is on a camera or card, or is the clip's own folder.
    case destinationIsSource
    case invalidCut
    case noMotionData
    case audioMixUnavailable
    /// A tool said it succeeded and its file is not what was asked for.
    case badResult(String)
    case fileProblem(String)
}

extension SteadyError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .missingTool(let tool): "\(tool.rawValue) was not found. \(tool.installHint)"
        case .toolFailed(let tool, let detail): "\(tool.rawValue) failed: \(detail)"
        case .unreadableClip(let name): "\(name) cannot be read as a video"
        case .notAFolder(let path): "\(path) is not a folder"
        case .destinationIsSource: "the destination is on a camera or card, or is the clip's own folder"
        case .invalidCut: "the cut is outside the clip or empty"
        case .noMotionData: "the clip has no motion data to stabilize it with"
        case .audioMixUnavailable: "mixing the camera's sound is not available yet"
        case .badResult(let detail): "the result is not right: \(detail)"
        case .fileProblem(let detail): detail
        }
    }

    /// Any error as one of ours, so a clip's state can hold it.
    init(_ error: any Error) {
        self = error as? SteadyError ?? .fileProblem(error.localizedDescription)
    }
}
