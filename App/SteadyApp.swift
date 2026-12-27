import SteadyCore
import SwiftUI

@main
struct SteadyApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() { Theme.Fonts.register() }

    var body: some Scene {
        Window(Text(verbatim: "Steady"), id: "main") {
            MainWindow(model: delegate.model)
                .hfpsTheme()
                .frame(minWidth: 860, minHeight: 480)
        }
        .defaultSize(width: 1180, height: 760)
        .commands { MenuCommands(model: delegate.model) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let appearance = Launch.appearance { NSApp.appearance = appearance }
        // After SwiftUI has given the window the size it had last time.
        if let size = Launch.size { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.windows.first { $0.canBecomeMain }?.setContentSize(size) } }
        model.start()
    }

    /// The queue goes on with the window closed; the Dock icon opens it again.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidBecomeActive(_ notification: Notification) {
        // The owner may have just installed what was missing.
        if model.tools?.missing.isEmpty == false { Task { await model.findTools() } }
    }

    func applicationWillTerminate(_ notification: Notification) { try? FileManager.default.removeItem(at: AppModel.previewsFolder) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let left = model.queue.unfinished
        guard left > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "Quit and stop exporting?")
        alert.informativeText = String(localized: "\(left) clips have not been exported yet.")
        alert.addButton(withTitle: String(localized: "Keep exporting"))
        alert.addButton(withTitle: String(localized: "Quit")).hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Task {
            // Cancelling removes the unfinished file.
            await model.queue.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

private struct MenuCommands: Commands {
    let model: AppModel

    // Views, because only a view follows the model's changes.
    var body: some Commands {
        CommandGroup(replacing: .newItem) { FileItems(model: model) }
        CommandGroup(replacing: .pasteboard) { EditItems(model: model) }
        CommandGroup(before: .sidebar) { ViewItems(model: model) }
        CommandGroup(replacing: .help) {}
    }
}

private struct FileItems: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Folder…") {
            openWindow(id: "main")
            model.openFolder()
        }
        .keyboardShortcut("o")
        Divider()
        Button("Export") { if let library = model.library { model.export(from: library) } }
            .keyboardShortcut("e")
            .disabled(model.library.map { !model.canExport(from: $0) } ?? true)
        Button("Save In…") { model.chooseDestination() }
            .keyboardShortcut("s", modifiers: [.command, .shift])
    }
}

private struct EditItems: View {
    let model: AppModel

    var body: some View {
        Button("Cut") { send(#selector(NSText.cut)) }.keyboardShortcut("x")
        Button("Copy") { send(#selector(NSText.copy(_:))) }.keyboardShortcut("c")
        Button("Paste") { send(#selector(NSText.paste)) }.keyboardShortcut("v")
        // Goes to the clips wherever the keyboard is, the sidebar included.
        Button("Select All") {
            if let library = model.library, library.opened == nil, NSApp.keyWindow?.canBecomeMain == true, !(NSApp.keyWindow is NSPanel) {
                library.selectAll()
            } else {
                send(#selector(NSText.selectAll))
            }
        }
        .keyboardShortcut("a")
        Button("Deselect All") { model.library?.selection = [] }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(model.library?.selection.isEmpty ?? true)
    }

    private func send(_ action: Selector) { NSApp.sendAction(action, to: nil, from: nil) }
}

private struct ViewItems: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ForEach(Array((model.cameras + model.folders).prefix(8).enumerated()), id: \.element.id) { index, library in
            Button { show(.source(library.id)) } label: { Text(verbatim: library.name) }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
        }
        Button("Queue") { show(.queue) }.keyboardShortcut("0")
        Divider()
        Button("Refresh") { model.library?.load() }
            .keyboardShortcut("r")
            .disabled(model.library == nil)
        Divider()
    }

    private func show(_ place: AppModel.Place) {
        openWindow(id: "main")
        model.place = place
    }
}
