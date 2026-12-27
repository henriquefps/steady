import Accelerate
import AVFoundation
import Foundation
import Testing
@testable import SteadyCore

@Suite struct AudioMixOffsetTests {
    @Test(arguments: [-200.0, -120, -43, 0, 20, 64, 137, 200], [15.0, 0, -12])
    func findsTheOffsetOrSaysItCannot(milliseconds: Double, signalToNoise: Double) async throws {
        let folder = try Scratch()
        let pair = Sounds.pair(
            seconds: 12, offset: milliseconds / 1000, signalToNoise: signalToNoise, seed: UInt64(milliseconds + 900))
        let offset = try await folder.measure(pair)
        if signalToNoise >= 0 { #expect(offset.isMeasured) }
        if offset.isMeasured {
            #expect(abs(offset.start * 1000 - milliseconds) < 1)
            #expect(offset.drift == 0)
        } else {
            #expect(offset == .fallback)
        }
    }

    enum Hopeless: CaseIterable { case unrelated, wind, silentMicrophone, hum, veryShort }

    @Test(arguments: Hopeless.allCases)
    func fallsBackWhenTheSoundsCannotTell(_ what: Hopeless) async throws {
        var random = Random(seed: 5)
        let count = 12 * Sounds.rate
        let noise = { (count: Int, level: Float) in (0..<count).map { _ in random.noise() * level } }
        let pair: Sounds.Pair =
            switch what {
            case .unrelated: (Sounds.speech(seconds: 12, seed: 1), Sounds.speech(seconds: 12, seed: 2))
            case .wind: (noise(count, 0.3), noise(count, 0.3))
            case .silentMicrophone: ([Float](repeating: 0, count: count), Sounds.speech(seconds: 12, seed: 1))
            case .hum: (Sounds.hum(count, late: 64), Sounds.hum(count, late: 0))
            case .veryShort: (noise(300, 0.3), noise(300, 0.3))
            }
        #expect(try await Scratch().measure(pair) == .fallback)
    }

    @Test func followsAnOffsetThatDrifts() async throws {
        let pair = Sounds.pair(seconds: 240, offset: 0.070, drift: -40e-6, signalToNoise: 10, seed: 3)
        let offset = try await Scratch().measure(pair)
        #expect(offset.isMeasured)
        #expect(abs(offset.at(0) - 0.070) < 0.001)
        #expect(abs(offset.at(240) - 0.0604) < 0.001)
    }

    @Test(.needsClips) func measuresTheRealClip() async throws {
        let files = try FileManager.default.contentsOfDirectory(at: realClips("pocket3"), includingPropertiesForKeys: nil)
        let offset = try await AudioOffset.measure(
            clip: #require(files.first { $0.pathExtension == "MP4" }),
            wav: #require(files.first { $0.pathExtension == "WAV" }), tools: Machine.tools)
        #expect(offset.isMeasured)
        #expect(abs(offset.start - 0.0698) < 0.001)
    }
}

@Suite struct AudioMixOutputTests {
    /// Clicks both microphones hear. An echo would be a second click after each one.
    @Test(arguments: [(0.0698, 0.0), (-0.050, 0.0), (0.0745, -100e-6)])
    func bothSoundsLandTogetherAndNothingClips(start: Double, drift: Double) throws {
        let offset = AudioOffset(start: start, drift: drift, isMeasured: true)
        let events = Array(stride(from: 1.0, to: 60, by: 1.5))
        let folder = try Scratch()
        try folder.write(Sounds.clicks(at: events, seconds: 62), to: "clip.wav", rate: 48_000)
        try folder.write(Sounds.clicks(at: events.map { $0 - offset.at($0) }, seconds: 62), to: "camera.wav", rate: 48_000)

        let clicks = { (microphone: Double, camera: Double) in
            Sounds.onsets(in: try folder.mix(.init(microphone: microphone, camera: camera, offset: offset)))
        }
        let alone = (try clicks(1, 0), try clicks(0, 1))
        #expect(alone.0.count == events.count)
        #expect(alone.1.count == events.count)
        for (microphone, camera) in zip(alone.0, alone.1) { #expect(abs(microphone - camera) < 0.0005) }

        // Two full-scale sounds on top of each other, as the exported AAC.
        let mixed = try folder.mix(.init(microphone: 1, camera: 1, offset: offset), as: "m4a")
        #expect(Sounds.onsets(in: mixed).count == events.count)
        #expect(mixed.map(abs).max()! < 1)
        #expect(mixed.map(abs).max()! > 0.7)
    }

    @Test func oneVolumeAtZeroLeavesTheOtherUntouched() throws {
        let folder = try Scratch()
        let speech = (Sounds.speech(seconds: 3, seed: 1), Sounds.speech(seconds: 3, seed: 2))
        try folder.write(speech.0, to: "clip.wav", rate: 48_000)
        try folder.write(speech.1, to: "camera.wav", rate: 48_000)
        let offset = AudioOffset(start: 0.070, isMeasured: true)

        let microphone = try folder.mix(.init(microphone: 1, camera: 0, offset: offset))
        let isMicrophone = microphone == speech.0
        #expect(isMicrophone)
        let camera = try folder.mix(.init(microphone: 0, camera: 1, offset: offset))
        let isCamera = camera == [Float](repeating: 0, count: 3360) + speech.1.dropLast(3360)
        #expect(isCamera)
    }
}

/// Through `Exporter`, on a generated Pocket 3 clip.
@Suite(.serialized) struct AudioMixExportTests {
    let scratch: Scratch
    let out: URL
    init() throws {
        scratch = try Scratch()
        out = try scratch.folder("out")
    }

    /// Clicks both microphones hear, over a voice. The cut starts at 2 s.
    @MainActor @Test(.needsEncoder) func bothSoundsLandTogetherInACutExport() async throws {
        let events = [1.0, 2.5, 4, 5.5, 7, 8.5], offset = 0.064
        func sound(late: Double) -> [Float] {
            let voice = Sounds.speech(seconds: 11, seed: 4), first = 8_000 + Int(offset * 16_000) - Int(late * 16_000)
            var sound = Sounds.clicks(at: events.map { $0 - offset + late }, seconds: 10).map { $0 * 0.8 }
            for i in sound.indices { sound[i] += 0.2 * voice[first + i / 3] }
            return sound
        }
        let clip = try await scratch.pocket3(sound(late: offset), sound(late: 0), rate: 48_000)
        let card = scratch.file("card"), before = try snapshot(card)
        let store = EditStore(folder: scratch.file("edits"))

        // The camera alone shows that its sound is there and in its place; together, an echo would be more clicks.
        for (microphone, camera, compress) in [(0.0, 1.0, true), (1, 1, true), (1, 1, false)] {
            let edits = Edits(start: 2, end: 8, microphoneVolume: microphone, cameraVolume: camera, compress: compress)
            let state = await Exporter(tools: Machine.tools).export([clip], defaults: edits, saved: store, to: out)[0]
            guard case .exported(let url, let description) = state else { Issue.record("\(state)"); return }
            let sound = try scratch.samples(of: url), clicks = Sounds.onsets(in: sound)
            #expect(clicks.count == 4)
            for (click, expected) in zip(clicks, [0.5, 2, 3.5, 5]) { #expect(abs(click - expected) < 0.001) }
            #expect(sound.map(abs).max()! < 1)
            #expect(description.audioMixed)
            #expect(description.audioOffset?.isMeasured == true)
            #expect(try await probe(url).audio.map(\.codec_name) == [compress ? "aac" : "pcm_s24le"])
        }
        #expect(try snapshot(card) == before)

        // What the window plays, read as the player mixes it: every click where the export has it.
        let known2 = try #require(try await store.audioOffset(for: clip, tools: Tools(paths: [:])))
        let live = try await ClipMedia(of: clip, offset: known2)
        for (microphone, camera) in [(1.0, 0.0), (0, 1), (1, 1)] {
            let clicks = Sounds.onsets(in: try await live.sound(Edits(microphoneVolume: microphone, cameraVolume: camera)))
            print("live clicks, microphone \(microphone), camera \(camera): \(clicks)")
            #expect(clicks.count == events.count)
            for (click, expected) in zip(clicks, events) { #expect(abs(click - expected) < 0.001) }
        }

        // Known from now on: asking again needs no tool.
        let known = try #require(try await store.audioOffset(for: clip, tools: Tools(paths: [:])))
        #expect(abs(known.start - offset) < 0.001)
        try store.save(nil, for: clip)
        #expect(try store.record(for: clip).audioOffset == known)
    }

    /// What the window plays and what the export writes are the same sound: no delay, and no louder or quieter.
    @MainActor @Test(.needsClips) func theWindowPlaysTheRealClipAsItsExport() async throws {
        for await clip in Source.details(of: try await Source(at: realClips("pocket3")).clips(), tools: Machine.tools) { try await expectSameSound(clip) }
    }

    /// The camera does not declare its AAC's start delay, which each program then takes its own way.
    @MainActor @Test(arguments: [true, false]) func theWindowPlaysAClipAsItsExport(declaresDelay: Bool) async throws {
        let pair = Sounds.pair(seconds: 8, offset: 0.064, signalToNoise: 20, seed: 7)
        try await expectSameSound(try await scratch.pocket3(pair.microphone, pair.camera, rate: Sounds.rate, declaresDelay: declaresDelay))
    }

    @MainActor private func expectSameSound(_ clip: Clip) async throws {
        let store = EditStore(folder: scratch.file("edits"))
        let offset = try #require(try await store.audioOffset(for: clip, tools: Machine.tools)), media = try await ClipMedia(of: clip, offset: offset)
        for (microphone, camera) in [(1.0, 0.35), (0, 1)] {
            let edits = Edits(microphoneVolume: microphone, cameraVolume: camera, compress: false)
            let state = await Exporter(tools: Machine.tools).export([clip], defaults: edits, saved: store, to: out)[0]
            guard case .exported(let url, _) = state else { Issue.record("\(state)"); return }
            let live = try await media.sound(edits), file = try scratch.samples(of: url), first = 96_000, count = 96_000
            func difference(late: Int) -> Float {
                vDSP.rootMeanSquare(vDSP.subtract(live[first + late..<first + late + count], file[first..<first + count]))
            }
            let best = (-240...240).min { difference(late: $0) < difference(late: $1) }!
            let level = vDSP.rootMeanSquare(live[first..<first + count]) / vDSP.rootMeanSquare(file[first..<first + count])
            print("live against export, microphone \(microphone), camera \(camera): \(best) samples late, level \(level), what is left \(difference(late: best) / vDSP.rootMeanSquare(file[first..<first + count]))")
            #expect(abs(best) <= 2)
            #expect(abs(level - 1) < 0.02)
        }
    }

    @Test func anOffsetThatCannotBeMeasuredIsSaidInTheDescription() async throws {
        let clip = try await scratch.pocket3(Sounds.speech(seconds: 6, seed: 1), Sounds.speech(seconds: 6, seed: 2), rate: Sounds.rate)
        let result = try await export(clip, Edits(cameraVolume: 0.35, compress: false), to: out)
        #expect(result.description.audioOffset == .fallback)
    }

    @Test func withoutTheCamerasSoundTheMicrophoneIsCopied() async throws {
        let clip = try await scratch.pocket3(Sounds.speech(seconds: 3, seed: 1), Sounds.speech(seconds: 3, seed: 2), rate: Sounds.rate)
        let result = try await export(clip, Edits(compress: false), to: out)
        func stream(_ url: URL) throws -> Substring? {
            try ffmpeg("-v", "error", "-i", url.path, "-vn", "-c:a", "copy", "-f", "md5", "-").firstMatch(of: /MD5=\w+/)?.0
        }
        #expect(try stream(result.url) == stream(clip.url))
        #expect(!result.description.audioMixed && result.description.audioOffset == nil)
    }
}

extension ClipMedia {
    /// The left channel of what a player would play, at 48 kHz.
    func sound(_ edits: Edits) async throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: try await asset.loadTracks(withMediaType: .audio), audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        output.audioMix = mix(edits)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failed(output: "cannot read the mix") }
        var sound: [Float] = []
        while let piece = output.copyNextSampleBuffer() {
            let bytes = try piece.dataBuffer?.dataBytes() ?? Data()
            bytes.withUnsafeBytes { samples in
                let floats = samples.bindMemory(to: Float.self)
                sound += stride(from: 0, to: floats.count, by: 2).map { floats[$0] }
            }
        }
        return sound
    }
}

// MARK: - Generated sounds

private extension Scratch {
    func measure(_ pair: Sounds.Pair) async throws -> AudioOffset {
        try write(pair.microphone, to: "clip.wav", rate: Sounds.rate)
        try write(pair.camera, to: "camera.wav", rate: Sounds.rate)
        return try await AudioOffset.measure(clip: file("clip.wav"), wav: file("camera.wav"), tools: Machine.tools)
    }

    func file(_ name: String) -> URL { url.appending(path: name) }

    func write(_ samples: [Float], to name: String, rate: Int) throws {
        try samples.withUnsafeBytes { Data($0) }.write(to: file("raw"))
        try ffmpeg("-f", "f32le", "-ar", "\(rate)", "-ac", "1", "-i", file("raw").path, "-c:a", "pcm_f32le", file(name).path)
    }

    /// The left channel of the mix, read back from a file.
    func mix(_ mix: AudioMix, as type: String = "wav") throws -> [Float] {
        let output = file("mix.\(type)")
        try ffmpeg("-i", file("clip.wav").path, "-i", file("camera.wav").path,
                   "-filter_complex", mix.filter(clip: "0:a:0", wav: "1:a:0", output: "mix"),
                   "-map", "[mix]", "-c:a", type == "wav" ? "pcm_f32le" : "aac", "-b:a", "256k", output.path)
        return try samples(of: output)
    }

    func samples(of sound: URL) throws -> [Float] {
        try ffmpeg("-i", sound.path, "-vn", "-af", "pan=mono|c0=c0", "-f", "f32le", file("raw").path)
        return try Data(contentsOf: file("raw")).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// A clip as the Pocket 3 leaves it with an external microphone: mono sound inside, the camera's in a stereo WAV.
    func pocket3(_ microphone: [Float], _ camera: [Float], rate: Int, declaresDelay: Bool = true) async throws -> Clip {
        let name = "DJI_20260504100000_0001_D", card = try folder("card/DCIM/DJI_001")
        try write(microphone, to: "microphone.wav", rate: rate)
        try write(camera, to: "camera.wav", rate: rate)
        try ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-i", file("microphone.wav").path, "-shortest",
                   "-c:v", "libx264", "-preset", "veryfast", "-crf", "10", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "256k",
                   "-ar", "48000", "-use_editlist", declaresDelay ? "1" : "0", card.appending(path: name + ".MP4").path)
        try ffmpeg("-i", file("camera.wav").path, "-af", "pan=stereo|c0=c0|c1=c0", "-ar", "48000", "-c:a", "pcm_s16le",
                   card.appending(path: name + ".WAV").path)
        let clips = try await Source(at: url.appending(path: "card")).clips()
        for await clip in Source.details(of: clips, tools: Machine.tools) { return clip }
        throw Failed(output: "no clip")
    }
}

private struct Random {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func noise() -> Float {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Float(Int32(truncatingIfNeeded: state >> 16)) / Float(Int32.max)
    }
}

private enum Sounds {
    typealias Pair = (microphone: [Float], camera: [Float])
    static let rate = 16_000

    /// Syllables of a gliding voice with a hiss between them.
    static func speech(seconds: Int, seed: UInt64) -> [Float] {
        var random = Random(seed: seed)
        var sound: [Float] = []
        while sound.count < seconds * rate {
            let length = rate / 8 + Int(abs(random.noise()) * Float(rate / 5))
            let isVoice = random.noise() > -0.3
            let pitch = 110 + 60 * random.noise()
            let glide = 40 * random.noise()
            var phase: Float = 0
            for i in 0..<length {
                let place = Float(i) / Float(length)
                phase += (pitch + glide * place) / Float(rate)
                phase -= phase.rounded(.down)
                let voice = isVoice ? exp(-18 * phase) - 0.055 : 0.25 * random.noise()
                sound.append(0.6 * voice * 4 * place * (1 - place) + 0.004 * random.noise())
            }
            sound += [Float](repeating: 0, count: Int(abs(random.noise()) * Float(rate / 6)))
        }
        return Array(sound.prefix(seconds * rate))
    }

    /// One voice heard close by a bright microphone, and across an echoing room by a dull, quiet and noisy one.
    static func pair(seconds: Int, offset: Double, drift: Double = 0, signalToNoise: Double, seed: UInt64) -> Pair {
        var random = Random(seed: seed &+ 77)
        let margin = rate / 2
        let voice = speech(seconds: seconds + 1, seed: seed)
        let count = seconds * rate

        var microphone = [Float](repeating: 0, count: count)
        for i in 0..<count { microphone[i] = voice[margin + i] - 0.7 * voice[margin + i - 1] }

        // The camera hears at time t - offset(t) what the microphone hears at t.
        var echoes = [(late: 0, gain: Float(1))]
        for _ in 0..<12 {
            let late = abs(random.noise()) * 0.25
            echoes.append((60 + Int(late * Float(rate)), 0.7 * exp(-10 * late) * random.noise()))
        }
        var camera = [Float](repeating: 0, count: count)
        var dull: Float = 0
        for i in 0..<count {
            let time = (Double(i) / Double(rate) + offset) / (1 - drift)
            let place = time * Double(rate) + Double(margin)
            let whole = Int(place.rounded(.down))
            let part = Float(place - Double(whole))
            var heard: Float = 0
            for echo in echoes where whole - echo.late >= 0 && whole - echo.late + 1 < voice.count {
                heard += echo.gain * (voice[whole - echo.late] * (1 - part) + voice[whole - echo.late + 1] * part)
            }
            dull += 0.6 * (heard - dull)
            camera[i] = 0.15 * dull
        }
        let power = { (sound: [Float]) in sqrt(sound.reduce(0) { $0 + $1 * $1 } / Float(sound.count)) }
        let amount = Float(pow(10, -signalToNoise / 20)) * 1.732
        let noise = (power(microphone) * amount, power(camera) * amount)
        for i in 0..<count {
            microphone[i] += noise.0 * random.noise() * 0.3
            camera[i] += noise.1 * random.noise()
        }
        return (microphone, camera)
    }

    /// An engine: the same every 10 ms, so it matches at many offsets.
    static func hum(_ count: Int, late milliseconds: Int) -> [Float] {
        var random = Random(seed: UInt64(milliseconds + 9))
        return (0..<count).map { i in
            let time = Float((i + milliseconds * rate / 1000) % (rate / 100)) / Float(rate)
            return 0.4 * exp(-600 * time) - 0.07 + 0.02 * random.noise()
        }
    }

    /// Full-scale clicks at 48 kHz that ring for a few milliseconds.
    static func clicks(at times: [Double], seconds: Int) -> [Float] {
        var sound = [Float](repeating: 0, count: seconds * 48_000)
        for time in times {
            let first = Int((time * 48_000).rounded())
            for i in 0..<480 { sound[first + i] = cos(Float(i) * 0.13) * exp(-Float(i) / 100) }
        }
        return sound
    }

    /// When each click starts, in seconds; a click right after another counts once it is 15 ms away.
    static func onsets(in sound: [Float]) -> [Double] {
        var onsets: [Double] = []
        for (i, sample) in sound.enumerated() where abs(sample) > 0.3 {
            let time = Double(i) / 48_000
            if time - (onsets.last ?? -1) > 0.015 { onsets.append(time) }
        }
        return onsets
    }
}
