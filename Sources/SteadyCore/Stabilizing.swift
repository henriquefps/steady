import Foundation

extension Tools {
    /// What a preview gives up for being small; its movement and crop stay the export's.
    struct Small {
        /// Of the shorter side.
        var pixels: Int
        /// The most it takes, in bits per second.
        var bitRate: Double
    }

    /// Writes a clip's stabilized picture, without sound, to a file in the work folder. Gyroflow smooths and zooms over the kept
    /// part alone, so another cut is another movement and another crop. `bitRate` is far over any camera's unless told, for a picture that
    /// is encoded once more.
    func stabilize(_ kept: Media, isCut: Bool, _ source: Probe, levelHorizon: Bool, bitRate: Double = 150_000_000, small: Small? = nil, to url: URL,
                   progress: @escaping @Sendable (Double) -> Void) async throws {
        // Without motion data Gyroflow still renders, and still says it succeeded.
        let motion = url.deletingLastPathComponent().appending(path: "motion.json")
        try await run(.gyroflow, [kept.url.path, "--export-metadata", "2:" + motion.path])
        let start = try FileHandle(forReadingFrom: motion).read(upToCount: 2000).map { String(decoding: $0, as: UTF8.self) } ?? ""
        guard start.contains("\"raw_imu\""), !(start.contains("\"raw_imu\": []") && start.contains("\"quaternions\": {}")) else {
            throw SteadyError.noMotionData
        }
        try FileManager.default.removeItem(at: motion)

        var output: [String: Any] = ["codec": "H.265/HEVC", "bitrate": bitRate / 1_000_000, "use_gpu": true, "audio": false, "output_path": url.path]
        var options: [String] = []
        // Gyroflow leaves this one label out.
        if let transfer = source.video?.colour[2] { options.append("-color_trc \(transfer)") }
        if source.video?.is10Bit == true { output["pixel_format"] = "P010LE" }
        if let small, let shown = source.video?.shownSize, let side = shown.min(), side > 0 {
            let scale = min(1, Double(small.pixels) / Double(side))
            // Even sides, as the encoder needs.
            output["output_width"] = Int((Double(shown[0]) * scale / 2).rounded()) * 2
            output["output_height"] = Int((Double(shown[1]) * scale / 2).rounded()) * 2
            // Gyroflow does not go below the source's bitrate by itself.
            options.append("-maxrate \(Int(small.bitRate)) -bufsize \(Int(small.bitRate))")
        }
        if !options.isEmpty { output["encoder_options"] = options.joined(separator: " ") }
        var preset: [String: Any] = ["version": 2]
        if levelHorizon { preset["stabilization"] = ["horizon_lock_amount": 100.0, "horizon_lock_roll": 0.0] }
        if isCut, let fps = source.video?.fps {
            // Its end is the last frame included; both ends half a frame early, away from rounding.
            preset["trim_ranges_ms"] = [[max(0, kept.start - 0.5 / fps) * 1000, (kept.start + kept.duration - 1.5 / fps) * 1000]]
        }
        try await run(.gyroflow, [kept.url.path, "-f", "--stdout-progress", "--preset", json(preset), "-p", json(output)]) { line in
            if let match = line.firstMatch(of: /Rendering progress: .*\(([\d.]+)%\)/), let percent = Double(match.1) {
                progress(min(1, percent / 100))
            }
        }
        let made = try await Probe.read(url, self)
        guard abs(made.duration - kept.duration) < 0.1 else {
            throw SteadyError.badResult("stabilized \(made.duration) s of \(kept.duration) s")
        }
    }

    private func json(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes), as: UTF8.self)
    }
}
