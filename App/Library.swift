import Foundation
import Observation
import SteadyCore

/// The clips of one camera, card or folder, as the grid shows them.
@Observable final class Library: Identifiable {
    enum Mark { case edited, exported }

    let source: Source
    private(set) var clips: [Clip] = []
    private(set) var isLoading = true
    var selection: Set<Clip.ID> = []
    var onlyNew = false {
        didSet { selection.formIntersection(shown.map(\.id)) }
    }
    /// The clip whose own screen is open.
    var opened: Clip?

    private var records: [String: EditStore.Record] = [:]
    private let edits: EditStore
    private let tools: () -> Tools?
    private var loading: Task<Void, Never>?

    var id: URL { source.id }

    init(source: Source, edits: EditStore, tools: @escaping () -> Tools?) {
        (self.source, self.edits, self.tools) = (source, edits, tools)
    }

    /// Lists the clips, which is quick, and then completes each one as it is read.
    func load() {
        loading?.cancel()
        loading = Task {
            let listed = (try? await source.clips()) ?? []
            if Task.isCancelled { return }
            // What is already known stays on screen while it is read again.
            let known = Dictionary(clips.map { ($0.id, $0) }) { first, _ in first }
            clips = listed.map { clip in known[clip.id].flatMap { $0.fingerprint == clip.fingerprint ? $0 : nil } ?? clip }
            records = Dictionary(clips.compactMap { clip in (try? edits.record(for: clip)).map { (clip.fingerprint, $0) } }) { first, _ in first }
            selection.formIntersection(clips.map(\.id))
            isLoading = false
            guard let tools = tools(), tools.paths[.ffprobe] != nil else { return }
            let places = Dictionary(uniqueKeysWithValues: clips.enumerated().map { ($1.id, $0) })
            for await clip in Source.details(of: listed, tools: tools) {
                if Task.isCancelled { return }
                if let place = places[clip.id] { clips[place] = clip }
            }
        }
    }

    /// The camera's model, as its owner calls it, or the folder's name.
    var name: String {
        let model = clips.lazy.compactMap(\.camera?.model).first
        return switch source.kind {
        case .folder: source.url.lastPathComponent
        case .sony: model ?? "Sony"
        case .dji: model.map { $0.replacing("Osmo ", with: "") } ?? "DJI"
        }
    }

    var shown: [Clip] { onlyNew ? clips.filter(isNew) : clips }
    var selected: [Clip] { shown.filter { selection.contains($0.id) } }
    var newCount: Int { clips.count(where: isNew) }

    func selectAll() { selection = Set(shown.map(\.id)) }

    func isNew(_ clip: Clip) -> Bool { records[clip.fingerprint]?.exportedAt == nil }
    func hasOwnEdits(_ clip: Clip) -> Bool { records[clip.fingerprint]?.edits != nil }
    func mark(of clip: Clip) -> Mark? {
        guard let record = records[clip.fingerprint] else { return nil }
        return record.hasUnexportedEdits ? .edited : record.exportedAt == nil ? nil : .exported
    }

    func readRecord(of clip: Clip) {
        records[clip.fingerprint] = try? edits.record(for: clip)
    }
}
