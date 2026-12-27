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
        #expect(text.contains("trimmed, compressed, VMAF 9"))
        #expect(try names(in: out) == ["a.json", "a.mp4"])
    }

    @Test func saysWhyAClipWasCopied() throws {
        let clip = scratch.url.appending(path: "a.mp4"), out = try scratch.folder("out")
        try makeClip(clip, seconds: 1, marked: true)
        #expect(try run(steady, ["export", clip.path, "--to", out.path]).contains("copied  already compressed"))
        #expect(try names(in: out) == ["a.json", "a.mp4"])
    }

    @Test(.needsEncoder) func controlCLeavesNothing() async throws {
        let clip = scratch.url.appending(path: "a.mp4"), out = try scratch.folder("out")
        try makeClip(clip, seconds: 90)
        let process = Process()
        process.executableURL = steady
        process.arguments = ["export", clip.path, "--to", out.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        try await Task.sleep(for: .seconds(1))
        process.interrupt()
        process.waitUntilExit()
        #expect(process.terminationStatus == 130)
        #expect(try names(in: out).isEmpty)
    }

    @Test func failsWithACodeWhenAClipFails() throws {
        let clip = scratch.url.appending(path: "a.mp4"), out = try scratch.folder("out")
        try Data("not a video".utf8).write(to: clip)
        #expect { try run(steady, ["export", clip.path, "--to", out.path]) } throws: {
            ($0 as? Failed)?.output.contains("a.mp4 cannot be read as a video") == true
        }
    }
}
