import Foundation

/// The programs Steady runs. They are installed on the Mac, not shipped with Steady.
public enum Tool: String, CaseIterable, Codable, Sendable {
    case ffmpeg, ffprobe, gyroflow

    public var installHint: String {
        switch self {
        case .ffmpeg: "Install an FFmpeg with libvmaf and hevc_videotoolbox: brew install ffmpeg"
        case .ffprobe: "It comes with FFmpeg: brew install ffmpeg"
        case .gyroflow: "Install Gyroflow in Applications: https://gyroflow.xyz"
        }
    }

    /// An app started from Finder does not get the shell's PATH, so the usual places are listed here.
    var usualPlaces: [URL] {
        let folders = [URL.homeDirectory.appending(path: ".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
        let app = self == .gyroflow ? ["/Applications/Gyroflow.app/Contents/MacOS"] : []
        return (app + folders).map { URL(filePath: $0).appending(path: rawValue) }
    }
}

public struct Tools: Sendable {
    public var paths: [Tool: URL]
    /// The one folder a tool may write in; none by default.
    var workFolder: URL?

    /// Uses exactly these programs, without looking for others.
    public init(paths: [Tool: URL]) { self.paths = paths }

    /// Looks for each tool at the user's own path first, then in the usual places.
    public static func find(custom: [Tool: URL] = [:]) async -> Tools {
        var paths: [Tool: URL] = [:]
        for tool in Tool.allCases {
            for url in [custom[tool]].compactMap(\.self) + tool.usualPlaces where await isUsable(tool, at: url) {
                paths[tool] = url
                break
            }
        }
        return Tools(paths: paths)
    }

    public var missing: [Tool] { Tool.allCases.filter { paths[$0] == nil } }

    func url(_ tool: Tool) throws -> URL {
        guard let url = paths[tool] else { throw SteadyError.missingTool(tool) }
        return url
    }

    /// Runs a tool to its end and returns its output lines. The system stops it from writing anywhere but in `workFolder`,
    /// so that no program, in any version, can leave something on a camera. Without `sandbox-exec` nothing runs.
    @discardableResult
    func run(_ tool: Tool, _ arguments: [String], errors: Bool = true,
             onLine: @escaping @Sendable (String) -> Void = { _ in }) async throws -> [String] {
        let sandbox = URL(filePath: "/usr/bin/sandbox-exec")
        // The rules see real paths only: /private/tmp, not /tmp.
        let work = try workFolder?.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath ?? "/dev"
        let rules = "(version 1)(allow default)(deny file-write*)(allow file-write* (subpath \"/dev\") (subpath (param \"WORK\")))"
        let result = try await ToolRun(sandbox, ["-D", "WORK=" + work, "-p", rules, url(tool).path] + arguments, errors: errors, onLine: onLine).result()
        try Task.checkCancellation()
        guard result.status == 0 else {
            // ffmpeg's `key=value` progress says nothing about the failure.
            let said = result.lines.filter { $0.wholeMatch(of: /[a-z0-9_]+=.*/) == nil }.suffix(3)
            throw SteadyError.toolFailed(tool, detail: said.isEmpty ? "exit code \(result.status)" : said.joined(separator: " / "))
        }
        return result.lines
    }

    private static func isUsable(_ tool: Tool, at url: URL) async -> Bool {
        guard FileManager.default.isExecutableFile(atPath: url.path) else { return false }
        guard tool == .ffmpeg else { return true }
        func lists(_ what: String) async -> [String] { (try? await ToolRun(url, ["-hide_banner", what], errors: true) { _ in }.result().lines) ?? [] }
        let filters = await lists("-filters"), encoders = await lists("-encoders")
        return filters.contains { $0.contains(" libvmaf ") } && encoders.contains { $0.contains(" hevc_videotoolbox ") }
    }
}

/// One run of a program. Cancelling the task that waits for it stops the program.
private final class ToolRun: @unchecked Sendable {
    private let process = Process()
    private let pipe = Pipe()
    private let lock = NSLock()
    private var cancelled = false
    private let onLine: @Sendable (String) -> Void

    init(_ url: URL, _ arguments: [String], errors: Bool, onLine: @escaping @Sendable (String) -> Void) {
        process.executableURL = url
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = errors ? pipe : FileHandle.nullDevice
        self.onLine = onLine
    }

    func result() async throws -> (status: Int32, lines: [String]) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async { continuation.resume(with: Result { try self.runToEnd() }) }
            }
        } onCancel: {
            stop()
        }
    }

    private func runToEnd() throws -> (Int32, [String]) {
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try process.run()
        }
        var lines: [String] = [], rest = Data()
        func take(_ bytes: Data) {
            guard !bytes.isEmpty else { return }
            let line = String(decoding: bytes, as: UTF8.self)
            lines.append(line)
            onLine(line)
        }
        while case let data = pipe.fileHandleForReading.availableData, !data.isEmpty {
            rest.append(data)
            while let end = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                take(rest[..<end])
                rest = Data(rest[(end + 1)...])
            }
        }
        take(rest)
        process.waitUntilExit()
        return (process.terminationStatus, lines)
    }

    private func stop() {
        lock.withLock {
            cancelled = true
            guard process.isRunning else { return }
            process.terminate()
        }
        // A program that ignores the polite signal must not keep the queue waiting.
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [self] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}
