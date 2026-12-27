import AVFoundation
import Observation
import SteadyCore

/// Plays one clip as its export will be: inside the cut, with its volumes, and stabilized once the preview is there. The
/// original plays at once; the stabilized picture is a second player, silent, kept at the same instant.
@Observable final class ClipPlayer {
    enum Preview: Equatable { case none, coming(Double), ready, failed(SteadyError) }

    let original = AVPlayer(), stabilized = AVPlayer()
    private(set) var isPlaying = false
    /// In seconds of the clip.
    private(set) var time = 0.0
    private(set) var preview = Preview.none
    /// The clip can be read, and macOS has no way to play it.
    private(set) var isUnplayable = false
    /// Frames of the whole clip, evenly spread, for the strip.
    private(set) var frames: [CGImage?] = []
    var showsOriginal = false

    /// The stabilized picture is ready, in its place, and this instant is in it.
    var isStabilized: Bool { preview == .ready && isFollowing && !showsOriginal && isInCut(time) }

    @ObservationIgnored private let edits: EditStore
    @ObservationIgnored private let previews: Previews
    @ObservationIgnored private var clip: Clip?
    @ObservationIgnored private var asked = Edits()
    @ObservationIgnored private var tools: Tools?
    @ObservationIgnored private var media: ClipMedia?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var drawing: Task<Void, Never>?
    @ObservationIgnored private var adding: Task<Void, Never>?
    /// The preview being made, or the last one made, and what it is of.
    @ObservationIgnored private var making: (of: Edits, job: Task<Void, Never>)?
    @ObservationIgnored private var wanted: Double?
    @ObservationIgnored private var isSeeking = false
    /// It played to the end of the cut: playing again starts over.
    @ObservationIgnored private var hasEnded = false
    private var isFollowing = false
    @ObservationIgnored private var watchers: [Any] = []

    init(edits: EditStore, previews: Previews) {
        (self.edits, self.previews) = (edits, previews)
        stabilized.isMuted = true
        original.isMuted = Launch.isMuted
        // Starting at an exact instant needs it; the file is on the Mac.
        stabilized.automaticallyWaitsToMinimizeStalling = false
        stabilized.preventsDisplaySleepDuringVideoPlayback = false
        watchers.append(original.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] now in
            MainActor.assumeIsolated { self?.tick(now.seconds) }
        })
        watchers.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.ended(item) }
        })
    }

    private var frame: Double { 1 / (clip?.frameRate ?? 30) }
    private var start: Double { asked.start ?? 0 }
    private var end: Double { asked.end ?? clip?.duration ?? .infinity }
    private func isInCut(_ time: Double) -> Bool { time > start - frame / 2 && time < end - frame / 4 }

    // MARK: What to play

    /// `isSettled` is false while a handle is being dragged.
    func show(_ clip: Clip, _ edits: Edits, tools: Tools?, isSettled: Bool) {
        let isAnother = clip.url != self.clip?.url || clip.fingerprint != self.clip?.fingerprint
        if isAnother { close() }
        (self.clip, self.asked, self.tools) = (clip, edits, tools)
        if isAnother { open(clip) }
        if frames.isEmpty, let media { drawFrames(media, clip) }
        original.currentItem?.audioMix = media?.mix(edits)
        original.currentItem?.forwardPlaybackEndTime = playbackEnd
        if edits.cameraVolume > 0 { addCameraSound() }
        // A clip is only stabilized once everything about it is known.
        if isSettled, edits.stabilize, clip.frameRate != nil, let tools { makePreview(clip, edits, tools) } else { dropPreview() }
    }

    /// A screen that goes away lets go of its own clip only: another one's may be here already.
    func close(_ clip: Clip) { if clip.url == self.clip?.url { close() } }

    /// Lets go of the clip: its file, its frames, and the work being done for it.
    func close() {
        for task in [loading, drawing, adding] { task?.cancel() }
        adding = nil
        dropPreview()
        original.pause()
        original.replaceCurrentItem(with: nil)
        (clip, media, wanted, isPlaying, isUnplayable, time, frames, showsOriginal) = (nil, nil, nil, false, false, 0, [], false)
    }

    private func open(_ clip: Clip) {
        time = start
        loading = Task {
            do {
                let known = asked.cameraVolume > 0 ? try? edits.record(for: clip).audioOffset : nil
                let media = try await ClipMedia(of: clip, offset: known)
                if Task.isCancelled { return }
                use(media)
                play()
                drawFrames(media, clip)
            } catch {
                if !Task.isCancelled { isUnplayable = true }
            }
        }
    }

    private func use(_ media: ClipMedia) {
        self.media = media
        let item = AVPlayerItem(asset: media.asset)
        item.audioMix = media.mix(asked)
        item.forwardPlaybackEndTime = playbackEnd
        original.replaceCurrentItem(with: item)
        seek(time)
    }

    /// The camera's own recording joins the first time its volume is up: its offset may have to be measured.
    private func addCameraSound() {
        guard let clip, clip.cameraSound != nil, let tools, media?.hasCameraSound != true, adding == nil else { return }
        adding = Task {
            // It may be opening with it already.
            await loading?.value
            guard !Task.isCancelled, media?.hasCameraSound != true else { return }
            guard let offset = try? await edits.audioOffset(for: clip, tools: tools), let media = try? await ClipMedia(of: clip, offset: offset), !Task.isCancelled else { return }
            use(media)
            if isPlaying { play() }
        }
    }

    /// A quarter of a frame early, so that the first frame left out never shows.
    private var playbackEnd: CMTime { asked.end == nil ? .invalid : Self.at(end - frame / 4) }

    private static func at(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 480_000) }

    private func drawFrames(_ media: ClipMedia, _ clip: Clip) {
        guard let duration = clip.duration, let width = clip.width, let height = clip.height, width > 0 else { return }
        let count = min(30, max(6, Int((18 * Double(height) / Double(width)).rounded())))
        let generator = AVAssetImageGenerator(asset: media.clip)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 400, height: 120)
        let step = duration / Double(count), tolerance = Self.at(step / 2)
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (tolerance, tolerance)
        frames = Array(repeating: nil, count: count)
        drawing = Task {
            let times = (0..<count).map { Self.at((Double($0) + 0.5) * step) }
            for await result in generator.images(for: times) {
                if Task.isCancelled { break }
                if let place = times.firstIndex(of: result.requestedTime), let image = try? result.image { frames[place] = image }
            }
            generator.cancelAllCGImageGeneration()
            // Its reader is what the frames come through.
            withExtendedLifetime(media) {}
        }
    }

    // MARK: Playing

    func togglePlaying() { if isPlaying { pause() } else { play() } }

    func play() {
        guard original.currentItem != nil else { return }
        if hasEnded || !isInCut(time) { seek(start) }
        isPlaying = true
        // A seek on its way starts it when it arrives.
        if !isSeeking { run() }
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        original.pause()
        stabilized.pause()
        // Both on the same frame.
        seek(original.currentTime().seconds)
    }

    /// Shows the frame at a moment of the clip. Asked again before it is there, it goes on to the last one asked for.
    func seek(_ moment: Double) {
        guard moment.isFinite, original.currentItem != nil else { return }
        // The middle of the frame, away from rounding.
        time = max(0, moment)
        hasEnded = false
        wanted = (time / frame + 0.01).rounded(.down) * frame + frame / 2
        guard !isSeeking else { return }
        isSeeking = true
        original.rate = 0
        stabilized.rate = 0
        Task {
            // A seek before the clip is ready would be lost.
            while original.currentItem?.status == .unknown { try? await Task.sleep(for: .milliseconds(5)) }
            if original.currentItem?.status == .failed { isUnplayable = true }
            while let next = wanted {
                wanted = nil
                async let first = original.seek(to: Self.at(next), toleranceBefore: .zero, toleranceAfter: .zero)
                if isFollowing, isInCut(next) { _ = await stabilized.seek(to: Self.at(next - start), toleranceBefore: .zero, toleranceAfter: .zero) }
                _ = await first
            }
            isSeeking = false
            if isPlaying { run() }
        }
    }

    private func run() {
        original.play()
        follow()
    }

    private func tick(_ now: Double) {
        guard isPlaying, !isSeeking, original.timeControlStatus == .playing else { return }
        time = now
        follow()
    }

    private func ended(_ item: ObjectIdentifier?) {
        guard isPlaying, let current = original.currentItem, ObjectIdentifier(current) == item else { return }
        isPlaying = false
        stabilized.pause()
        seek(min(end, clip?.duration ?? end) - frame)
        hasEnded = true
    }

    /// Keeps the stabilized picture at the original's instant, by the original's own clock.
    private func follow() {
        guard isFollowing, isPlaying, original.rate > 0, let clock = original.currentItem?.timebase else { return }
        let host = CMClockGetTime(CMClockGetHostTimeClock())
        let now = CMTimebaseGetTime(clock).seconds - start
        guard now >= 0, CMTimebaseGetRate(clock) > 0 else { return stabilized.pause() }
        if stabilized.rate > 0, abs(stabilized.currentTime().seconds - now) < frame / 2 { return }
        stabilized.setRate(1, time: Self.at(now), atHostTime: host)
    }

    // MARK: Preview

    private func dropPreview() {
        making?.job.cancel()
        making = nil
        (isFollowing, preview) = (false, .none)
        if stabilized.currentItem != nil { stabilized.replaceCurrentItem(with: nil) }
    }

    private func makePreview(_ clip: Clip, _ edits: Edits, _ tools: Tools) {
        // Volumes and compression do not change the picture.
        let picture = Edits(start: edits.start, end: edits.end, stabilize: true, levelHorizon: edits.levelHorizon)
        guard making?.of != picture else { return }
        dropPreview()
        preview = .coming(0)
        making = (picture, Task {
            do {
                // Clips gone through quickly, and handles moved again at once, start no work.
                try await Task.sleep(for: .milliseconds(400))
                let file = try await previews.file(of: clip, picture, tools: tools) { fraction in
                    Task { @MainActor [weak self] in
                        if let self, making?.of == picture, case .coming = preview { preview = .coming(fraction) }
                    }
                }
                try Task.checkCancellation()
                stabilized.replaceCurrentItem(with: AVPlayerItem(url: file))
                while stabilized.currentItem?.status == .unknown { try await Task.sleep(for: .milliseconds(10)) }
                try Task.checkCancellation()
                if stabilized.currentItem?.status == .failed { throw SteadyError.badResult("") }
                _ = await stabilized.seek(to: Self.at(max(0, time - start)), toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation()
                isFollowing = true
                let isOver = hasEnded
                if isPlaying { follow() } else { seek(time) }
                hasEnded = isOver
                // Its first picture has to be there before it covers the original.
                try await Task.sleep(for: .milliseconds(120))
                preview = .ready
            } catch {
                if !Task.isCancelled { preview = .failed(error as? SteadyError ?? .fileProblem(error.localizedDescription)) }
            }
        })
    }
}
