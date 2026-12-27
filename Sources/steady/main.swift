import Foundation
import SteadyCore

let usage = """
    Usage:
      steady cameras [--json]                      the cameras and cards connected now
      steady list <camera, card or folder> [--json]
      steady export <clip, camera or folder>... --to <folder> [options] [--json]
      steady tools [--json]                        the programs Steady runs, and where they are

    Export options, for clips without saved edits:
      --start <seconds>, --end <seconds>           keep only this part
      --stabilize                                  clips with motion data (Sony ZV-E10)
      --level-horizon                              with --stabilize
      --microphone <0 to 1>, --camera <0 to 1>     volumes, for clips with both recordings
      --add-camera-sound                           the same as --camera \(Edits.addedCameraVolume)
      --no-compress                                a high-quality file, for further editing
      --edits <folder>                             use the edits saved there, and record the exports in it

    Every command: --ffmpeg, --ffprobe, --gyroflow <path> use that program instead of looking for one.

    A clip that compressing would not make smaller is copied as it is ("copied", with the reason).
    An export never replaces a file and never writes to a camera, a card or the clip's own folder.
    Exit code: 0 done (copied clips included), 1 something failed, 2 wrong usage, 130 cancelled.
    """

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("steady: \(message)\n".utf8))
    exit(code)
}

/// One finished clip, as `--json` prints it.
struct Row: Encodable {
    var clip: String
    var result: String
    var file: String?
    var reason: String?
    var description: ExportDescription?

    init(_ clip: Clip, _ state: ExportState) {
        self.clip = clip.url.path
        switch state {
        case .exported(let url, let description):
            (result, file, self.description) = (description.copied == nil ? "exported" : "copied", url.path, description)
            reason = description.copied.map(Row.words)
        case .failed(let error): (result, reason) = ("failed", error.description)
        case .cancelled, .waiting, .running: result = "cancelled"
        }
    }

    static func words(_ reason: CopyReason) -> String {
        switch reason {
        case .alreadyCompressed: "already compressed"
        case .efficientAlready(let bits): "already below the recipe (\(String(format: "%.3f", bits)) bits per pixel)"
        case .notSmaller(let ratio): "compressing saves less than 20 % (result \(Int((ratio * 100).rounded())) % of the original)"
        }
    }

    var line: String {
        var parts = [URL(filePath: clip).lastPathComponent, result]
        if let reason { parts.append(reason) }
        if let description, let file {
            parts.append("\(bytes(description.originalSize)) to \(bytes(description.size))")
            let did = [description.cut.map { _ in "trimmed" }, description.stabilized ? "stabilized" : nil,
                       description.audioOffset.map { $0.isMeasured ? "mixed" : "mixed (offset not measured)" }, 
                       description.quality.map { "compressed at quality \($0)" }, description.videoBitRate.map { "compressed at \($0 / 1000) kb/s" }]
            parts.append(did.compactMap(\.self).joined(separator: ", "))
            parts.append(file)
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "  ")
    }
}

func bytes(_ count: Int64) -> String { count.formatted(.byteCount(style: .file)) }

func printJSON(_ value: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

var words: [String] = [], values: [String: String] = [:], flags: Set<String> = []
let valued: Set = ["--to", "--start", "--end", "--microphone", "--camera", "--edits", "--ffmpeg", "--ffprobe", "--gyroflow"]
let plain: Set = ["--json", "--stabilize", "--level-horizon", "--add-camera-sound", "--no-compress"]
var rest = CommandLine.arguments.dropFirst()
while let word = rest.popFirst() {
    if ["--help", "-h", "help"].contains(word) { print(usage); exit(0) }
    if plain.contains(word) {
        flags.insert(word)
    } else if valued.contains(word) {
        guard let value = rest.popFirst() else { fail("\(word) needs a value") }
        values[word] = value
    } else if word.hasPrefix("-") {
        fail("unknown option \(word)\n\n\(usage)")
    } else {
        words.append(word)
    }
}

@MainActor func number(_ option: String) -> Double? {
    guard let text = values[option] else { return nil }
    guard let value = Double(text), value.isFinite, value >= 0 else { fail("\(option) is not a number: \(text)") }
    return value
}

/// Clips with everything known about them, in the listing's order.
func clips(at path: String, _ tools: Tools) async throws -> [Clip] {
    let url = URL(filePath: path).absoluteURL
    let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    let found = isFile ? [try Clip(at: url)] : try await Source(at: url).clips()
    var known: [URL: Clip] = [:]
    for await clip in Source.details(of: found, tools: tools) { known[clip.url] = clip }
    return found.map { known[$0.url] ?? $0 }
}

guard let command = words.first else { fail(usage) }
words.removeFirst()
let json = flags.contains("--json")

do {
    if command == "cameras" {
        let cameras = Source.connected()
        if json { try printJSON(cameras) } else { for camera in cameras { print("\(camera.kind.rawValue)  \(camera.url.path)") } }
        exit(0)
    }

    guard ["tools", "list", "export"].contains(command) else { fail("unknown command \(command)\n\n\(usage)") }
    var custom: [Tool: URL] = [:]
    for tool in Tool.allCases {
        guard let path = values["--" + tool.rawValue] else { continue }
        custom[tool] = URL(filePath: path).absoluteURL
    }
    let tools = await Tools.find(custom: custom)
    for (tool, path) in custom where tools.paths[tool] != path { fail("\(path.path) is not a usable \(tool.rawValue). \(tool.installHint)") }

    switch command {
    case "tools":
        if json {
            try printJSON(Dictionary(uniqueKeysWithValues: Tool.allCases.map { ($0.rawValue, tools.paths[$0]?.path) }))
        } else {
            for tool in Tool.allCases { print("\(tool.rawValue)  \(tools.paths[tool]?.path ?? "missing. \(tool.installHint)")") }
        }
        exit(tools.missing.isEmpty ? 0 : 1)

    case "list":
        guard words.count == 1 else { fail("list takes one camera, card or folder") }
        if tools.paths[.ffprobe] == nil { throw SteadyError.missingTool(.ffprobe) }
        let found = try await clips(at: words[0], tools)
        if json { try printJSON(found); break }
        for clip in found {
            let columns: [String?] = [
                clip.name, clip.date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)),
                clip.isReadable ? clip.duration.map { String(format: "%.1f s", $0) } : "unreadable", bytes(clip.size),
                clip.width.map { "\($0)x\(clip.height ?? 0)" }, clip.camera.map { "\($0.make) \($0.model)" },
                clip.hasMotionData ? "motion data" : nil, clip.cameraSound.map { _ in "camera sound" }]
            print(columns.compactMap(\.self).joined(separator: "  "))
        }

    default:
        guard !words.isEmpty else { fail("export needs a clip, a camera or a folder") }
        guard let destination = values["--to"] else { fail("export needs --to <folder>") }
        let edits = Edits(
            start: number("--start"), end: number("--end"), stabilize: flags.contains("--stabilize"),
            levelHorizon: flags.contains("--level-horizon"), microphoneVolume: number("--microphone") ?? 1,
            cameraVolume: number("--camera") ?? (flags.contains("--add-camera-sound") ? Edits.addedCameraVolume : 0), compress: !flags.contains("--no-compress"))
        let needed: [Tool] = [.ffmpeg, .ffprobe] + (edits.stabilize ? [.gyroflow] : [])
        if let tool = needed.first(where: { tools.paths[$0] == nil }) { throw SteadyError.missingTool(tool) }
        var chosen: [Clip] = []
        for word in words { chosen += try await clips(at: word, tools) }
        let folder = URL(filePath: destination, directoryHint: .isDirectory).absoluteURL
        let store = values["--edits"].map { EditStore(folder: URL(filePath: $0).absoluteURL) }

        let isTerminal = isatty(STDERR_FILENO) == 1
        let list = chosen
        let job = Task {
            await Exporter(tools: tools).export(list, defaults: edits, saved: store, to: folder) { clip, state in
                switch state {
                case .waiting: break
                case .running(let step, let fraction):
                    if isTerminal { FileHandle.standardError.write(Data("\r\u{1B}[K\(clip.name)  \(step.rawValue) \(Int(fraction * 100)) %".utf8)) }
                default:
                    if isTerminal { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }
                    if !json { print(Row(clip, state).line) }
                }
            }
        }
        // Ctrl-C cancels the export, which removes its unfinished files, instead of leaving them behind.
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { job.cancel() }
            source.resume()
            return source
        }
        let states = await job.value
        withExtendedLifetime(signals) {}
        if json { try printJSON(zip(list, states).map { Row($0, $1) }) }
        if states.contains(.cancelled) { exit(130) }
        if states.contains(where: { if case .failed = $0 { true } else { false } }) { exit(1) }
    }
} catch {
    fail((error as? SteadyError)?.description ?? error.localizedDescription, code: 1)
}
