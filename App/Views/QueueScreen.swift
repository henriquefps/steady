import SteadyCore
import SwiftUI

struct QueueScreen: View {
    let model: AppModel
    @State private var inSight: Set<ExportQueue.Item.ID> = []
    @State private var isScrolling = false
    private var queue: ExportQueue { model.queue }

    var body: some View {
        Group {
            if queue.items.isEmpty {
                EmptyState(icon: .queue, title: "Nothing in the queue") {}
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(queue.items) { item in
                                QueueRow(model: model, item: item)
                                    .overlay(alignment: .top) {
                                        if item.id != queue.items.first?.id { Hairline().padding(.leading, 12) }
                                    }
                                    .id(item.id)
                            }
                        }
                        .scrollTargetLayout()
                        .background(Theme.card, in: .rect(cornerRadius: Theme.Radius.card, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.border) }
                        .padding(20)
                    }
                    // Away from the title bar's edge, or the rows would go on under the title.
                    .padding(.top, 1)
                    .onScrollTargetVisibilityChange(idType: ExportQueue.Item.ID.self, threshold: 0.5) { inSight = Set($0) }
                    .onScrollPhaseChange { _, phase in isScrolling = phase == .interacting || phase == .decelerating }
                    .onAppear { if let current = queue.current { scroll.scrollTo(current, anchor: .center) } }
                    .onChange(of: queue.current) { last, current in
                        // Someone who scrolled away from the clip being exported is looking at something else.
                        guard let current, !isScrolling, last == nil || inSight.contains(last!) else { return }
                        withAnimation { scroll.scrollTo(current, anchor: .center) }
                    }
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
            if queue.done > 0, queue.unfinished == 0 {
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

    /// "1 of 3 · 2 min left · 1 failed", and at the end "2 done · 1 failed".
    private var progress: Text {
        var parts: [String] = []
        if queue.unfinished > 0 {
            parts.append(String(localized: "\(queue.done) of \(queue.items.count)"))
            if queue.isPaused {
                parts.append(String(localized: "paused"))
            } else if let seconds = queue.secondsLeft {
                parts.append(seconds < 60 ? String(localized: "less than 1 min left") : String(localized: "\(Int((seconds / 60).rounded())) min left"))
            }
        } else if queue.done > 0 {
            parts.append(String(localized: "\(queue.done) done"))
        }
        if queue.failed > 0 { parts.append(String(localized: "\(queue.failed) failed")) }
        return Text(verbatim: parts.joined(separator: " · "))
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
                .frame(minWidth: 90, alignment: .leading)
            Spacer(minLength: 0)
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
                message(Text("Copied · \(description.size.asSize)"), reason.words)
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
            message(Text("Failed"), item.problem ?? "").help(item.problemDetail ?? "")
            if !item.isHopeless {
                Button { model.retry(item) } label: {
                    Label {
                        Text(item.needsAnotherFolder ? "Choose Folder…" : "Try again")
                    } icon: {
                        (item.needsAnotherFolder ? PhosphorIcon.folderOpen : .arrowClockwise).image(14)
                    }
                }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .fixedSize()
            }
            PhosphorIcon.warningCircle.image(20).foregroundStyle(Theme.destructive).accessibilityHidden(true)
            button("Take out of the queue", .x) { model.queue.remove(item.id) }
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
            ProgressView(value: fraction).progressViewStyle(ExactBar())
        }
        .frame(width: 260)
    }

    private func message(_ title: Text, _ reason: String) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            title.monospacedDigit().lineLimit(1)
            Text(verbatim: reason).font(Theme.Fonts.caption).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.trailing).lineLimit(3)
        }
        .layoutPriority(1)
    }

    private func button(_ name: LocalizedStringKey, _ icon: PhosphorIcon, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon.image().frame(width: 24, height: 24).contentShape(.rect) }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.mutedForeground)
            .help(name)
            .accessibilityLabel(Text(name))
    }
}

/// The system's bar slides to a new value and is still on its way when the number next to it has changed.
private struct ExactBar: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        Capsule().fill(Theme.muted)
            .overlay(alignment: .leading) {
                GeometryReader { bar in
                    Capsule().fill(Theme.accentFill).frame(width: bar.size.width * (configuration.fractionCompleted ?? 0))
                }
            }
            .clipShape(.capsule)
            .frame(height: 6)
    }
}
