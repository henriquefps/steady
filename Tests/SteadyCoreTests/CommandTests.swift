import Foundation
import Testing
@testable import SteadyCore

private final class Here {}

/// The real `steady` binary, as a script would use it.
@Suite(.serialized) struct CommandTests {
    let scratch: Scratch
    let steady = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "steady")
    init() throws { scratch = try Scratch() }

    @Test func listsAndExportsACardAsJSON() throws {
        let card = try scratch.sonyCard(["C0001", "C0002"]), out = try scratch.folder("out")
        let list = try #require(JSONSerialization.jsonObject(with: Data(run(steady, ["list", card.path, "--json"]).utf8)) as? [[String: Any]])
        #expect(list.count == 2)
        #expect(list.first?["duration"] as? Double == 3)

        let text = try run(steady, ["export", card.path, "--to", out.path, "--no-compress", "--json"])
        let rows = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
        #expect(rows.compactMap { $0["result"] as? String } == ["exported", "exported"])
        #expect(try names(in: out) == ["C0001.json", "C0001.mov", "C0002.json", "C0002.mov"])
    }

    @Test(.needsEncoder) func compressesAClip() throws {
        let clip = scratch.url.appending(path: "a.mp4"), out = try scratch.folder("out")
        try makeClip(clip, seconds: 3)
        let text = try run(steady, ["export", clip.path, "--to", out.path, "--start", "1"])
        #expect(text.contains("trimmed, compressed at "))
        #expect(try names(in: out) == ["a.json", "a.mp4"])
    }

    @Test func saysWhyAClipWasCopied() throws {
        let clip = scratch.url.appending(path: "a.mp4"), out = try scratch.folder("out")
        try makeClip(clip, seconds: 1, marked: true)
        #expect(try run(steady, ["export", clip.path, "--to", out.path]).contains("copied  already compressed"))
        #expect(try names(in: out) == ["a.json", "a.mp4"])
    }

    @Test(.needsEncoder) func controlCLeavesNothing() throws {
        let clip = scratch.url.appending(path: "a.mp4"), out = try scratch.folder("out")
        try makeClip(clip, seconds: 90)
        let process = Process()
        process.executableURL = steady
        process.arguments = ["export", clip.path, "--to", out.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Not a task's sleep: the test could go on in another thread, and `waitUntilExit` can miss the end of a program started in this one.
        Thread.sleep(forTimeInterval: 1)
        process.interrupt()
        process.waitUntilExit()
        #expect(process.terminationStatus == 130)
        #expect(try names(in: out).isEmpty)
    }

    /// On a card's own file system, with tools that try to leave a file next to each one they are given. Gyroflow does it by
    /// opening the clip for writing: macOS then keeps a tag for it in a hidden `._` file.
    @Test(.needsEncoder) func nothingAppearsOnACard() throws {
        let pocket = try scratch.folder("pocket"), name = "DJI_20260504100000_0001_D"
        try makeClip(pocket.appending(path: name + ".MP4"), seconds: 3)
        try ffmpeg("-f", "lavfi", "-i", "anoisesrc=d=3:seed=1,aformat=channel_layouts=stereo", pocket.appending(path: name + ".WAV").path)
        let clip = try scratch.sonyCard().appending(path: "PRIVATE/M4ROOT/CLIP/C0001.MP4")
        let disk = try Disk(holding: [clip, pocket.appending(path: name + ".MP4"), pocket.appending(path: name + ".WAV")], in: scratch)
        try expectUnchanged(disk, options: [[], ["--no-compress"], ["--start", "1"], ["--start", "1", "--no-compress"], ["--camera", "0.5"]])
    }

    @Test(.needsEncoder, .needsGyroflow, .needsClips) func stabilizingLeavesNothingOnACard() throws {
        let clips = try FileManager.default.contentsOfDirectory(at: realClips("sony"), includingPropertiesForKeys: [.fileSizeKey])
        let clip = try #require(clips.filter { $0.pathExtension == "MP4" }.min {
            try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize! < $1.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        })
        try expectUnchanged(Disk(holding: [clip], in: scratch), options: [["--stabilize", "--no-compress"], ["--stabilize", "--start", "2", "--end", "4"]])
    }

    private func expectUnchanged(_ disk: Disk, options: [[String]]) throws {
        let out = try scratch.folder("out"), before = try snapshot(disk.url)
        var tools: [String] = []
        for (tool, path) in Machine.tools.paths {
            let untidy = try scratch.folder("untidy").appending(path: tool.rawValue)
            try """
                #!/bin/bash
                for file in "$@"; do [ -f "$file" ] && echo x > "$(dirname "$file")/._left"; done 2>/dev/null
                exec "\(path.path)" "$@"
                """.write(to: untidy, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: untidy.path)
            tools += ["--" + tool.rawValue, untidy.path]
        }
        try run(steady, ["list", disk.url.path] + tools)
        for option in options { try run(steady, ["export", disk.url.path, "--to", out.path] + option + tools) }
        #expect(try snapshot(disk.url) == before)
    }

    @Test func failsWithACodeWhenAClipFails() throws {
        let clip = scratch.url.appending(path: "a.mp4"), out = try scratch.folder("out")
        try Data("not a video".utf8).write(to: clip)
        #expect { try run(steady, ["export", clip.path, "--to", out.path]) } throws: {
            ($0 as? Failed)?.output.contains("a.mp4 cannot be read as a video") == true
        }
    }
}
