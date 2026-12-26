import Foundation
import SteadyCore
import Testing

@Suite struct AudioMixOffsetTests {
    @Test(arguments: [-200.0, -120, -43, 0, 20, 64, 137, 200], [15.0, 0, -12])
    func findsTheOffsetOrSaysItCannot(milliseconds: Double, signalToNoise: Double) throws {
        let folder = try Folder()
        let pair = Sounds.pair(
            seconds: 12, offset: milliseconds / 1000, signalToNoise: signalToNoise, seed: UInt64(milliseconds + 900))
        let offset = try folder.measure(pair)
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
    func fallsBackWhenTheSoundsCannotTell(_ what: Hopeless) throws {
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
        #expect(try Folder().measure(pair) == .fallback)
    }

    @Test func followsAnOffsetThatDrifts() throws {
        let pair = Sounds.pair(seconds: 240, offset: 0.070, drift: -40e-6, signalToNoise: 10, seed: 3)
        let offset = try Folder().measure(pair)
        #expect(offset.isMeasured)
        #expect(abs(offset.at(0) - 0.070) < 0.001)
        #expect(abs(offset.at(240) - 0.0604) < 0.001)
    }

    @Test func aFileWithoutSoundIsAnError() throws {
        let missing = try Folder().url.appending(path: "missing.wav")
        #expect(throws: AudioMixError.unreadable(missing)) {
            try AudioOffset.measure(clip: missing, wav: missing, ffmpeg: ffmpeg)
        }
    }

    static let clips = ProcessInfo.processInfo.environment["STEADY_CLIPS_DIR"]

    @Test(.enabled(if: clips != nil, "STEADY_CLIPS_DIR is not set"))
    func measuresTheRealClip() throws {
        let folder = URL(filePath: Self.clips!).appending(path: "pocket3")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let offset = try AudioOffset.measure(
            clip: #require(files.first { $0.pathExtension == "MP4" }),
            wav: #require(files.first { $0.pathExtension == "WAV" }), ffmpeg: ffmpeg)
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
        let folder = try Folder()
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
        let folder = try Folder()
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

// MARK: - Generated sounds

private let ffmpeg: URL = {
    let places = ["\(NSHomeDirectory())/.local/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
    return URL(filePath: places.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/ffmpeg")
}()

/// A temporary folder that goes away with the test.
private final class Folder {
    let url = FileManager.default.temporaryDirectory.appending(path: "steady-audiomix-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func measure(_ pair: Sounds.Pair) throws -> AudioOffset {
        try write(pair.microphone, to: "clip.wav", rate: Sounds.rate)
        try write(pair.camera, to: "camera.wav", rate: Sounds.rate)
        return try AudioOffset.measure(
            clip: url.appending(path: "clip.wav"), wav: url.appending(path: "camera.wav"), ffmpeg: ffmpeg)
    }

    func write(_ samples: [Float], to name: String, rate: Int) throws {
        try samples.withUnsafeBytes { Data($0) }.write(to: url.appending(path: "raw"))
        try run(["-f", "f32le", "-ar", "\(rate)", "-ac", "1", "-i", "raw", "-c:a", "pcm_f32le", name])
    }

    /// The left channel of the mix, read back from a file.
    func mix(_ mix: AudioMix, as type: String = "wav") throws -> [Float] {
        let encoding = type == "wav" ? ["-c:a", "pcm_f32le"] : AudioMix.encoding
        try run(["-i", "clip.wav", "-i", "camera.wav",
            "-filter_complex", mix.filter(clip: "0:a:0", wav: "1:a:0", output: "mix"),
            "-map", "[mix]"] + encoding + ["mix.\(type)"])
        try run(["-i", "mix.\(type)", "-af", "pan=mono|c0=c0", "-f", "f32le", "raw"])
        return try Data(contentsOf: url.appending(path: "raw")).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    private func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = ffmpeg
        process.currentDirectoryURL = url
        process.arguments = ["-nostdin", "-v", "error", "-y"] + arguments
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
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
