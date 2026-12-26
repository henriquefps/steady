import Foundation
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

    /// Long enough to be judged on samples, 10-bit and HLG so that nothing about the picture may be lost.
    @Test(.needsEncoder) func compressedFileKeepsQualityAndIdentity() async throws {
        let source = scratch.url.appending(path: "phone.mov")
        try ffmpeg("-f", "lavfi", "-i", "testsrc2=s=1280x720:r=30:d=20", "-f", "lavfi", "-i", "sine=d=20",
                   "-c:v", "libx265", "-preset", "ultrafast", "-crf", "6", "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1",
                   "-x265-params", "log-level=error:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc:range=limited",
                   "-colorspace", "bt2020nc", "-color_trc", "arib-std-b67", "-color_primaries", "bt2020", "-color_range", "tv",
                   "-c:a", "aac", "-metadata", "creation_time=2026-05-04T13:00:00Z", "-metadata", "make=Acme", "-metadata", "model=One",
                   "-metadata", "location=+10.0000+020.0000/", source.path)
        let recorded = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: recorded], ofItemAtPath: source.path)
        let (url, description) = try await export(Clip(at: source), Edits(), to: out)

        let full = try ffmpeg("-i", url.path, "-i", source.path, "-lavfi", "[0:v][1:v]libvmaf=n_threads=8", "-f", "null", "-")
        let vmaf = try #require(full.firstMatch(of: /VMAF score: ([\d.]+)/).flatMap { Double($0.1) })
        #expect(vmaf >= 93)
        #expect(description.vmafSampled == true)
        #expect(abs(try #require(description.vmaf) - vmaf) < 1)

        let made = try await probe(url), video = try #require(made.video)
        #expect(video.codec_tag_string == "hvc1")
        #expect(video.pix_fmt == "yuv420p10le")
        #expect(video.colour == ["tv", "bt2020nc", "arib-std-b67", "bt2020"])
        #expect(made.tags["creation_time"] == "2026-05-04T13:00:00.000000Z")
        #expect(made.tags["com.apple.quicktime.make"] == "Acme")
        #expect(made.tags["com.apple.quicktime.model"] == "One")
        #expect(made.tags["com.apple.quicktime.location.ISO6709"] == "+10.0000+020.0000/")
        #expect(made.tags["dev.hfps.hoard.compressed"]?.wholeMatch(of: /v1, hevc-vt\d\d, \d{4}-\d\d-\d\d/) != nil)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date == recorded)

        // What Steady compressed is left alone the next time.
        let other = try scratch.folder("again")
        let again = await Exporter(tools: Machine.tools).export([try Clip(at: url)], defaults: Edits(), to: other)
        #expect(again == [.skipped(.alreadyCompressed)])
        #expect(try names(in: other).isEmpty)
    }

    /// The Sony names itself only in the file next to the clip.
    @Test func cameraFromTheSidecarIsInTheExport() async throws {
        let clip = try #require(try await Source(at: scratch.sonyCard()).clips().first)
        let result = try await export(clip, Edits(compress: false), to: out)
        #expect(try Clip(at: result.url).name == "C0001")
        #expect(try await probe(result.url).tags["com.apple.quicktime.model"] == "ZV-E10")
        #expect(try names(in: out) == ["C0001.json", "C0001.mov"])
    }

    @Test func efficientVideoIsSkippedWithItsReason() async throws {
        let source = scratch.url.appending(path: "small.mp4")
        try ffmpeg("-f", "lavfi", "-i", "testsrc2=s=1280x720:r=30:d=2", "-c:v", "libx265", "-x265-params", "log-level=error", "-crf", "35", source.path)
        let state = await Exporter(tools: Machine.tools).export([try Clip(at: source)], defaults: Edits(), to: out)[0]
        guard case .skipped(.efficientAlready(let bits)) = state else { Issue.record("\(state)"); return }
        #expect(bits < 0.15)
        #expect(try names(in: out).isEmpty)
    }

    @Test(.needsEncoder) func videoThatWouldNotShrinkIsSkippedWithItsReason() async throws {
        let source = scratch.url.appending(path: "squeezed.mp4")
        try makeClip(source, seconds: 3, crf: 45)
        let state = await Exporter(tools: Machine.tools).export([try Clip(at: source)], defaults: Edits(), to: out)[0]
        guard case .skipped(.notSmaller(let ratio)) = state else { Issue.record("\(state)"); return }
        #expect(ratio > 0.8)
        #expect(try names(in: out).isEmpty)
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
        #expect(try await probe(compressed.url).audio.count == 1)
        #expect(try #require(compressed.description.vmaf) >= 93)
        #expect(abs(cut.description.duration - 3) < 0.04)
        #expect(cut.description.stabilized && cut.description.horizonLevelled)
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

    @Test(.needsClips) func alreadyCompressedRealClipIsSkipped() async throws {
        let clips = try await Source(at: realClips("already-compressed")).clips()
        for state in await Exporter(tools: Machine.tools).export(clips, defaults: Edits(), to: out) {
            guard case .skipped = state else { Issue.record("\(state)"); return }
        }
        #expect(!clips.isEmpty)
    }
}
