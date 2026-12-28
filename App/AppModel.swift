import AppKit
import Observation
import SteadyCore

@Observable final class AppModel {
    enum Place: Hashable { case source(URL), queue }

    /// What the sidebar shows as chosen; nil while there is nothing to show.
    var place: Place? {
        didSet { if place != oldValue { cameras.removeAll { !$0.isConnected && .source($0.id) != place } } }
    }
    private(set) var cameras: [Library] = []
    private(set) var folders: [Library] = []
    /// nil until they have been looked for.
    private(set) var tools: Tools?
    private(set) var isLocked = Launch.isLocked ?? false
    private(set) var destinations: [URL] = []

    /// The selection bar's switches, for clips without edits of their own.
    var stabilize = true
    var addCameraSound = false
    var compress = true

    let queue: ExportQueue
    let thumbnails: Thumbnails
    let player: ClipPlayer
    let edits: EditStore
    private let destinationsFile: URL

    /// Emptied when the app starts and when it quits.
    static let previewsFolder = Launch.store?.appending(path: "Previews")
        ?? .cachesDirectory.appending(path: (Bundle.main.bundleIdentifier ?? "Steady") + "/Previews")

    init() {
        let folder = Launch.store ?? EditStore.ownersFolder.deletingLastPathComponent()
        edits = EditStore(folder: Launch.store?.appending(path: "Edits") ?? EditStore.ownersFolder)
        thumbnails = Thumbnails(folder: folder.appending(path: "Thumbnails"))
        player = ClipPlayer(edits: edits, previews: Previews(folder: Self.previewsFolder))
        destinationsFile = folder.appending(path: "destinations.json")
        queue = ExportQueue(edits: edits)
        queue.onExported = { [weak self] clip in
            for library in (self?.cameras ?? []) + (self?.folders ?? []) { library.readRecord(of: clip) }
        }
    }

    func start() {
        if let data = try? Data(contentsOf: destinationsFile) { destinations = (try? JSONDecoder().decode([URL].self, from: data)) ?? [] }
        if let folder = Launch.destination { remember(folder) }
        folders = Launch.folders.compactMap { try? Source(at: $0) }.map(makeLibrary)
        Task { await findTools() }
        Task { await findCameras() }

        let disks = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            disks.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { await self?.findCameras() }
            }
        }
        // An open clip would keep its disk from being ejected.
        disks.addObserver(forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main) { [weak self] note in
            let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { self?.letGo(of: volume) }
        }
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isLocked = locked }
            }
        }
        if Launch.isLocked == nil, let session = CGSessionCopyCurrentDictionary() as? [String: Any], session["CGSSessionScreenIsLocked"] as? Bool == true { isLocked = true }
    }

    func findTools() async {
        var found = await Tools.find()
        for tool in Launch.hiddenTools { found.paths[tool] = nil }
        let news = found.paths != tools?.paths
        tools = found
        queue.tools = found
        thumbnails.tools = found
        if news { for library in cameras + folders { library.load() } }
    }

    // MARK: Sources

    /// The clips on screen.
    var library: Library? {
        guard case .source(let id) = place else { return nil }
        return (cameras + folders).first { $0.id == id }
    }

    private func findCameras() async {
        let found = await Task.detached { () -> [Source] in
            await Launch.cameras?.compactMap { try? Source(at: $0) } ?? Source.connected()
        }.value
        for library in cameras + folders {
            let isThere = folders.contains { $0 === library } ? FileManager.default.fileExists(atPath: library.source.url.path) : found.contains(library.source)
            if isThere, !library.isConnected { library.load() }
            library.isConnected = isThere
        }
        let shown = library
        let gone = shown.map { shown in cameras.contains { $0 === shown } && !shown.isConnected } ?? false
        cameras = found.map { source in cameras.first { $0.source == source } ?? makeLibrary(source) }
        // The clip that was open stays, and its screen says what happened.
        if gone, let shown, shown.opened != nil { cameras.append(shown) } else if place == nil || gone { showFirst() }
    }

    private func showFirst() { place = (cameras + folders).first { $0.isConnected }.map { .source($0.id) } }

    private func letGo(of volume: URL?) {
        guard let volume, let library, (library.source.url.path + "/").hasPrefix(volume.path + "/"), library.opened != nil else { return }
        player.close()
        library.isConnected = false
        // The disk may stay after all.
        Task {
            try? await Task.sleep(for: .seconds(3))
            await findCameras()
        }
    }

    func closeClip(of library: Library) {
        library.close()
        if !library.isConnected, !folders.contains(where: { $0 === library }) { showFirst() }
    }

    private func makeLibrary(_ source: Source) -> Library {
        let library = Library(source: source, edits: edits) { [weak self] in self?.tools }
        library.load()
        return library
    }

    func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Open")
        guard panel.runModal() == .OK, let url = panel.url, let source = try? Source(at: url) else { return }
        if !(cameras + folders).contains(where: { $0.id == source.id }) { folders.append(makeLibrary(source)) }
        place = .source(source.id)
    }

    func close(_ library: Library) {
        folders.removeAll { $0 === library }
        if place == .source(library.id) { showFirst() }
    }

    // MARK: Destination

    /// Where exports go: the last folder chosen, while it is there.
    var destination: URL? { destinations.first.flatMap { Self.isUsable($0) ? $0 : nil } }
    var recentDestinations: [URL] { destinations.filter(Self.isUsable) }

    private static func isUsable(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.path) && !Source.isOnCamera(folder)
    }

    func remember(_ folder: URL) {
        destinations = Array(([folder] + destinations.filter { $0.path != folder.path }).prefix(6))
        try? FileManager.default.createDirectory(at: destinationsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(destinations).write(to: destinationsFile, options: .atomic)
    }

    @discardableResult
    func chooseDestination() -> URL? {
        let panel = NSOpenPanel(), rules = NotOnACamera()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = destination
        panel.prompt = String(localized: "Save here")
        panel.delegate = rules
        guard panel.runModal() == .OK, let folder = panel.url else { return nil }
        remember(folder)
        return folder
    }

    // MARK: Export

    func isMissing(_ tool: Tool) -> Bool { tools.map { $0.paths[tool] == nil } ?? false }
    var isMissingFFmpeg: Bool { isMissing(.ffmpeg) || isMissing(.ffprobe) }

    /// What the selection bar's switches give a clip without edits of its own.
    var settings: Edits {
        Edits(stabilize: stabilize && !isMissing(.gyroflow), cameraVolume: addCameraSound ? Edits.addedCameraVolume : 0, compress: compress)
    }

    func canExport(from library: Library) -> Bool {
        !library.selection.isEmpty && library.opened == nil && tools != nil && !isMissingFFmpeg
    }

    func export(from library: Library) {
        guard canExport(from: library), let folder = destination ?? chooseDestination() else { return }
        queue.add(library.selected, settings: settings, to: folder)
        library.selection = []
        place = .queue
    }

    /// Tries a failed clip again, from wherever it is connected now.
    func retry(_ item: ExportQueue.Item) {
        var folder = item.folder
        if item.needsAnotherFolder {
            guard let other = chooseDestination() else { return }
            folder = other
        }
        let clip = (cameras + folders).lazy.flatMap(\.clips).first { $0.fingerprint == item.clip.fingerprint }
        queue.retry(item.id, clip: clip ?? item.clip, to: folder)
    }
}

/// Keeps cameras and cards out of the destination panel.
private final class NotOnACamera: NSObject, NSOpenSavePanelDelegate {
    func panel(_ sender: Any, validate url: URL) throws {
        if Source.isOnCamera(url) {
            throw NSError(domain: "Steady", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Steady never writes to a camera or card.")])
        }
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool { !Source.isOnCamera(url) }
}
