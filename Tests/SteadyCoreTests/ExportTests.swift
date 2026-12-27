import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import SteadyCore

@Suite(.serialized) struct ExportTests {
    let scratch: Scratch
    let out: URL
    init() throws {
        scratch = try Scratch()
        out = try scratch.folder("out")
    }

    /// A white flash and a beep, both at 2 s, must both be at 1 s after a cut from 1 s to 3 s.
    @Test(.needsEncoder, arguments: [true, false]) func trimKeepsPictureAndSoundTogether(compress: Bool) async throws {
        let source = scratch.url.appending(path: "flash.mov")
        try ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30000/1001:d=4,drawbox=c=white:t=fill:enable='between(t,2,2.3)'",
                   "-f", "lavfi", "-i", "sine=f=1000:d=4,volume=0:enable='not(between(t,2,2.3))'",
                   "-c:v", "libx264", "-crf", "12", "-pix_fmt", "yuv420p", "-c:a", "pcm_s16be", source.path)
        let result = try await export(Clip(at: source), Edits(start: 1, end: 3, compress: compress), to: out)

        let made = try await probe(result.url)
        #expect(abs(made.duration - 2) < 0.04)
        #expect(abs(Double(try #require(made.audio.first?.duration))! - 2) < 0.04)
        let flash = try ffmpeg("-i", result.url.path, "-vf", "signalstats,metadata=print:key=lavfi.signalstats.YMIN:file=-", "-an", "-f", "null", "-")
        var time = 0.0, flashAt: Double?
        for line in flash.split(separator: "\n") {
            if let match = line.firstMatch(of: /pts_time:([\d.]+)/) { time = Double(match.1)! }
            if flashAt == nil, let match = line.firstMatch(of: /YMIN=(\d+)/), Int(match.1)! > 200 { flashAt = time }
        }
        let sound = try ffmpeg("-i", result.url.path, "-af", "silencedetect=n=-40dB:d=0.3", "-vn", "-f", "null", "-")
        let beepAt = try #require(sound.firstMatch(of: /silence_end: ([\d.]+)/).flatMap { Double($0.1) })
        #expect(abs(try #require(flashAt) - 1) < 0.04)
        #expect(abs(beepAt - 1) < 0.04)
    }

    /// 10-bit and HLG, so that nothing about the picture may be lost.
    @Test(.needsEncoder) func compressedFileKeepsTheClipsIdentity() async throws {
        let source = scratch.url.appending(path: "phone.mov")
        try ffmpeg("-f", "lavfi", "-i", "testsrc2=s=1280x720:r=30:d=3", "-f", "lavfi", "-i", "sine=d=3",
                   "-c:v", "libx265", "-preset", "ultrafast", "-crf", "1", "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1",
                   "-x265-params", "log-level=error:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc:range=limited",
                   "-colorspace", "bt2020nc", "-color_trc", "arib-std-b67", "-color_primaries", "bt2020", "-color_range", "tv",
                   "-c:a", "aac", "-metadata", "creation_time=2026-05-04T13:00:00Z", "-metadata", "make=Acme", "-metadata", "model=One",
                   "-metadata", "location=+10.0000+020.0000/", source.path)
        let recorded = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: recorded], ofItemAtPath: source.path)
        let url = try await export(Clip(at: source), Edits(), to: out).url

        let made = try await probe(url), video = try #require(made.video)
        #expect(video.codec_tag_string == "hvc1")
        #expect(video.pix_fmt == "yuv420p10le")
        #expect(video.colour == ["tv", "bt2020nc", "arib-std-b67", "bt2020"])
        #expect(made.tags["creation_time"] == "2026-05-04T13:00:00.000000Z")
        #expect(made.tags["com.apple.quicktime.make"] == "Acme")
        #expect(made.tags["com.apple.quicktime.model"] == "One")
        #expect(made.tags["com.apple.quicktime.location.ISO6709"] == "+10.0000+020.0000/")
        #expect(made.tags["dev.hfps.hoard.compressed"]?.wholeMatch(of: /v1, hevc-vt80, \d{4}-\d\d-\d\d/) != nil)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date == recorded)

        // What Steady compressed is not compressed again.
        let again = try await export(Clip(at: url), Edits(), to: scratch.folder("again"))
        #expect(again.description.copied == .alreadyCompressed)
    }

    /// The Sony names itself only in the file next to the clip.
    @Test func cameraFromTheSidecarIsInTheExport() async throws {
        let clip = try #require(try await Source(at: scratch.sonyCard()).clips().first)
        let result = try await export(clip, Edits(compress: false), to: out)
        #expect(try Clip(at: result.url).name == "C0001")
        #expect(try await probe(result.url).tags["com.apple.quicktime.model"] == "ZV-E10")
        #expect(try names(in: out) == ["C0001.json", "C0001.mov"])
    }

    /// The selected clip is in the folder all the same: the original, with the reason in its description file.
    private func expectCopy(of source: URL, isReason: (CopyReason) -> Bool) async throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: source.path)
        let before = try snapshot(source.deletingLastPathComponent())
        let store = EditStore(folder: scratch.url.appending(path: "edits")), clip = try Clip(at: source)
        let state = await Exporter(tools: Machine.tools).export([clip], defaults: Edits(), saved: store, to: out)[0]
        guard case .exported(let url, let description) = state, let reason = description.copied else { Issue.record("\(state)"); return }
        #expect(isReason(reason), "\(reason)")
        #expect(!description.compressed && description.size == clip.size)
        #expect(url.lastPathComponent == source.lastPathComponent)
        // Same content and same date.
        #expect(try #require(snapshot(out)[source.lastPathComponent]) == #require(before[source.lastPathComponent]))
        #expect(try snapshot(source.deletingLastPathComponent()) == before)
        #expect(try String(contentsOf: out.appending(path: clip.name + ".json"), encoding: .utf8).contains("\"copied\""))
        #expect(try store.record(for: clip).exportedAt != nil)
    }

    @Test func markedVideoIsCopied() async throws {
        let source = try scratch.folder("source").appending(path: "A.MP4")
        try makeClip(source, seconds: 2, marked: true)
        try await expectCopy(of: source) { $0 == .alreadyCompressed }
    }

    @Test(arguments: [("libx265", "35"), ("libx264", "40")]) func efficientVideoIsCopied(codec: String, crf: String) async throws {
        let source = try scratch.folder("source").appending(path: "small.mkv")
        try ffmpeg("-f", "lavfi", "-i", "testsrc2=s=1280x720:r=30:d=2", "-c:v", codec, "-crf", crf, source.path)
        try await expectCopy(of: source) { if case .efficientAlready(let bits) = $0 { bits < 0.15 } else { false } }
    }

    @Test(.needsEncoder) func videoThatWouldNotShrinkIsCopied() async throws {
        let source = try scratch.folder("source").appending(path: "squeezed.mp4")
        try ffmpeg("-f", "lavfi", "-i", Self.detailed, "-c:v", "libx265", "-x265-params", "log-level=error", "-crf", "30", source.path)
        try await expectCopy(of: source) { if case .notSmaller(let ratio) = $0 { ratio > 0.8 } else { false } }
    }

    static let plain = "testsrc2=s=1280x720:r=30:d=3", detailed = plain + ",noise=alls=30:allf=t", grainy = plain + ",noise=alls=8:allf=t"

    /// Quality 80, unless its picture would take more than half of an H.264 source's bitrate, or all of an HEVC or small one's:
    /// then the file stays under that, cut or not.
    @Test(.needsEncoder, arguments: [
        (plain, "libx264", "1", nil, 0.5), (detailed, "libx264", "25", nil, 0.5), (detailed, "libx264", "25", 1, 0.5),
        (plain, "libx265", "1", 1, 1), (detailed, "libx265", "30", 1, 1), (grainy, "libx264", "30", 1, 1),
    ] as [(String, String, String, Double?, Double)])
    func qualityYieldsToTheSourcesBitRate(picture: String, codec: String, crf: String, start: Double?, share: Double) async throws {
        let source = scratch.url.appending(path: "a.mp4"), fits = picture == Self.plain
        try ffmpeg("-f", "lavfi", "-i", picture, "-c:v", codec, "-preset", "ultrafast", "-crf", crf, "-pix_fmt", "yuv420p", source.path)
        let result = try await export(Clip(at: source), Edits(start: start), to: out)
        let made = try await probe(result.url), before = try await probe(source).videoBitRate
        print("\(codec) \(Int(before / 1000)) kb/s to \(Int(made.videoBitRate / 1000))")
        #expect(made.videoBitRate <= before * share)
        // What the window promises.
        for await clip in Source.details(of: [try Clip(at: source)], tools: Machine.tools) {
            #expect(result.description.size <= (try #require(clip.largestSize(Edits(start: start)))))
        }
        #expect(result.description.quality == (fits ? 80 : nil))
        let marker = try #require(made.tags["dev.hfps.hoard.compressed"])
        #expect(marker.hasPrefix(fits ? "v1, hevc-vt80, " : "v1, hevc-vt-"))
        // Room left under the ceiling is quality lost.
        if !fits { #expect(made.videoBitRate > before * share * 0.85) }
    }

    /// One bar per clip, for one that needs a second pass too.
    @Test(.needsEncoder) func progressNeverGoesBack() async throws {
        let source = scratch.url.appending(path: "a.mp4"), seen = Mutex<[Double]>([])
        try ffmpeg("-f", "lavfi", "-i", "testsrc2=s=1280x720:r=30:d=12,noise=alls=30:allf=t", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "25", source.path)
        let states = await Exporter(tools: Machine.tools).export([try Clip(at: source)], defaults: Edits(), to: out) { _, state in
            if case .running(_, let fraction) = state { seen.withLock { $0.append(fraction) } }
        }
        guard case .exported(_, let description) = states[0] else { Issue.record("\(states)"); return }
        #expect(description.videoBitRate != nil)
        let fractions = seen.withLock { $0 }
        #expect(fractions == fractions.sorted())
        #expect(try #require(fractions.last) > 0.7 && fractions.last! <= 1)
    }

    @Test func cancelledCopyLeavesNothing() async throws {
        let source = scratch.url.appending(path: "A.MP4"), before = try workFolders(for: out)
        try makeClip(source, seconds: 2, marked: true)
        let states = await Task { [out] in
            await Exporter(tools: Machine.tools).export([try! Clip(at: source)], defaults: Edits(), to: out) { _, state in
                if case .running(.write, let fraction) = state, fraction > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }.value
        #expect(states == [.cancelled])
        #expect(try names(in: out).isEmpty)
        #expect(try workFolders(for: out) == before)
    }

    /// Held upright, a camera stores the picture vertical, or as usual with a mark that says to turn it.
    @Test(.needsEncoder, arguments: [("360x640", 0), ("640x360", 90), ("640x360", 270), ("640x360", 180)])
    func verticalAndTurnedClipsComeOutUpright(size: String, turn: Int) async throws {
        for (marked, edits) in [(false, Edits()), (false, Edits(start: 0.5)), (false, Edits(start: 0.5, compress: false)),
                                (false, Edits(compress: false)), (true, Edits())] {
            let source = scratch.url.appending(path: "a.mp4")
            try makeClip(source, seconds: 1.5, size: size, turn: turn, marked: marked)
            let result = try await export(Clip(at: source), edits, to: out)
            #expect((result.description.copied != nil) == marked)
            // FFmpeg turns both as a player does; pictures of different shapes cannot even be compared.
            let text = try ffmpeg("-i", result.url.path, "-ss", "\(edits.start ?? 0)", "-i", source.path,
                                  "-lavfi", "[0:v]setpts=PTS-STARTPTS[a];[1:v]setpts=PTS-STARTPTS[b];[a][b]psnr", "-frames:v", "10", "-f", "null", "-")
            let match = try #require(text.firstMatch(of: /average:(inf|[\d.]+)/))
            #expect(match.1 == "inf" || Double(match.1)! > 30, "\(size) turned \(turn), \(edits)")
        }
    }

    @Test(.needsEncoder) func sourceIsUntouchedByListingAndExports() async throws {
        let card = try scratch.sonyCard(["C0001", "C0002"])
        let before = try snapshot(card)
        let clips = try await Source(at: card).clips()
        for await _ in Source.details(of: clips, tools: Machine.tools) {}
        for edits in [Edits(), Edits(compress: false), Edits(start: 1), Edits(start: 1, compress: false)] {
            for state in await Exporter(tools: Machine.tools).export(clips, defaults: edits, to: out) {
                guard case .exported = state else { Issue.record("\(state)"); return }
            }
        }
        #expect(try snapshot(card) == before)
    }

    @Test func nothingIsWrittenToACameraOrTheClipsFolder() async throws {
        let card = try scratch.sonyCard()
        let onCard = try scratch.folder("card/exports")
        let loose = try scratch.folder("loose").appending(path: "a.mp4")
        try makeClip(loose, seconds: 1)
        let clip = try Clip(at: loose)
        for folder in [card, onCard, loose.deletingLastPathComponent()] {
            #expect(await Exporter(tools: Machine.tools).export([clip], defaults: Edits(compress: false), to: folder) == [.failed(.destinationIsSource)])
        }
    }

    @Test func existingFilesAreNeverReplaced() async throws {
        let clip = scratch.url.appending(path: "a.mp4")
        try makeClip(clip, seconds: 1)
        let mine = out.appending(path: "a.mov")
        try Data("mine".utf8).write(to: mine)
        let result = try await export(Clip(at: clip), Edits(compress: false), to: out)
        #expect(result.url.lastPathComponent == "a 2.mov")
        #expect(try Data(contentsOf: mine) == Data("mine".utf8))
    }

    /// The window shows the start handle's frame through the player's reader: the exported file has to begin with that one.
    @MainActor @Test(.needsEncoder, arguments: ["30", "30000/1001"]) func exportStartsAtTheFrameTheWindowShows(rate: String) async throws {
        let source = scratch.url.appending(path: "a.mp4")
        try ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=\(rate):d=4", "-c:v", "libx264", "-crf", "10", "-pix_fmt", "yuv420p", source.path)
        for await clip in Source.details(of: [try Clip(at: source)], tools: Machine.tools) {
            let fps = try #require(clip.frameRate), media = try await ClipMedia(of: clip)
            let frames = AVAssetImageGenerator(asset: media.clip)
            (frames.requestedTimeToleranceBefore, frames.requestedTimeToleranceAfter) = (.zero, .zero)
            for first in [1, 37, 100] {
                let result = try await export(clip, Edits(start: Double(first) / fps, end: Double(first + 5) / fps), to: out).url
                #expect(try await probe(result).video?.duration.flatMap(Double.init).map { Int(($0 * fps).rounded()) } == 5)
                let shown = scratch.url.appending(path: "shown.png")
                let image = try await frames.image(at: CMTime(seconds: (Double(first) + 0.5) / fps, preferredTimescale: 480_000)).image
                let file = try #require(CGImageDestinationCreateWithURL(shown as CFURL, "public.png" as CFString, 1, nil))
                CGImageDestinationAddImage(file, image, nil)
                #expect(CGImageDestinationFinalize(file))
                // Of the result's frames, its first is the one most like it.
                let text = try ffmpeg("-i", result.path, "-loop", "1", "-t", "1", "-i", shown.path, "-lavfi",
                                      "[0:v]format=gray[a];[1:v]format=gray[b];[a][b]psnr=f=-:shortest=1", "-frames:v", "5", "-f", "null", "-")
                let likeness = text.matches(of: /psnr_avg:([\d.]+)/).map { Double($0.1)! }
                #expect(likeness.count == 5 && likeness.max() == likeness[0], "\(likeness)")
            }
        }
    }

    @Test(.needsEncoder) func cancelledExportLeavesNothing() async throws {
        let clips = try await Source(at: scratch.sonyCard(["C0001", "C0002"], seconds: 14)).clips()
        let folder = out, before = try workFolders(for: out)
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let job = Task {
            await Exporter(tools: Machine.tools).export(clips, defaults: Edits(), to: folder) { _, state in
                if case .running(.compress, let fraction) = state, fraction > 0 { start.yield() }
            }
        }
        for await _ in started { break }
        job.cancel()
        #expect(await job.value == [.cancelled, .cancelled])
        #expect(try names(in: out).isEmpty)
        #expect(try workFolders(for: out) == before)
    }

    /// An FFmpeg that dies halfway through its file, for the first clip only.
    @Test func failedToolLeavesNothingAndTheNextClipGoesOn() async throws {
        let clips = try await Source(at: scratch.sonyCard(["C0001", "C0002"])).clips()
        let real = try #require(Machine.tools.paths[.ffmpeg]), fake = scratch.url.appending(path: "ffmpeg")
        try """
            #!/bin/bash
            case "$*" in *C0002.MP4*) for last; do :; done; echo half > "$last"; echo "disk trouble" >&2; exit 1;; esac
            exec '\(real.path)' "$@"
            """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        var tools = Machine.tools
        tools.paths[.ffmpeg] = fake
        let before = try workFolders(for: out)

        let states = await Exporter(tools: tools).export(clips, defaults: Edits(compress: false), to: out)
        #expect(states[0] == .failed(.toolFailed(.ffmpeg, detail: "disk trouble")))
        guard case .exported = states[1] else { Issue.record("\(states[1])"); return }
        #expect(try names(in: out) == ["C0001.json", "C0001.mov"])
        #expect(try workFolders(for: out) == before)
    }

    @Test func pauseHoldsTheNextClip() async throws {
        let clips = try await Source(at: scratch.sonyCard()).clips()
        let folder = out, exporter = Exporter(tools: Machine.tools)
        await exporter.pause()
        let job = Task { await exporter.export(clips, defaults: Edits(compress: false), to: folder) }
        try await Task.sleep(for: .seconds(1))
        #expect(try names(in: out).isEmpty)
        await exporter.resume()
        guard case .exported = await job.value[0] else { Issue.record("not exported after resuming"); return }
    }

    /// Gyroflow renders a clip without motion data unchanged and reports success.
    @Test func stabilizingWithoutMotionDataIsAnError() async throws {
        let clip = try #require(try await Source(at: scratch.sonyCard()).clips().first)
        let store = EditStore(folder: scratch.url.appending(path: "edits"))
        try store.save(Edits(stabilize: true), for: clip)
        #expect(await Exporter(tools: Machine.tools).export([clip], defaults: Edits(), saved: store, to: out) == [.failed(.noMotionData)])
    }

    // MARK: Real clips

    @Test(.needsEncoder, .needsGyroflow, .needsClips) func stabilizedSonyKeepsLevelsAndSound() async throws {
        let folder = try realClips("sony")
        let before = try snapshot(folder)
        let clip = try #require(try await Source(at: folder).clips().first)
        #expect(clip.camera == Camera(make: "Sony", model: "ZV-E10"))
        let compressed = try await export(clip, Edits(stabilize: true), to: out)
        let editable = try await export(clip, Edits(stabilize: true, compress: false), to: out)
        let cut = try await export(clip, Edits(start: 2, end: 5, stabilize: true, levelHorizon: true), to: out)
        #expect(try snapshot(folder) == before)

        for url in [compressed.url, editable.url] {
            var aligned = 0
            for (frame, zoom) in [(50, 1.35), (60, 1.35), (60, 1.15), (70, 1.35)] {
                guard let changes = try levelChanges(from: clip.url, to: url, frame: frame, zoom: zoom) else { continue }
                print("levels, frame \(frame) of the \(url.pathExtension): change per band \(changes)")
                aligned += 1
                #expect(changes.count >= 4)
                #expect(changes.allSatisfy { abs($0) <= 2 })
            }
            #expect(aligned >= 2)
        }
        // The sound of the file for editing is the recording, sample for sample.
        func sound(_ url: URL) throws -> Substring? {
            try ffmpeg("-v", "error", "-i", url.path, "-vn", "-c:a", "pcm_s16le", "-f", "md5", "-").firstMatch(of: /MD5=\w+/)?.0
        }
        #expect(try sound(editable.url) == sound(clip.url))
        // Stabilizing alone does not make the file bigger.
        let size = Double(editable.description.size) / Double(clip.size)
        print("stabilized without compression: \(size) of the original's size")
        #expect((0.8...1.1).contains(size))
        #expect(try await probe(compressed.url).audio.count == 1)
        #expect(try await probe(compressed.url).videoBitRate <= probe(clip.url).videoBitRate / 2)
        #expect(abs(cut.description.duration - 3) < 0.04)
        #expect(cut.description.stabilized && cut.description.horizonLevelled)
    }

    /// What the window shows before exporting: the same movement and crop, for the whole clip and for a cut one, which moves differently.
    @Test(.needsEncoder, .needsGyroflow, .needsClips) func stabilizedPreviewIsTheExportsPicture() async throws {
        let folder = try realClips("sony"), before = try snapshot(folder)
        let previews = Previews(folder: scratch.url.appending(path: "previews"), limit: 30_000_000)
        for clip in try await Source(at: folder).clips() {
            for await clip in Source.details(of: [clip], tools: Machine.tools) {
                for edits in [Edits(stabilize: true, compress: false), Edits(start: 2, end: 5, stabilize: true, levelHorizon: true, compress: false)] {
                    let preview = try await previews.file(of: clip, edits, tools: Machine.tools)
                    let result = try await export(clip, edits, to: out).url
                    let text = try ffmpeg("-i", preview.path, "-i", result.path, "-lavfi", "[0:v]scale=960:540[a];[1:v]scale=960:540[b];[a][b]psnr", "-frames:v", "90", "-f", "null", "-")
                    let match = try #require(text.firstMatch(of: /average:([\d.]+) min:([\d.]+)/))
                    print("preview against export: \(clip.height ?? 0)p, \(match.0)")
                    #expect(Double(match.2)! > 35)
                    #expect(try await probe(preview).duration == probe(result).duration)
                    let kept = scratch.url.appending(path: "previews")
                    #expect(try names(in: kept).map { try kept.appending(path: $0).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }.reduce(0, +) <= 30_000_000)
                }
            }
        }
        #expect(try snapshot(folder) == before)
    }

    @Test(.needsClips) func pocket3ClipHasACameraSoundAndKeepsItsCamera() async throws {
        let clip = try #require(try await Source(at: realClips("pocket3")).clips().first)
        #expect(clip.camera == Camera(make: "DJI", model: "Osmo Pocket 3"))
        var known: [Clip] = []
        for await clip in Source.details(of: [clip], tools: Machine.tools) { known.append(clip) }
        #expect(known.first?.cameraSound?.pathExtension == "WAV")
        #expect(known.first?.hasMotionData == false)
        let result = try await export(clip, Edits(compress: false), to: out)
        #expect(try await probe(result.url).tags["com.apple.quicktime.model"] == "Osmo Pocket 3")
    }

    @Test(.needsClips) func alreadyCompressedRealClipIsCopied() async throws {
        let clips = try await Source(at: realClips("already-compressed")).clips()
        for state in await Exporter(tools: Machine.tools).export(clips, defaults: Edits(), to: out) {
            guard case .exported(_, let description) = state, description.copied != nil else { Issue.record("\(state)"); return }
        }
        #expect(!clips.isEmpty)
    }
}
