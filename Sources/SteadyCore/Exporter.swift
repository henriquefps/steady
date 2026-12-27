import CryptoKit
import Foundation
import Synchronization

public enum ExportStep: String, Codable, Sendable { case stabilize, mixAudio, compress, measure, write }

/// Where a clip is in an export.
public enum ExportState: Equatable, Sendable {
    case waiting
    /// `fraction` is of the whole clip, from 0 to 1, and never goes back. How many passes compressing takes is not known
    /// before, so it is an estimate that leaves room for one more.
    case running(ExportStep, fraction: Double)
    /// The clip is in the folder. `copied` in the description tells a compressed file from an untouched original.
    case exported(URL, ExportDescription)
    case failed(SteadyError)
    case cancelled
}

/// The small JSON file next to each result, for whoever edits next.
public struct ExportDescription: Codable, Equatable, Sendable {
    public struct Cut: Codable, Equatable, Sendable { public var start, end: Double }
    /// The original's file name.
    public var original: String
    public var camera: Camera?
    public var recorded: Date
    /// Of the result, in seconds.
    public var duration: Double
    /// The part of the original that was kept; absent when all of it was.
    public var cut: Cut?
    public var stabilized: Bool
    public var horizonLevelled: Bool
    public var audioMixed: Bool
    /// How the two recordings were aligned, when mixed. Not measured means a usual offset was used: listen for an echo.
    public var audioOffset: AudioOffset?
    public var compressed: Bool
    /// Set when compressing had nothing to gain: the file is the original, byte for byte, under its own extension.
    public var copied: CopyReason?
    /// The encoder's constant quality (60 to 74), when compressed.
    public var quality: Int?
    public var vmaf: Double?
    /// The model VMAF was measured with; scores of different models do not compare.
    public var vmafModel: String?
    /// VMAF was measured on every fifth frame, not on all of them.
    public var vmafSampled: Bool?
    public var originalSize: Int64
    public var size: Int64
}

/// Turns clips into new files in a folder, one clip at a time. To cancel, cancel the task that waits for `export`.
public actor Exporter {
    private let tools: Tools
    private var isBusy = false
    /// While paused, the clip being exported goes on to its end and the next one waits.
    public private(set) var isPaused = false

    public init(tools: Tools) { self.tools = tools }

    public func pause() { isPaused = true }
    public func resume() { isPaused = false }

    /// Exports each clip with its own saved edits, or with `defaults` when it has none. Defaults that do not apply to a
    /// clip (stabilizing one without motion data) are left out for it. A clip's error stays on that clip.
    ///
    /// A caller with a queue of its own reads the saved edits when a clip is asked for, and passes them as `defaults` with
    /// `asked`: whether they are the clip's own, and when. The store is then not asked for edits again.
    @discardableResult
    public func export(_ clips: [Clip], defaults: Edits, asked: (areOwn: Bool, at: Date)? = nil, saved store: EditStore? = nil, to folder: URL,
                       onChange: @escaping @Sendable (Clip, ExportState) -> Void = { _, _ in }) async -> [ExportState] {
        // Read now, so that later changes to a clip do not reach an export already asked for.
        let saved = clips.map { clip in Result { asked == nil ? try store?.record(for: clip).edits : nil } }
        for clip in clips { onChange(clip, .waiting) }
        var states: [ExportState] = []
        for (clip, own) in zip(clips, saved) {
            var state: ExportState
            do {
                while isBusy || isPaused { try await Task.sleep(for: .milliseconds(50)) }
                try Task.checkCancellation()
                isBusy = true
                defer { isBusy = false }
                let began = Date()
                let own = try own.get()
                let meter = Meter()
                var export = ClipExport(clip: clip, edits: own ?? defaults, isOwn: asked?.areOwn ?? (own != nil), store: store, folder: folder, tools: tools, meter: meter) {
                    onChange(clip, .running($0, fraction: meter.overall($1)))
                }
                state = try await export.run()
                if case .exported = state { try store?.markExported(clip, at: asked?.at ?? began) }
            } catch {
                state = Task.isCancelled ? .cancelled : .failed(SteadyError(error))
            }
            onChange(clip, state)
            states.append(state)
        }
        return states
    }
}

/// Turns the progress of each step into the clip's. A step takes its share of what is left, so one more pass than expected
/// slows the clip's progress down and never sets it back.
private final class Meter: Sendable {
    private let state = Mutex((start: 0.0, share: 0.0, reached: 0.0))

    /// The next step's weight, against the weight of what is expected to come after it.
    func next(_ weight: Double, before rest: Double) {
        state.withLock { state in
            state.start += state.share
            state.share = (1 - state.start) * weight / (weight + rest)
        }
    }

    func overall(_ fraction: Double) -> Double {
        state.withLock { state in
            state.reached = max(state.reached, state.start + state.share * fraction)
            return state.reached
        }
    }
}

/// The export of one clip. Every file it makes stays in a temporary folder until the result is checked.
private struct ClipExport {
    var clip: Clip
    let edits: Edits
    let isOwn: Bool
    let store: EditStore?
    let folder: URL
    var tools: Tools
    let meter: Meter
    /// How much of a step is done; `meter` makes it a share of the clip.
    let progress: @Sendable (ExportStep, Double) -> Void

    private struct Encoded {
        var url: URL
        var quality: Int?
        var vmaf: Double?
        var sampled: Bool?
    }

    mutating func run() async throws -> ExportState {
        guard try Source(at: folder).kind == .folder, !Source.isOnCamera(folder),
              folder.resolvingSymlinksInPath().standardizedFileURL != clip.url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        else { throw SteadyError.destinationIsSource }

        let source = try await Probe.read(clip.url, tools)
        await clip.add(source, tools)
        let stabilize = edits.stabilize && (clip.hasMotionData || isOwn)
        if stabilize, !clip.hasMotionData { throw SteadyError.noMotionData }
        let cameraSound = edits.mixesAudio ? clip.cameraSound : nil, mix = cameraSound != nil
        let cut = try cut(source)
        let onlyCompress = edits.compress && cut == nil && !stabilize && !mix

        // On the destination's disk, so that the finished file only has to be renamed into place.
        let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        defer { try? FileManager.default.removeItem(at: work) }
        tools.workFolder = work

        if onlyCompress, let reason = Compression.copyReason(source) { return try await copied(reason, source, in: work) }

        let whole = Media(url: clip.url, start: 0, duration: source.duration)
        let kept = cut ?? whole
        // In seconds of clip to go through, which is close enough to time.
        let last = kept.duration * (edits.compress ? 2 : 0.1)
        // The cut comes after the mix, which aligns the two whole recordings.
        var sound = kept, offset: AudioOffset?
        if let cameraSound {
            meter.next(kept.duration * 0.1, before: last + (stabilize ? kept.duration : 0))
            let measured = try await audioOffset(cameraSound)
            offset = measured
            sound.url = try await mixedSound(cameraSound, measured, source, in: work)
        }
        if stabilize { meter.next(kept.duration, before: last) }
        let picture = stabilize ? try await stabilized(kept, isCut: cut != nil, source, in: work) : kept

        let result: Encoded
        if edits.compress {
            let limit = onlyCompress ? Int64(Double(clip.size) * Compression.largestResult) : nil
            switch try await compressed(picture, sound, source, limit: limit, in: work) {
            case .success(let encoded): result = encoded
            case .failure(let tooBig): 
                return try await copied(.notSmaller(ratio: Double(tooBig.size) / Double(clip.size)), source, in: work)
            }
        } else {
            meter.next(1, before: 0)
            // For further editing: the picture as it is when no frame has to change, else close to it.
            let url = work.appending(path: ["av1", "vp9"].contains(source.video?.codec_name) ? "out.mp4" : "out.mov")
            try await encode([picture], sound, source, quality: cut != nil && !stabilize ? 85 : nil, to: url, step: .write)
            result = Encoded(url: url)
        }

        var tags = QuickTimeTags.carried(from: source, camera: clip.camera)
        if let quality = result.quality { tags[Compression.markerKey] = Compression.marker(quality: quality) }
        try QuickTimeTags.add(tags, to: result.url)
        let duration = try await check(result.url, against: source, tags: tags, duration: kept.duration, isMixed: mix)
        try keepDate(on: result.url)

        let description = ExportDescription(
            original: clip.url.lastPathComponent, camera: clip.camera, recorded: clip.date, duration: duration,
            cut: cut.map { .init(start: $0.start, end: $0.start + $0.duration) },
            stabilized: stabilize, horizonLevelled: stabilize && edits.levelHorizon, audioMixed: mix, audioOffset: offset,
            compressed: result.quality != nil, quality: result.quality, vmaf: result.vmaf,
            vmafModel: result.vmaf.map { _ in vmafModel(source) }, vmafSampled: result.sampled,
            originalSize: clip.size, size: try size(of: result.url))
        return .exported(try publish(result.url, description, in: work), description)
    }

    /// The part to keep, on frame boundaries, or nil for the whole clip.
    private func cut(_ source: Probe) throws -> Media? {
        let start = edits.start ?? 0, end = min(edits.end ?? source.duration, source.duration)
        guard start.isFinite, end.isFinite, start >= 0, start < end else { throw SteadyError.invalidCut }
        guard let fps = source.video?.fps, fps > 0 else { throw SteadyError.unreadableClip(clip.url.lastPathComponent) }
        let first = (start * fps - 0.01).rounded(.up), last = (end * fps - 0.01).rounded(.up)
        guard last > first else { throw SteadyError.invalidCut }
        if first == 0, last >= (source.duration * fps).rounded() { return nil }
        return Media(url: clip.url, start: first / fps, duration: (last - first) / fps)
    }

    // MARK: Steps

    /// The original itself, for a clip that compressing would not help.
    private func copied(_ reason: CopyReason, _ source: Probe, in work: URL) async throws -> ExportState {
        let url = work.appending(path: "copy").appendingPathExtension(clip.url.pathExtension)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw SteadyError.fileProblem("cannot write to the destination") }
        meter.next(1, before: 0)
        // By hand, since the system's copy neither reports progress nor stops when cancelled.
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        progress(.write, 0)
        let read = try digest(of: clip.url) { piece, done in
            try output.write(contentsOf: piece)
            progress(.write, min(1, Double(done) / Double(max(1, clip.size))))
        }
        try output.synchronize()
        guard try digest(of: url) == read else { throw SteadyError.badResult("the copy differs from the original") }
        let duration = try await Probe.read(url, tools).duration
        try keepDate(on: url)
        let description = ExportDescription(
            original: clip.url.lastPathComponent, camera: clip.camera, recorded: clip.date, duration: duration,
            stabilized: false, horizonLevelled: false, audioMixed: false, compressed: false, copied: reason,
            originalSize: clip.size, size: try size(of: url))
        return .exported(try publish(url, description, in: work), description)
    }

    private func digest(of url: URL, each: (Data, Int64) throws -> Void = { _, _ in }) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256(), done: Int64 = 0
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let piece = try file.read(upToCount: 8 << 20), !piece.isEmpty else { return false }
            hash.update(data: piece)
            done += Int64(piece.count)
            try each(piece, done)
            return true
        }) {}
        return hash.finalize()
    }

    private func keepDate(on url: URL) throws {
        let original = try FileManager.default.attributesOfItem(atPath: clip.url.path)
        try FileManager.default.setAttributes([.modificationDate: original[.modificationDate] ?? clip.date], ofItemAtPath: url.path)
    }

    private func audioOffset(_ cameraSound: URL) async throws -> AudioOffset {
        progress(.mixAudio, 0)
        if let known = try await store?.audioOffset(for: clip, tools: tools) { return known }
        return try await AudioOffset.measure(clip: clip.url, wav: cameraSound, tools: tools)
    }

    /// A stereo file with the whole clip's two recordings, aligned and mixed with the edits' volumes, on its timeline.
    /// Lossless, so that only the finished file's sound is encoded.
    private func mixedSound(_ cameraSound: URL, _ offset: AudioOffset, _ source: Probe, in work: URL) async throws -> URL {
        let url = work.appending(path: "mixed.mov")
        let mix = AudioMix(microphone: edits.microphoneVolume, camera: edits.cameraVolume, offset: offset)
        try await tools.run(.ffmpeg, [
            "-nostdin", "-v", "error", "-progress", "pipe:1", "-i", clip.url.path, "-i", cameraSound.path,
            "-filter_complex", mix.filter(clip: "0:a:0", wav: "1:a:0", output: "mix"),
            "-map", "[mix]", "-c:a", "pcm_s24le", url.path], onLine: report(.mixAudio, of: source.duration))
        return url
    }

    private func stabilized(_ kept: Media, isCut: Bool, _ source: Probe, in work: URL) async throws -> Media {
        // Without motion data Gyroflow still renders, and still says it succeeded.
        let motion = work.appending(path: "motion.json")
        try await tools.run(.gyroflow, [clip.url.path, "--export-metadata", "2:" + motion.path])
        let start = try FileHandle(forReadingFrom: motion).read(upToCount: 2000).map { String(decoding: $0, as: UTF8.self) } ?? ""
        guard start.contains("\"raw_imu\""), !(start.contains("\"raw_imu\": []") && start.contains("\"quaternions\": {}")) else {
            throw SteadyError.noMotionData
        }
        try FileManager.default.removeItem(at: motion)

        let url = work.appending(path: "stabilized.mp4")
        var output: [String: Any] = ["codec": "H.265/HEVC", "bitrate": 150, "use_gpu": true, "audio": false, "output_path": url.path]
        // Gyroflow leaves this one label out.
        if let transfer = source.video?.colour[2] { output["encoder_options"] = "-color_trc \(transfer)" }
        if source.video?.is10Bit == true { output["pixel_format"] = "P010LE" }
        var preset: [String: Any] = ["version": 2]
        if edits.levelHorizon { preset["stabilization"] = ["horizon_lock_amount": 100.0, "horizon_lock_roll": 0.0] }
        if isCut, let fps = source.video?.fps {
            // Its end is the last frame included; both ends half a frame early, away from rounding.
            preset["trim_ranges_ms"] = [[max(0, kept.start - 0.5 / fps) * 1000, (kept.start + kept.duration - 1.5 / fps) * 1000]]
        }
        progress(.stabilize, 0)
        try await tools.run(.gyroflow, [clip.url.path, "-f", "--stdout-progress", "--preset", json(preset), "-p", json(output)]) { [progress] line in
            if let match = line.firstMatch(of: /Rendering progress: .*\(([\d.]+)%\)/), let percent = Double(match.1) {
                progress(.stabilize, min(1, percent / 100))
            }
        }
        let made = try await Probe.read(url, tools)
        guard abs(made.duration - kept.duration) < 0.1 else {
            throw SteadyError.badResult("stabilized \(made.duration) s of \(kept.duration) s")
        }
        return Media(url: url, start: 0, duration: kept.duration)
    }

    private struct TooBig: Error { var size: Int64 }

    private func compressed(_ picture: Media, _ sound: Media, _ source: Probe, limit: Int64?, in work: URL) async throws -> Result<Encoded, TooBig> {
        let output = work.appending(path: "out.mp4")
        let width = source.video?.width ?? 0, height = source.video?.height ?? 0
        let is4K = Compression.is4K(width: width, height: height)
        let steps = Compression.qualities
        var at = 0
        // A long clip is judged on every fifth frame, which can be a little off.
        let every = picture.duration > 15 ? 5 : 1, target = Compression.vmafTarget + (every > 1 ? 0.15 : 0)
        let judging = picture.duration / Double(every), whole = picture.duration + judging
        // Encoding a whole 4K or long clip at each quality would take several times its duration: short pieces choose it.
        if is4K || picture.duration > 10 {
            let sample = work.appending(path: "sample.mp4"), pieces = Compression.pieces(of: picture)
            var scores: [Int: Double] = [:], next = is4K ? steps.firstIndex(of: 64) : at
            let length = pieces.map(\.duration).reduce(0, +)
            while let step = next {
                meter.next(length, before: length / 2 + whole)
                try await encode(pieces, nil, source, quality: steps[step], to: sample, step: .compress)
                meter.next(length / 2, before: whole)
                scores[step] = try await vmaf(sample, pieces, every: 2, source)
                (at, next) = Compression.choice(among: steps.count, scores: scores)
            }
        }
        while true {
            meter.next(picture.duration, before: judging + whole * 0.2)
            try await encode([picture], sound, source, quality: steps[at], to: output, step: .compress)
            // A higher quality would only be larger.
            if let limit, case let size = try size(of: output), size > limit { return .failure(TooBig(size: size)) }
            meter.next(judging, before: whole * 0.2)
            let score = try await vmaf(output, [picture], every: every, source)
            if score >= target || at == steps.count - 1 {
                return .success(Encoded(url: output, quality: steps[at], vmaf: score, sampled: every > 1))
            }
            at = min(steps.count - 1, at + max(1, Int(((target - score) / Compression.stepWorth).rounded())))
        }
    }

    /// Writes a picture, or pieces of one in a row, and its sound to a new file; without a quality the picture's stream
    /// is copied.
    private func encode(_ pictures: [Media], _ sound: Media?, _ source: Probe, quality: Int?, to url: URL, step: ExportStep) async throws {
        guard let video = source.video else { throw SteadyError.unreadableClip(clip.url.lastPathComponent) }
        var arguments = ["-y", "-nostdin", "-v", "error", "-progress", "pipe:1"] + pictures.flatMap(\.input)
        let separate = sound != nil && sound != pictures.first
        if separate, let sound { arguments += sound.input }
        if pictures.count > 1 { arguments += ["-filter_complex", Media.joined(pictures.count) + "[v]"] }
        arguments += ["-map", pictures.count > 1 ? "[v]" : "0:V:0", "-map_metadata:g", "-1", "-map_chapters", "-1"]
        if let quality {
            arguments += ["-c:v", "hevc_videotoolbox", "-q:v", "\(quality)", "-tag:v", "hvc1",
                          "-fps_mode", "passthrough", "-enc_time_base:v", "demux"]
            if video.is10Bit {
                arguments += ["-pix_fmt", "p010le", "-profile:v", "main10"]
            } else if video.pix_fmt?.contains("420") != true {
                arguments += ["-pix_fmt", "yuv420p"]
            }
            for (option, label) in zip(["-color_range", "-colorspace", "-color_trc", "-color_primaries"], video.colour) {
                if let label { arguments += [option, label] }
            }
        } else {
            arguments += ["-c:v", "copy"]
            if pictures.first?.url != clip.url || video.codec_name == "hevc" { arguments += ["-tag:v", "hvc1"] }
        }
        if let sound {
            arguments += ["-map", separate ? "1:a?" : "0:a?", "-c:a", "copy"]
            let copied = ["aac", "alac", "mp3", "ac3", "eac3"]
            let codecs = sound.url == clip.url ? source.audio.map { $0.codec_name ?? "" } : ["pcm_s24le"]
            for (index, codec) in codecs.enumerated() {
                let keeps = copied.contains(codec) || (url.pathExtension == "mov" && codec.hasPrefix("pcm_"))
                if !keeps { arguments += ["-c:a:\(index)", "aac", "-b:a:\(index)", "256k"] }
            }
        }
        if let date = source.tags["creation_time"] { arguments += ["-metadata", "creation_time=\(date)"] }
        progress(step, 0)
        try await tools.run(.ffmpeg, arguments + [url.path], onLine: report(step, of: pictures.map(\.duration).reduce(0, +)))
    }

    private func vmafModel(_ source: Probe) -> String {
        Compression.vmafModel(width: source.video?.width ?? 0, height: source.video?.height ?? 0)
    }

    /// The score of a file made from `references`, on every `every`th frame.
    private func vmaf(_ result: URL, _ references: [Media], every: Int, _ source: Probe) async throws -> Double {
        // Paired by order: both have the same frames, and rounded times would compare some with their neighbour.
        let same = "settb=1/30,setpts=N,format=\(source.video?.is10Bit == true ? "yuv420p10le" : "yuv420p|yuvj420p")"
        let graph = "\(Media.joined(references.count)),\(same)[b];[\(references.count):V:0]\(same)[a];[a][b]libvmaf=shortest=1"
            + ":n_threads=\(ProcessInfo.processInfo.activeProcessorCount):n_subsample=\(every):model=version=\(vmafModel(source))"
        progress(.measure, 0)
        let lines = try await tools.run(
            .ffmpeg, ["-nostdin", "-v", "info", "-nostats", "-progress", "pipe:1"] + references.flatMap(\.input)
                + ["-noautorotate", "-i", result.path, "-lavfi", graph, "-f", "null", "-"],
            onLine: report(.measure, of: references.map(\.duration).reduce(0, +)))
        guard let score = lines.lazy.compactMap({ $0.firstMatch(of: /VMAF score: ([\d.]+)/) }).first.flatMap({ Double($0.1) }) else {
            throw SteadyError.toolFailed(.ffmpeg, detail: "no VMAF score")
        }
        return score
    }

    /// Reads the finished file back and compares it with what was asked for; returns its duration.
    private func check(_ url: URL, against source: Probe, tags: [String: String], duration: Double, isMixed: Bool) async throws -> Double {
        let made = try await Probe.read(url, tools)
        guard let video = made.video, let original = source.video else { throw SteadyError.badResult("no picture") }
        guard video.shownSize == original.shownSize else { throw SteadyError.badResult("the picture's shape changed") }
        guard abs(made.duration - duration) < 0.2 else { throw SteadyError.badResult("\(made.duration) s instead of \(duration) s") }
        guard made.audio.count == (isMixed ? 1 : source.audio.count) else { throw SteadyError.badResult("sound is missing") }
        for (audio, before) in zip(made.audio, source.audio) {
            // A recording's sound may itself be shorter than its picture.
            let missing = max(0, source.duration - (Double(before.duration ?? "") ?? source.duration))
            guard let length = Double(audio.duration ?? ""), length > duration - missing - 0.2, length < duration + 0.2 else {
                throw SteadyError.badResult("the sound's length does not match the picture's")
            }
        }
        guard video.is10Bit == original.is10Bit else { throw SteadyError.badResult("the bit depth changed") }
        for (after, before) in zip(video.colour, original.colour) where before != nil && after != before {
            throw SteadyError.badResult("a colour label changed from \(before ?? "") to \(after ?? "nothing")")
        }
        guard tags.allSatisfy({ made.tags[$0.key] == $0.value }) else { throw SteadyError.badResult("the metadata was not kept") }
        return made.duration
    }

    /// Moves the checked file and its description to the destination, under a name nothing there has.
    private func publish(_ result: URL, _ description: ExportDescription, in work: URL) throws -> URL {
        try Task.checkCancellation()
        let files = FileManager.default
        var name = clip.name, number = 1
        while ["mp4", "mov", "json", result.pathExtension].contains(where: { files.fileExists(atPath: folder.appending(path: "\(name).\($0)").path) }) {
            number += 1
            name = "\(clip.name) \(number)"
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let note = work.appending(path: "description.json")
        try encoder.encode(description).write(to: note)

        let final = folder.appending(path: "\(name).\(result.pathExtension)")
        // Neither move replaces a file that appeared in the meantime: both fail instead.
        try files.moveItem(at: result, to: final)
        do {
            try files.moveItem(at: note, to: folder.appending(path: "\(name).json"))
        } catch {
            try? files.removeItem(at: final)
            throw error
        }
        return final
    }

    private func report(_ step: ExportStep, of duration: Double) -> @Sendable (String) -> Void {
        { [progress] line in
            if let match = line.wholeMatch(of: /out_time_us=(\d+)/), let time = Double(match.1), duration > 0 {
                progress(step, min(1, time / 1_000_000 / duration))
            }
        }
    }

    private func size(of url: URL) throws -> Int64 {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func json(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes), as: UTF8.self)
    }
}
