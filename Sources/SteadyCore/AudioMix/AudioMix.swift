import Foundation

/// The clip's two recordings in one sound. The microphone stays where the clip has it and the camera's sound
/// moves onto it, whatever the volumes are, so nothing jumps when a volume changes.
public struct AudioMix: Equatable, Codable, Sendable {
    /// 0 (silent) to 1 (as recorded).
    public var microphone: Double
    /// 0 (silent) to 1 (as recorded).
    public var camera: Double
    public var offset: AudioOffset

    public init(microphone: Double, camera: Double, offset: AudioOffset) {
        self.microphone = min(max(microphone, 0), 1)
        self.camera = min(max(camera, 0), 1)
        self.offset = offset
    }

    /// FFmpeg's options for the mixed sound: AAC-LC.
    public static let encoding = ["-c:a", "aac", "-b:a", "256k", "-ar", "48000"]

    /// An FFmpeg filter graph: the clip's audio and the WAV in, one stereo sound as long as the clip's audio
    /// out. Labels are FFmpeg's, as in `filter(clip: "0:a:0", wav: "1:a:0", output: "mix")`.
    public func filter(clip: String, wav: String, output: String) -> String {
        let samples = Int((abs(offset.start) * 48_000).rounded())
        var move = offset.start < 0
            ? "atrim=start_sample=\(samples),asetpts=PTS-STARTPTS" : "adelay=delays=\(samples)S:all=1"
        if offset.drift != 0 {
            move += ",asetpts=PTS/(1-(\(offset.drift))),aresample=async=1000:min_comp=0.0001:first_pts=0"
        }
        // One recording alone cannot go over the top, and has to come out untouched. The limit leaves 1 dB
        // for what AAC adds to a peak.
        let limiter = microphone > 0 && camera > 0 ? ",alimiter=limit=0.891:level=disabled:latency=1" : ""
        // FFmpeg's own way from one channel to two is 3 dB quieter.
        let stereo = "aresample=48000,aformat=sample_fmts=fltp,pan=stereo|FL=FL+FC|FR=FR+FC"
        return "[\(clip)]\(stereo),volume=\(microphone)[microphone];"
            + "[\(wav)]\(stereo),\(move),volume=\(camera)[camera];"
            + "[microphone][camera]amix=inputs=2:duration=first:normalize=0\(limiter)[\(output)]"
    }
}
