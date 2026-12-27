import AppKit
import Observation
import SteadyCore

/// The clips asked to be exported, one at a time and in order. It belongs to the app, not to the window.
@Observable final class ExportQueue {
    struct Item: Identifiable {
        let id = UUID()
        var clip: Clip
        var edits: Edits
        var areOwn: Bool
        /// The selection bar's switches when it was asked for.
        var settings: Edits
        var folder: URL
        var askedAt = Date()
        var startedAt: Date?
        var state = ExportState.waiting

        var isUnfinished: Bool {
            switch state {
            case .waiting, .running: true
            default: false
            }
        }
        var isDone: Bool { if case .exported = state { true } else { false } }
        var hasFailed: Bool { if case .failed = state { true } else { false } }
        /// A file that is there and is not a video will not be one next time.
        var isHopeless: Bool {
            if case .failed(.unreadableClip) = state { FileManager.default.fileExists(atPath: clip.url.path) } else { false }
        }
        /// Trying again in the same folder would fail again.
        var needsAnotherFolder: Bool {
            switch state {
            case .failed(.destinationIsSource), .failed(.notAFolder): true
            default: false
            }
        }
    }

    private(set) var items: [Item] = []
    /// The clip being exported goes on to its end; the next one waits.
    var isPaused = false {
        didSet { start() }
    }
    var tools: Tools?
    var onExported: (Clip) -> Void = { _ in }

    private let edits: EditStore
    private var worker: Task<Void, Never>?
    /// Of the clips exported since the app started, to judge how long the others take.
    private var measured = (seconds: 0.0, work: 0.0)
    private var running: (id: Item.ID, job: Task<ExportState, Never>)?

    init(edits: EditStore) { self.edits = edits }

    var unfinished: Int { items.count(where: \.isUnfinished) }
    var done: Int { items.count(where: \.isDone) }
    var failed: Int { items.count(where: \.hasFailed) }
    /// The clip being exported, or the next one: where to look.
    var current: Item.ID? { (items.first { if case .running = $0.state { true } else { false } } ?? items.first(where: \.isUnfinished))?.id }

    func clearDone() { items.removeAll(where: \.isDone) }

    /// A clip's saved edits are read now, so later changes to them do not reach an export already asked for.
    func add(_ clips: [Clip], settings: Edits, to folder: URL) {
        // A new export starts at the top; what failed stays until it is tried again or dismissed.
        if unfinished == 0 { clearDone() }
        for clip in clips { items.append(item(clip, settings, folder)) }
        start()
    }

    func retry(_ id: Item.ID, clip: Clip, to folder: URL) {
        guard let place = items.firstIndex(where: { $0.id == id }) else { return }
        items[place] = item(clip, items[place].settings, folder)
        start()
    }

    /// Takes a clip out of the queue; the one being exported stops and leaves no file.
    func remove(_ id: Item.ID) {
        if running?.id == id { running?.job.cancel() }
        items.removeAll { $0.id == id }
        showInDock()
    }

    /// Stops everything, and returns once no unfinished file is left.
    func stop() async {
        isPaused = true
        running?.job.cancel()
        await worker?.value
    }

    /// Seconds left, judged by the clips already done; nil until one is.
    var secondsLeft: Double? {
        guard measured.work > 0 else { return nil }
        let pace = measured.seconds / measured.work
        return items.filter(\.isUnfinished).map { item in
            max(0, Self.work(item.clip) * pace - (item.startedAt.map { -$0.timeIntervalSinceNow } ?? 0))
        }.reduce(0, +)
    }

    /// Encoding time follows the number of pixels.
    private static func work(_ clip: Clip) -> Double { (clip.duration ?? 10) * Double((clip.width ?? 1920) * (clip.height ?? 1080)) }

    private func item(_ clip: Clip, _ settings: Edits, _ folder: URL) -> Item {
        do {
            let own = try edits.record(for: clip).edits
            return Item(clip: clip, edits: own ?? settings, areOwn: own != nil, settings: settings, folder: folder)
        } catch {
            return Item(clip: clip, edits: settings, areOwn: false, settings: settings, folder: folder, state: .failed(.fileProblem(error.localizedDescription)))
        }
    }

    private func start() {
        showInDock()
        guard worker == nil, !isPaused, unfinished > 0 else { return }
        worker = Task {
            // Neither App Nap nor idle sleep slows an export down while the window is closed.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Exporting clips")
            while !isPaused, let next = items.first(where: { $0.state == .waiting }) { await export(next) }
            ProcessInfo.processInfo.endActivity(activity)
            worker = nil
        }
    }

    private func export(_ item: Item) async {
        guard let tools else { return set(item.id) { $0.state = .failed(.missingTool(.ffmpeg)) } }
        let began = Date()
        set(item.id) { $0.startedAt = began }
        let job = Task { [edits] in
            await Exporter(tools: tools).export([item.clip], defaults: item.edits, asked: (item.areOwn, item.askedAt), saved: edits, to: item.folder) { _, state in
                Task { @MainActor [weak self] in
                    if self?.running?.id == item.id, case .running = state { self?.set(item.id) { $0.state = state } }
                }
            }[0]
        }
        running = (item.id, job)
        let state = await job.value
        running = nil
        set(item.id) { $0.state = state }
        if case .exported(_, let description) = state, description.copied == nil {
            measured.seconds += Date().timeIntervalSince(began)
            measured.work += Self.work(item.clip)
        }
        if case .exported = state { onExported(item.clip) }
        showInDock()
    }

    private func set(_ id: Item.ID, _ change: (inout Item) -> Void) {
        if let place = items.firstIndex(where: { $0.id == id }) { change(&items[place]) }
    }

    /// How many are left, for when the window is closed.
    private func showInDock() { NSApp.dockTile.badgeLabel = unfinished > 0 ? "\(unfinished)" : nil }
}
