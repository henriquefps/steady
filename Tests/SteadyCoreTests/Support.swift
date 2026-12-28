import CryptoKit
import Foundation
import Testing
import Vision
@testable import SteadyCore

/// What this machine can run. A test that needs what is missing is skipped, and says which.
enum Machine {
    /// What `Tools.find` finds, without waiting for a task: every test asks for this at once, and on a machine with few cores they
    /// would hold all the threads that task could run on.
    static let tools = Tools(paths: Dictionary(uniqueKeysWithValues: Tool.allCases.compactMap { tool in
        tool.usualPlaces.first { url in
            FileManager.default.isExecutableFile(atPath: url.path)
                && (tool != .ffmpeg || (try? run(url, ["-hide_banner", "-encoders"]))?.contains(" hevc_videotoolbox ") == true)
        }.map { (tool, $0) }
    }))
    static let encodes = (try? ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:d=0.2", "-c:v", "hevc_videotoolbox", "-q:v", "60", "-f", "null", "-")) != nil
    static let hasGyroflow = tools.paths[.gyroflow] != nil
    static let clips = ProcessInfo.processInfo.environment["STEADY_CLIPS_DIR"].map { URL(filePath: $0) }
}

extension Trait where Self == ConditionTrait {
    static var needsEncoder: Self { .enabled(if: Machine.encodes, "no hevc_videotoolbox encoder at work on this machine") }
    static var needsGyroflow: Self { .enabled(if: Machine.hasGyroflow, "Gyroflow is not installed") }
    static var needsClips: Self { .enabled(if: Machine.clips != nil, "STEADY_CLIPS_DIR is not set") }
}

func realClips(_ folder: String) throws -> URL { try #require(Machine.clips).appending(path: folder) }

struct Failed: Error { var output: String }

@discardableResult
func run(_ program: URL, _ arguments: [String]) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = program
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failed(output: output) }
    return output
}

@discardableResult
func ffmpeg(_ arguments: String...) throws -> String {
    try run(#require(Machine.tools.paths[.ffmpeg]), ["-y", "-nostdin", "-hide_banner"] + arguments)
}

func probe(_ url: URL) async throws -> Probe { try await Probe.read(url, Machine.tools) }

/// A folder that goes away with the test.
final class Scratch: Sendable {
    let url = FileManager.default.temporaryDirectory.appending(path: "steady-test-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func folder(_ path: String) throws -> URL {
        let folder = url.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A card as the ZV-E10 leaves it, with one clip per name.
    func sonyCard(_ names: [String] = ["C0001"], seconds: Double = 3) throws -> URL {
        let clips = try folder("card/PRIVATE/M4ROOT/CLIP"), thumbnails = try folder("card/PRIVATE/M4ROOT/THMBNL")
        for (index, name) in names.enumerated() {
            let clip = clips.appending(path: name + ".MP4")
            try makeClip(clip, seconds: seconds, minute: index)
            let time = String(format: "2026-05-04T10:%02d:00-03:00", index)
            try """
                <NonRealTimeMeta><Duration value="\(Int(seconds * 30))"/><CreationDate value="\(time)"/>
                <VideoFrame captureFps="30p" formatFps="30p"/><VideoLayout pixel="640" numOfVerticalLine="360"/>
                <Device manufacturer="Sony" modelName="ZV-E10" serialNo="0"/></NonRealTimeMeta>
                """.write(to: clips.appending(path: name + "M01.XML"), atomically: true, encoding: .utf8)
            try Data([0xFF, 0xD8]).write(to: thumbnails.appending(path: name + "T01.JPG"))
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: clip.path)
        }
        return url.appending(path: "card")
    }
}

/// H.264 at a camera's kind of bitrate, with a steady sound. `turn` is the mark that asks players to turn the picture;
/// `marked` is hoard's mark of a compressed file.
func makeClip(_ url: URL, seconds: Double, sound: String? = nil, size: String = "640x360", crf: Int = 10, minute: Int = 0,
              turn: Int = 0, marked: Bool = false) throws {
    let plain = turn == 0 && !marked ? url : url.deletingLastPathComponent().appending(path: "plain-\(UUID().uuidString)")
    try ffmpeg("-f", "lavfi", "-i", "testsrc2=s=\(size):r=30:d=\(seconds)", "-f", "lavfi", "-i", sound ?? "sine=d=\(seconds)",
               "-c:v", "libx264", "-preset", "veryfast", "-crf", "\(crf)", "-pix_fmt", "yuv420p", "-c:a", "aac",
               "-colorspace", "bt709", "-color_trc", "bt709", "-color_primaries", "bt709", "-color_range", "tv",
               "-metadata", "creation_time=2026-05-04T13:0\(minute):00Z", "-f", "mp4", plain.path)
    guard plain != url else { return }
    defer { try? FileManager.default.removeItem(at: plain) }
    let mark = marked ? ["-movflags", "use_metadata_tags", "-metadata", "dev.hfps.hoard.compressed=v1, hevc-vt60, 2026-05-04"] : []
    try run(#require(Machine.tools.paths[.ffmpeg]), ["-y", "-nostdin", "-v", "error", "-display_rotation:v", "\(turn)", "-i", plain.path,
                                                     "-c", "copy"] + mark + ["-f", "mp4", url.path])
}

/// An exFAT disk, as a camera's card is one, with copies of some files. It goes away with the test.
final class Disk {
    let url: URL
    private static let hdiutil = URL(filePath: "/usr/bin/hdiutil")

    init(holding files: [URL], in scratch: Scratch) throws {
        let image = scratch.url.appending(path: "disk-\(UUID().uuidString).dmg")
        url = image.deletingPathExtension()
        let size = try files.map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }.reduce(20_000_000, +)
        try run(Self.hdiutil, ["create", "-quiet", "-size", "\(size / 1_000_000 + 10)m", "-fs", "ExFAT", "-volname", "STEADYTEST", image.path])
        let attach = ["attach", "-quiet", "-nobrowse", "-mountpoint", url.path, image.path]
        try run(Self.hdiutil, attach)
        for file in files {
            let copy = url.appending(path: file.lastPathComponent)
            try FileManager.default.copyItem(at: file, to: copy)
            // The copy's own tags, which a camera's files do not have.
            try? FileManager.default.removeItem(at: url.appending(path: "._" + file.lastPathComponent))
        }
        // Mounted anew, or macOS remembers the tags just removed and does not write them again.
        try run(Self.hdiutil, ["detach", "-quiet", url.path])
        try run(Self.hdiutil, attach)
    }

    deinit { _ = try? run(Self.hdiutil, ["detach", "-quiet", "-force", url.path]) }
}

/// Every file under a folder: name, date and content. Listed by `find`, since Foundation leaves a card's `._` files out.
/// Not `.fseventsd`, which macOS keeps on every disk.
func snapshot(_ folder: URL) throws -> [String: String] {
    var files: [String: String] = [:]
    for line in try run(URL(filePath: "/usr/bin/find"), [folder.path, "-mindepth", "1", "-not", "-path", "*/.fseventsd*"]).split(separator: "\n") {
        let path = String(line.dropFirst(folder.path.count + 1)), url = folder.appending(path: path)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let content = attributes[.type] as? FileAttributeType == .typeRegular ? "\(SHA256.hash(data: try Data(contentsOf: url, options: .alwaysMapped)))" : ""
        files[path] = "\((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(content)"
    }
    return files
}

func names(in folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

/// The temporary folders this process's exports work in.
func workFolders(for folder: URL) throws -> Set<String> {
    let mine = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
    defer { try? FileManager.default.removeItem(at: mine) }
    return Set(try names(in: mine.deletingLastPathComponent())).subtracting([mine.lastPathComponent])
}

/// One export, and its result as a file.
@discardableResult
func export(_ clip: Clip, _ edits: Edits, to folder: URL) async throws -> (url: URL, description: ExportDescription) {
    let state = await Exporter(tools: Machine.tools).export([clip], defaults: edits, to: folder)[0]
    guard case .exported(let url, let description) = state else { throw Failed(output: "\(state)") }
    return (url, description)
}

/// How much a stabilized picture's levels differ from the source's, at the same points of the scene: the median change of
/// each band of levels, in 8-bit values. The frames are aligned first, since stabilizing zooms and turns them, starting from
/// `zoom`. Nil when they do not align, judged by correlation, which a change of levels does not affect.
func levelChanges(from source: URL, to result: URL, frame: Int, zoom: Double) throws -> [Double]? {
    let width = 960, height = 540
    func picture(_ url: URL, zoom: Double) throws -> [UInt8] {
        let raw = FileManager.default.temporaryDirectory.appending(path: "steady-test-\(UUID().uuidString).raw")
        defer { try? FileManager.default.removeItem(at: raw) }
        try ffmpeg("-i", url.path, "-vf", "select=eq(n\\,\(frame)),extractplanes=y,crop=iw/\(zoom):ih/\(zoom),scale=\(width):\(height):flags=area,gblur=sigma=2",
                   "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "gray", raw.path)
        return [UInt8](try Data(contentsOf: raw))
    }
    func image(_ pixels: [UInt8]) throws -> CGImage {
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider,
                                    decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
    let before = try picture(source, zoom: zoom), after = try picture(result, zoom: 1)
    let request = VNHomographicImageRegistrationRequest(targetedCGImage: try image(before))
    try VNImageRequestHandler(cgImage: try image(after)).perform([request])
    let warp = try #require(request.results?.first).warpTransform  // from `before` to `after`, origin at the bottom left
    var changes: [Int: [Double]] = [:], pairs: [(Double, Double)] = []
    for y in stride(from: 12, to: height - 12, by: 3) {
        for x in stride(from: 12, to: width - 12, by: 3) {
            let at = y * width + x, level = Int(before[at])
            // Only flat places: an edge says more about the alignment than about the levels.
            let around = [at - 8, at + 8, at - 8 * width, at + 8 * width].map { abs(Int(before[$0]) - level) }
            let point = warp * SIMD3(Float(x), Float(height - 1 - y), 1)
            let toX = Int((point.x / point.z).rounded()), toY = height - 1 - Int((point.y / point.z).rounded())
            guard around.max()! < 6, (0..<width).contains(toX), (0..<height).contains(toY) else { continue }
            pairs.append((Double(level), Double(after[toY * width + toX])))
            changes[level / 32, default: []].append(Double(after[toY * width + toX]) - Double(level))
        }
    }
    let count = Double(pairs.count), meanA = pairs.map(\.0).reduce(0, +) / count, meanB = pairs.map(\.1).reduce(0, +) / count
    let ab = pairs.map { ($0.0 - meanA) * ($0.1 - meanB) }.reduce(0, +)
    let aa = pairs.map { pow($0.0 - meanA, 2) }.reduce(0, +), bb = pairs.map { pow($0.1 - meanB, 2) }.reduce(0, +)
    guard ab / (aa * bb).squareRoot() > 0.995 else { return nil }
    return changes.filter { $0.value.count > 300 }.sorted { $0.key < $1.key }.map { $0.value.sorted()[$0.value.count / 2] }
}
