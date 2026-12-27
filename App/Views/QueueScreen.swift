import SteadyCore
import SwiftUI

struct QueueScreen: View {
    let model: AppModel
    private var queue: ExportQueue { model.queue }

    var body: some View {
        Group {
            if queue.items.isEmpty {
                EmptyState(icon: .queue, title: "Nothing in the queue") {}
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(queue.items) { item in
                            if item.id != queue.items.first?.id { Hairline().padding(.leading, 12) }
                            QueueRow(model: model, item: item)
                        }
                    }
                    .background(Theme.card, in: .rect(cornerRadius: Theme.Radius.card, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.border) }
                    .padding(20)
                }
            }
        }
        .navigationTitle("Queue")
        .navigationSubtitle(progress)
        .toolbar {
            if queue.unfinished > 0 {
                ToolbarItem {
                    Button { queue.isPaused.toggle() } label: {
                        Label { Text(queue.isPaused ? "Resume" : "Pause") } icon: { (queue.isPaused ? PhosphorIcon.play : .pause).image() }
                            .labelStyle(.titleAndIcon)
                    }
                    .help(queue.isPaused ? "Resume" : "Finish this clip, then wait")
                }
            }
            if queue.hasDone, queue.unfinished == 0 {
                ToolbarItem { Button("Clear finished") { queue.clearDone() } }
            }
            if let folder = queue.items.last?.folder {
                ToolbarItem {
                    Button { NSWorkspace.shared.open(folder) } label: {
                        Label { Text("Open folder") } icon: { PhosphorIcon.folderOpen.image() }.labelStyle(.titleAndIcon)
                    }
                }
            }
        }
    }

    private var progress: Text {
        let all = queue.round.count, done = all - queue.unfinished
        if all == 0 { return Text(verbatim: "") }
        if queue.unfinished == 0 { return Text("\(done) of \(all)") }
        if queue.isPaused { return Text("\(done) of \(all) · paused") }
        guard let seconds = queue.secondsLeft else { return Text("\(done) of \(all)") }
        return seconds < 60 ? Text("\(done) of \(all) · less than 1 min left") : Text("\(done) of \(all) · \(Int((seconds / 60).rounded())) min left")
    }
}

private struct QueueRow: View {
    let model: AppModel
    let item: ExportQueue.Item
    @State private var picture: CGImage?

    var body: some View {
        HStack(spacing: 16) {
            Thumbnail(picture: picture, isReadable: item.clip.isReadable).frame(width: 104).accessibilityHidden(true)
            Text(verbatim: item.clip.name).font(Theme.Fonts.bodyMedium).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 16)
            outcome
        }
        .padding(12)
        .padding(.trailing, 4)
        .frame(minHeight: 82)
        .task { picture = await model.thumbnails.image(of: item.clip) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("row-\(item.clip.name)")
    }

    @ViewBuilder private var outcome: some View {
        switch item.state {
        case .waiting:
            Text("Waiting").foregroundStyle(Theme.mutedForeground)
            button("Take out of the queue", .x) { model.queue.remove(item.id) }
        case .running(let step, let fraction):
            self.step(step.words, fraction)
            button("Take out of the queue", .x) { model.queue.remove(item.id) }
        case .exported(let file, let description):
            if let reason = description.copied {
                message("Copied as it is", reason.words)
            } else {
                HStack(spacing: 6) {
                    Text(verbatim: description.originalSize.asSize)
                    PhosphorIcon.arrowRight.image(14).accessibilityLabel(Text("to"))
                    Text(verbatim: description.size.asSize).foregroundStyle(Theme.foreground)
                }
                .foregroundStyle(Theme.mutedForeground)
                .monospacedDigit()
            }
            button("Show in Finder", .folderOpen) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            PhosphorIcon.checkCircle.image(20).foregroundStyle(Theme.primary).accessibilityLabel(Text("Done"))
        case .failed:
            message("Failed", item.problem ?? "").help(item.problemDetail ?? "")
            Button { model.retry(item) } label: {
                Label {
                    Text(item.needsAnotherFolder ? "Choose Folder…" : "Try again")
                } icon: {
                    (item.needsAnotherFolder ? PhosphorIcon.folderOpen : .arrowClockwise).image(14)
                }
            }
            .buttonStyle(SecondaryButtonStyle(compact: true))
            PhosphorIcon.warningCircle.image(20).foregroundStyle(Theme.destructive).accessibilityHidden(true)
        case .cancelled:
            EmptyView()
        }
    }

    private func step(_ words: String, _ fraction: Double) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(verbatim: words)
                Spacer()
                Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(Theme.mutedForeground)
            }
            // A new bar per step, or it would slide back from the last one's end.
            ProgressView(value: fraction).id(words)
        }
        .frame(width: 260)
    }

    private func message(_ title: LocalizedStringKey, _ reason: String) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(title)
            Text(verbatim: reason).font(Theme.Fonts.caption).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.trailing).lineLimit(2)
        }
    }

    private func button(_ name: LocalizedStringKey, _ icon: PhosphorIcon, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon.image().frame(width: 24, height: 24).contentShape(.rect) }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.mutedForeground)
            .help(name)
            .accessibilityLabel(Text(name))
    }
}
