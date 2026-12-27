import SteadyCore
import SwiftUI

struct MainWindow: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } detail: {
            Group {
                if model.place == .queue {
                    QueueScreen(model: model)
                } else if let library = model.library {
                    ClipsScreen(model: model, library: library).id(library.id)
                } else {
                    NoCamera(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        .onExitCommand { model.library?.selection = [] }
    }
}

private struct Sidebar: View {
    let model: AppModel

    var body: some View {
        // "Folder…" is an action, and nothing selected is not a place to go to.
        List(selection: Binding { model.place } set: { if let place = $0 { model.place = place } }) {
            Section("Cameras") {
                ForEach(model.cameras) { row($0.name, .videoCamera, $0) }
            }
            Section("Mac") {
                ForEach(model.folders) { library in
                    row(library.name, .folderOpen, library)
                        .contextMenu { Button("Remove from the sidebar") { model.close(library) } }
                }
                Button { model.openFolder() } label: {
                    Label { Text("Folder…") } icon: { PhosphorIcon.folderPlus.image() }
                        .foregroundStyle(Theme.mutedForeground)
                }
                .buttonStyle(.plain)
                .selectionDisabled()
            }
            Section("Work") {
                Label { Text("Queue") } icon: { PhosphorIcon.queue.image() }
                    .badge(model.queue.unfinished)
                    .tag(AppModel.Place.queue)
            }
        }
        .font(Theme.Fonts.body)
    }

    private func row(_ name: String, _ icon: PhosphorIcon, _ library: Library) -> some View {
        Label { Text(verbatim: name) } icon: { icon.image() }
            .tag(AppModel.Place.source(library.id))
    }
}

/// An icon, a line, and what to do about it: every screen with nothing to list.
struct EmptyState<Actions: View>: View {
    let icon: PhosphorIcon
    let title: LocalizedStringKey
    var hint: LocalizedStringKey?
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 8) {
            icon.image(44).foregroundStyle(Theme.mutedForeground).padding(.bottom, 8).accessibilityHidden(true)
            Text(title).font(Theme.Fonts.title)
            if let hint { Text(hint).foregroundStyle(Theme.mutedForeground) }
            actions.padding(.top, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NoCamera: View {
    let model: AppModel

    var body: some View {
        Group {
            if model.isLocked {
                EmptyState(icon: .lock, title: "Unlock the Mac", hint: "A camera or card only appears while it is unlocked") {}
            } else {
                EmptyState(icon: .usb, title: "Connect a camera", hint: "or its card in a reader") {
                    Button("Choose a folder") { model.openFolder() }.buttonStyle(PrimaryButtonStyle())
                }
            }
        }
        .navigationTitle(Text(verbatim: "Steady"))
    }
}
