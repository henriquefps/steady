import Accelerate
import Foundation

/// How much later the microphone (the clip's own audio) is than the camera's sound (the WAV).
/// How it is measured, and the numbers behind every constant here: ADR 0001, "Audio of the DJI Pocket 3".
public struct AudioOffset: Equatable, Codable, Sendable {
    /// Seconds, at the start of the clip. Positive: the microphone is the later one.
    public var start: Double
    /// Seconds the offset changes per second of the clip.
    public var drift: Double
    /// False: the two sounds were too different to tell, and `start` is `AudioOffset.fallback`'s.
    public var isMeasured: Bool
    /// How far the match stands out from chance, the median of the windows that agree. Unrelated sounds stay
    /// under 12. 0 when not measured.
    public var strength: Double
    /// How many separate moments of the clip gave this offset.
    public var agreeing: Int

    public init(start: Double, drift: Double = 0, isMeasured: Bool, strength: Double = 0, agreeing: Int = 0) {
        self.start = start
        self.drift = drift
        self.isMeasured = isMeasured
        self.strength = strength
        self.agreeing = agreeing
    }

    /// The middle of what the owner's microphone clips measured (52 to 77 ms).
    public static let fallback = AudioOffset(start: 0.070, isMeasured: false)

    public func at(_ time: Double) -> Double { start + drift * time }

    /// Reads both files with FFmpeg, and writes nothing.
    public static func measure(clip: URL, wav: URL, ffmpeg: URL) throws -> AudioOffset {
        measure(microphone: try samples(of: clip, ffmpeg: ffmpeg), camera: try samples(of: wav, ffmpeg: ffmpeg))
    }

    static let sampleRate = 16_000.0

    static func measure(microphone: [Int16], camera: [Int16]) -> AudioOffset {
        let count = min(microphone.count, camera.count)
        let size = WindowMatcher.size
        let matcher = WindowMatcher()
        var matches: [Match] = []
        // Windows do not overlap, so two that agree are two separate pieces of evidence.
        for first in stride(from: 0, to: max(count - size / 2, 1), by: size) {
            let range = first..<min(first + size, count)
            guard let match = matcher.match(microphone[range], camera[range]) else { continue }
            if match.strength >= 12, match.lead >= 1.2 { matches.append(match) }
        }

        // The voice moves away from the camera and back (1 ms is 34 cm) and a long clip drifts, so windows
        // agree when they are within 10 ms of each other.
        let middle = median(matches.map(\.offset))
        let agreeing = matches.filter { abs($0.offset - middle) <= 0.010 }
        let isSure = agreeing.count * 3 >= matches.count * 2
            && (agreeing.count >= 2 || agreeing.contains { $0.strength >= 25 && $0.lead >= 2 })
        guard isSure else { return fallback }

        let line = drift(of: agreeing)
        return AudioOffset(
            start: median(agreeing.map { $0.offset - line * $0.time }), drift: line, isMeasured: true,
            strength: median(agreeing.map(\.strength)), agreeing: agreeing.count)
    }

    /// The slope through the windows, or 0 when it is not clearly larger than their scatter.
    private static func drift(of matches: [Match]) -> Double {
        guard matches.count >= 10, let first = matches.first, let last = matches.last,
            last.time - first.time >= 120
        else { return 0 }
        var slopes: [Double] = []
        for (index, a) in matches.enumerated() {
            for b in matches[(index + 1)...] where b.time - a.time >= 30 {
                slopes.append((b.offset - a.offset) / (b.time - a.time))
            }
        }
        let slope = median(slopes)
        let start = median(matches.map { $0.offset - slope * $0.time })
        let scatter = median(matches.map { abs($0.offset - slope * $0.time - start) })
        let change = abs(slope) * (last.time - first.time)
        return change > max(0.001, 3 * scatter) ? slope : 0
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }

    private static func samples(of file: URL, ffmpeg: URL) throws -> [Int16] {
        let process = Process()
        let output = Pipe()
        process.executableURL = ffmpeg
        process.arguments = [
            "-nostdin", "-v", "error", "-i", file.path, "-map", "0:a:0",
            "-ac", "1", "-ar", "\(Int(sampleRate))", "-f", "s16le", "-",
        ]
        process.standardOutput = output
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !data.isEmpty else { throw AudioMixError.unreadable(file) }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }
}

public enum AudioMixError: Error, Equatable {
    /// FFmpeg found no sound it could read in this file.
    case unreadable(URL)
}

private struct Match {
    /// The middle of the window, in seconds.
    var time: Double
    var offset: Double
    /// The peak over the root mean square of the whole search range.
    var strength: Double
    /// The peak over the next best one more than 5 ms away. Near 1 for a hum or a beat, which match everywhere.
    var lead: Double
}

/// Cross-correlation of one window with every frequency given the same weight (GCC-PHAT). Two microphones
/// differ in how loud each frequency is, which this ignores, and share when each one happens, which it keeps.
private final class WindowMatcher {
    static let size = 1 << 16
    private static let log2Size = vDSP_Length(16)
    private static let reach = Int(0.250 * AudioOffset.sampleRate)
    private let setup = vDSP_create_fftsetup(log2Size, FFTRadix(kFFTRadix2))!

    deinit { vDSP_destroy_fftsetup(setup) }

    func match(_ microphone: ArraySlice<Int16>, _ camera: ArraySlice<Int16>) -> Match? {
        // Two real signals go through one complex transform and are told apart afterwards.
        guard var real = prepared(microphone), var imaginary = prepared(camera) else { return nil }
        let size = Self.size
        transform(&real, &imaginary, FFTDirection(kFFTDirection_Forward))

        let hertz = AudioOffset.sampleRate / Double(size)
        let band = Int(200 / hertz)...Int(7_500 / hertz)
        var crossReal = [Float](repeating: 0, count: size)
        var crossImaginary = crossReal
        for k in band {
            let mirror = size - k
            let mic = (real[k] + real[mirror], imaginary[k] - imaginary[mirror])
            let cam = (imaginary[k] + imaginary[mirror], real[mirror] - real[k])
            let cross = (mic.0 * cam.0 + mic.1 * cam.1, mic.1 * cam.0 - mic.0 * cam.1)
            let length = hypotf(cross.0, cross.1)
            guard length > 0 else { continue }
            (crossReal[k], crossImaginary[k]) = (cross.0 / length, cross.1 / length)
            (crossReal[mirror], crossImaginary[mirror]) = (crossReal[k], -crossImaginary[k])
        }
        transform(&crossReal, &crossImaginary, FFTDirection(kFFTDirection_Inverse))

        // The sign is ignored: one microphone may be wired the other way round.
        let reach = Self.reach
        let peaks = (-reach...reach).map { abs(crossReal[($0 + size) % size]) }
        let best = peaks.indices.max { peaks[$0] < peaks[$1] }!
        let near = Int(0.005 * AudioOffset.sampleRate)
        let next = peaks.indices.lazy.filter { abs($0 - best) > near }.map { peaks[$0] }.max()!
        let level = vDSP.rootMeanSquare(peaks)
        guard level > 0, next > 0 else { return nil }
        return Match(
            time: Double(microphone.startIndex + microphone.count / 2) / AudioOffset.sampleRate,
            offset: Double(best - reach) / AudioOffset.sampleRate,
            strength: Double(peaks[best] / level), lead: Double(peaks[best] / next))
    }

    /// The window faded at both ends, at an even level and filled up with silence. Nil when there is no sound.
    private func prepared(_ samples: ArraySlice<Int16>) -> [Float]? {
        guard samples.count > 1 else { return nil }
        let sound = vDSP.integerToFloatingPoint(Array(samples), floatingPointType: Float.self)
        let centred = vDSP.add(-vDSP.mean(sound), sound)
        let level = vDSP.rootMeanSquare(centred)
        guard level > 1 else { return nil }
        let fade = vDSP.window(
            ofType: Float.self, usingSequence: .hanningDenormalized, count: sound.count, isHalfWindow: false)
        let ready = vDSP.multiply(1 / level, vDSP.multiply(centred, fade))
        return ready + [Float](repeating: 0, count: Self.size - ready.count)
    }

    private func transform(_ real: inout [Float], _ imaginary: inout [Float], _ direction: FFTDirection) {
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, Self.log2Size, direction)
            }
        }
    }
}
