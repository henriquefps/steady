import Foundation
import Testing
@testable import SteadyCore

@Suite(.serialized) struct SourceTests {
    let scratch: Scratch
    init() throws { scratch = try Scratch() }

    @Test func sonyCardShowsItsClipsNewestFirstWithoutTools() async throws {
        let card = try scratch.sonyCard(["C0001", "C0002"])
        let source = try Source(at: card), clips = try await source.clips()
        #expect(source.kind == .sony)
        #expect(clips.map(\.name) == ["C0002", "C0001"])
        let clip = try #require(clips.last)
        #expect(clip.duration == 3 && clip.width == 640 && clip.height == 360)
        #expect(clip.camera == Camera(make: "Sony", model: "ZV-E10"))
        #expect(clip.date == (try Date("2026-05-04T13:00:00Z", strategy: .iso8601)))
        #expect(clip.thumbnail?.lastPathComponent == "C0001T01.JPG")
    }

    /// Without an external microphone the clip and the WAV hold the same sound, and there is nothing to mix.
    @Test func pocketClipHasACameraSoundOnlyWithAnExternalMicrophone() async throws {
        let folder = try scratch.folder("card/DCIM/DJI_001")
        for (name, sound) in [("DJI_20260504100000_0001_D", "sine=d=1"),
                              ("DJI_20260504110000_0002_D", "sine=d=1[l];sine=f=700:d=1[r];[l][r]join=channel_layout=stereo"),
                              ("DJI_20260504120000_0003_D", "sine=d=1"),
                              ("DJI_20260504120000_0005_D", "sine=f=900:d=1,aformat=channel_layouts=stereo"),
                              ("DJI_20260504120000_0006_D", "sine=f=500:d=1,aformat=channel_layouts=stereo")] {
            try makeClip(folder.appending(path: name + ".MP4"), seconds: 1, sound: sound)
            try makeClip(folder.appending(path: name + ".LRF"), seconds: 1)
            // 0006 is the camera's own sound with equal channels: the WAV holds it too.
            let own = name.contains("0006") ? sound : "anoisesrc=d=1:seed=1,aformat=channel_layouts=stereo"
            if !name.contains("0003") { try ffmpeg("-f", "lavfi", "-i", own, folder.appending(path: name + ".WAV").path) }
        }
        try Data("not a video".utf8).write(to: folder.appending(path: "DJI_20260504130000_0004_D.MP4"))
        let source = try Source(at: scratch.url.appending(path: "card"))
        #expect(source.kind == .dji)
        let clips = try await source.clips()
        #expect(clips.count == 6)
        var known: [String: Clip] = [:]
        for await clip in Source.details(of: clips, tools: Machine.tools) { known[String(clip.name.suffix(6))] = clip }
        #expect(known.filter { $0.value.cameraSound != nil }.keys.sorted() == ["0001_D", "0005_D"])
        #expect(known.filter { !$0.value.isReadable }.keys.sorted() == ["0004_D"])
    }

    @Test func editsComeBackAfterARestartAndAtAnotherMountPath() async throws {
        let card = try scratch.sonyCard(), folder = scratch.url.appending(path: "edits")
        let edits = Edits(start: 1, end: 2, stabilize: true, cameraVolume: 0.4)
        try EditStore(folder: folder).save(edits, for: try #require(try await Source(at: card).clips().first))

        let elsewhere = scratch.url.appending(path: "Untitled 1")
        try FileManager.default.moveItem(at: card, to: elsewhere)
        let again = try #require(try await Source(at: elsewhere).clips().first)
        #expect(try EditStore(folder: folder).record(for: again).edits == edits)
    }

    @Test func savedEditsWinOverTheDefaultsAndTheExportIsRemembered() async throws {
        let clips = try await Source(at: scratch.sonyCard(["C0001", "C0002"])).clips(), out = try scratch.folder("out")
        let store = EditStore(folder: scratch.url.appending(path: "edits"))
        try store.save(Edits(compress: false), for: clips[0])
        #expect(try store.record(for: clips[0]).hasUnexportedEdits)
        // The default cut is empty, so only the clip with edits of its own can go out.
        let states = await Exporter(tools: Machine.tools).export(clips, defaults: Edits(start: 60), saved: store, to: out)
        guard case .exported = states[0] else { Issue.record("\(states[0])"); return }
        #expect(states[1] == .failed(.invalidCut))
        #expect(try store.record(for: clips[0]).exportedAt != nil)
        #expect(try !store.record(for: clips[0]).hasUnexportedEdits)
        #expect(try store.record(for: clips[1]).exportedAt == nil)
    }

    @Test func ffmpegWithoutVMAFDoesNotCount() async throws {
        let poor = scratch.url.appending(path: "ffmpeg")
        try "#!/bin/bash\necho ' V..... hevc_videotoolbox  HEVC'\n".write(to: poor, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: poor.path)
        #expect(await Tools.find(custom: [.ffmpeg: poor]).paths[.ffmpeg] != poor)
    }
}
