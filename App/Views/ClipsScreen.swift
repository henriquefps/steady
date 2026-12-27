import SteadyCore
import SwiftUI

struct ClipsScreen: View {
    let model: AppModel
    @Bindable var library: Library
    @State private var barHeight = 0.0

    var body: some View {
        ZStack {
            // Stays below an open clip, so that the way back finds it where it was.
            clips
                .opacity(library.opened == nil ? 1 : 0)
                .accessibilityHidden(library.opened != nil)
            if let clip = library.opened { ClipScreen(model: model, library: library, clip: clip) }
        }
        .navigationTitle(Text(verbatim: library.opened?.name ?? library.name))
        .navigationSubtitle(library.opened.map { Text(verbatim: $0.facts) } ?? count)
        .toolbar {
            if library.opened != nil {
                ToolbarItem(placement: .navigation) {
                    Button { model.closeClip(of: library) } label: {
                        Label { Text("Clips") } icon: { PhosphorIcon.caretLeft.image() }
                    }
                    .help("Back to the clips")
                }
            } else {
                ToolbarItem {
                    Picker("Show", selection: $library.onlyNew) {
                        Text("New").tag(true)
                        Text("All").tag(false)
                    }
                    .pickerStyle(.segmented)
                }
                ToolbarItem { DestinationMenu(model: model) }
            }
        }
    }

    private var count: Text {
        Text(verbatim: library.isLoading ? "" : [String(localized: "\(library.clips.count) clips"), String(localized: "\(library.newCount) new")].joined(separator: " · "))
    }

    @ViewBuilder private var clips: some View {
        if library.shown.isEmpty {
            if library.isLoading {
                ProgressView()
            } else if library.clips.isEmpty {
                EmptyState(icon: .filmStrip, title: "No clips here") {}
            } else {
                EmptyState(icon: .checkCircle, title: "Every clip has been exported") {
                    Button("Show all") { library.onlyNew = false }.buttonStyle(SecondaryButtonStyle())
                }
            }
        } else {
            VStack(spacing: 0) {
                if model.isMissingFFmpeg { MissingFFmpeg() }
                ClipGrid(
                    cells: library.shown.map { .init(clip: $0, mark: library.mark(of: $0)) }, selection: $library.selection,
                    isActive: library.opened == nil, bottom: library.selection.isEmpty ? 0 : barHeight, thumbnails: model.thumbnails, open: { library.open($0) })
                    .overlay(alignment: .bottom) {
                        if !library.selection.isEmpty {
                            SelectionBar(model: model, library: library)
                                .padding(16)
                                .onGeometryChange(for: Double.self) { $0.size.height } action: { barHeight = $0 }
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.snappy(duration: 0.2), value: library.selection.isEmpty)
            }
        }
    }
}

private struct DestinationMenu: View {
    let model: AppModel

    var body: some View {
        Menu {
            ForEach(model.recentDestinations, id: \.self) { folder in
                Toggle(isOn: Binding { folder == model.destination } set: { _ in model.remember(folder) }) { Text(verbatim: folder.folderName) }
            }
            Divider()
            Button("Choose Folder…") { model.chooseDestination() }
        } label: {
            if let folder = model.destination { Text("Save in \(folder.folderName)") } else { Text("Save in…") }
        }
        .accessibilityIdentifier("destination")
        .help(model.destination?.path ?? "")
    }
}

/// Without FFmpeg nothing can be exported, so it is said above the clips.
private struct MissingFFmpeg: View {
    private let command = "brew install ffmpeg"

    var body: some View {
        HStack(spacing: 10) {
            PhosphorIcon.warning.image().foregroundStyle(Theme.warning).accessibilityHidden(true)
            Text("Install FFmpeg to export").font(Theme.Fonts.bodyMedium)
            Spacer()
            Text(verbatim: command).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.mutedForeground).textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            } label: {
                Label { Text("Copy") } icon: { PhosphorIcon.copy.image(14) }
            }
            .buttonStyle(SecondaryButtonStyle(compact: true))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

struct InstallGyroflow: View {
    var body: some View {
        Link(destination: URL(string: "https://gyroflow.xyz")!) {
            Label { Text("Install Gyroflow to stabilize") } icon: { PhosphorIcon.warning.image().foregroundStyle(Theme.warning) }
        }
        .buttonStyle(SecondaryButtonStyle(compact: true))
        .fixedSize()
    }
}

private struct SelectionBar: View {
    @Bindable var model: AppModel
    let library: Library

    var body: some View {
        // As much as fits: in a narrow window the switches get a line of their own, and then lose their counts.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) { summary; Spacer(minLength: 0); switches(counts: true); export }
            twoLines { HStack(spacing: 20) { switches(counts: true) } }
            twoLines { HStack(spacing: 20) { switches(counts: false) } }
            twoLines { VStack(alignment: .leading, spacing: 10) { switches(counts: true) } }
        }
        .lineLimit(1)
        .padding(.leading, 20)
        .padding([.vertical, .trailing], 14)
        .background(Theme.card, in: .rect(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.border) }
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
    }

    private func twoLines(@ViewBuilder _ switches: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 20) { summary; Spacer(minLength: 0); export }
            switches()
        }
    }

    private var selected: [Clip] { library.selected }
    private var open: [Clip] { selected.filter { !library.hasOwnEdits($0) } }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: [String(localized: "\(selected.count) clips"), selected.map(\.size).reduce(0, +).asSize].joined(separator: " · "))
                .font(Theme.Fonts.bodyMedium)
            if open.count < selected.count {
                Label { Text("\(selected.count - open.count) with their own edits") } icon: { PhosphorIcon.scissors.image(14) }
                    .labelStyle(.titleAndIcon)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.mutedForeground)
            }
        }
        .monospacedDigit()
        .fixedSize()
    }

    private var export: some View {
        Button("Export \(selected.count) clips") { model.export(from: library) }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!model.canExport(from: library))
            .accessibilityIdentifier("export")
            .fixedSize()
    }

    @ViewBuilder private func switches(counts: Bool) -> some View {
        let moving = open.count(where: \.hasMotionData), recorded = open.count { $0.cameraSound != nil }
        if moving > 0 {
            if model.isMissing(.gyroflow) {
                InstallGyroflow()
            } else {
                toggle("Stabilize", moving, counts, $model.stabilize)
            }
        }
        if recorded > 0 { toggle("Add the camera's sound", recorded, counts, $model.addCameraSound) }
        if !open.isEmpty { toggle("Compress", open.count, counts, $model.compress) }
    }

    /// A switch, with how many of the selected clips it reaches when that is not all of them.
    private func toggle(_ name: LocalizedStringKey, _ count: Int, _ showsCount: Bool, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 6) {
                Text(name)
                if showsCount, count < selected.count {
                    Text("\(count) of \(selected.count)").font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(Theme.mutedForeground)
                }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .fixedSize()
    }
}
