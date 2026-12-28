import AVFoundation
import SteadyCore
import SwiftUI

/// One clip: its picture, its cut and its tools. Every change is saved as it is made.
struct ClipScreen: View {
    let model: AppModel
    let library: Library
    let clip: Clip
    /// The cut while a handle is being dragged.
    @State private var dragged: Edits?
    @State private var width = 1000.0
    @FocusState private var hasKeyboard: Bool
    /// The handle the arrow keys move; without one they go through the clips.
    @State private var handle: TrimStrip.Handle?
    @Environment(\.controlActiveState) private var window

    private var player: ClipPlayer { model.player }
    private var settings: Edits { model.settings.applied(to: clip) }
    private var edits: Edits { dragged ?? library.edits(of: clip) ?? settings }
    private var isNarrow: Bool { width < 720 }
    /// Everything about the clip was read.
    private var isKnown: Bool { clip.frameRate != nil }

    private struct Shown: Equatable {
        var clip: Clip
        var edits: Edits
        var isSettled: Bool
        var isConnected: Bool
        var tools: [Tool: URL]?
    }

    var body: some View {
        let layout = isNarrow ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
        layout {
            VStack(spacing: isNarrow ? 8 : 14) {
                picture
                if canTrim { cut }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            card
        }
        .padding(.horizontal, 20)
        .padding(.top, isNarrow ? 8 : 16)
        .padding(.bottom, isNarrow ? 14 : 20)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
        .focusable()
        .focused($hasKeyboard)
        .focusEffectDisabled()
        .onKeyPress(keys: [.space, .leftArrow, .rightArrow, .escape], phases: [.down, .repeat], action: press)
        .onKeyPress(.tab, phases: .down) { press in
            // The handles come first, and then whatever the system goes to.
            let isBack = press.modifiers.contains(.shift)
            guard canTrim, isBack ? handle != nil : handle != .end else {
                handle = nil
                return .ignored
            }
            handle = isBack ? (handle == .end ? .start : nil) : (handle == nil ? .start : .end)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "oO"), phases: [.down, .repeat, .up]) { press in
            guard press.modifiers.subtracting([.shift, .capsLock]).isEmpty else { return .ignored }
            player.showsOriginal = press.phase != .up
            return .handled
        }
        .onChange(of: window) { player.showsOriginal = false }
        // Once it is in the window: before that nothing can have the keyboard.
        .task { hasKeyboard = true }
        .onDisappear { player.close(clip) }
        .onChange(of: clip.id) {
            (dragged, handle) = (nil, nil)
            hasKeyboard = true
        }
        .onChange(of: Shown(clip: clip, edits: edits, isSettled: dragged == nil, isConnected: library.isConnected, tools: model.tools?.paths), initial: true) { _, now in
            if now.isConnected, now.clip.isReadable {
                player.show(now.clip, now.edits, tools: model.tools, isSettled: now.isSettled)
            } else {
                player.close()
            }
        }
    }

    private func press(_ key: KeyPress) -> KeyPress.Result {
        guard key.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        switch key.key {
        case .space where key.phase == .repeat: break
        case .space: player.togglePlaying()
        case .escape: model.closeClip(of: library)
        default:
            let step = key.key == .leftArrow ? -1 : 1
            if let handle {
                // A frame, or a second.
                move(handle, to: (handle == .start ? start : end) + Double(step) * (key.modifiers.contains(.shift) ? 1 : 1 / (clip.frameRate ?? 30)), done: true)
            } else {
                library.neighbour(step).map(library.open)
            }
        }
        return .handled
    }

    private func save(_ change: (inout Edits) -> Void) {
        var new = edits
        change(&new)
        dragged = nil
        library.save(new, for: clip, unlike: settings)
    }

    // MARK: Picture

    private var problem: LocalizedStringKey? {
        if !library.isConnected { return "The camera or folder is not connected" }
        if !clip.isReadable { return "This file cannot be read as a video" }
        return player.isUnplayable ? "macOS cannot play this kind of video" : nil
    }

    private var picture: some View {
        let shape = Double(clip.width ?? 16) / Double(max(1, clip.height ?? 9))
        return Theme.muted
            .overlay {
                if let problem {
                    EmptyState(icon: .videoCameraSlash, title: problem) {}
                } else {
                    Picture(player: player, showsStabilized: player.isStabilized)
                        .contentShape(.rect)
                        .onTapGesture {
                            hasKeyboard = true
                            player.togglePlaying()
                        }
                        .accessibilityElement()
                        .accessibilityLabel(Text(verbatim: clip.name))
                        .accessibilityIdentifier("picture")
                        .accessibilityValue(player.isStabilized ? "Stabilized" : "Original")
                }
            }
            .overlay(alignment: .topLeading) { if problem == nil, case .coming(let done) = player.preview { ComingBadge(done: done).padding(10) } }
            .clipShape(.rect(cornerRadius: Theme.Radius.small, style: .continuous))
            // Upright clips stand in a wide well, as in the grid.
            .aspectRatio(max(shape, 16 / 9), contentMode: .fit)
            .frame(maxWidth: .infinity)
    }

    // MARK: Cut

    private var canTrim: Bool { problem == nil && isKnown }
    private var duration: Double { clip.duration ?? 0 }
    private var start: Double { edits.start ?? 0 }
    private var isCut: Bool { edits.start != nil || edits.end != nil }
    private var end: Double { min(edits.end ?? duration, duration) }

    private var cut: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Trim").font(Theme.Fonts.headline)
                Spacer()
                Group {
                    if isCut { Text("keeps \((end.inTenths - start.inTenths).asPreciseClock) of \(duration.asPreciseClock)") } else { Text(verbatim: duration.asPreciseClock) }
                }
                .foregroundStyle(Theme.mutedForeground).monospacedDigit()
                    .accessibilityIdentifier("kept")
                Spacer()
                Button("Whole clip") { save { ($0.start, $0.end) = (nil, nil) } }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .disabled(!isCut)
            }
            TrimStrip(clip: clip, player: player, start: start, end: end, chosen: handle, move: move)
            HStack(spacing: 10) {
                Button { player.togglePlaying() } label: {
                    (player.isPlaying ? PhosphorIcon.pauseFill : .playFill).image(18).foregroundStyle(Theme.foreground).frame(width: 28, height: 28).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Clock(player: player)
                Spacer()
                if isCut {
                    Text("start \(start.asPreciseClock)")
                    Text("end \(end.asPreciseClock)")
                }
                Spacer()
                previewState
            }
            .foregroundStyle(Theme.mutedForeground)
            .monospacedDigit()
            .lineLimit(1)
            .frame(height: 28)
        }
    }

    /// Moves a handle to a frame, at least one frame away from the other, and shows it: the end's is the last one kept.
    private func move(_ handle: TrimStrip.Handle, to time: Double, done: Bool) {
        let fps = clip.frameRate ?? 30, frame = 1 / fps
        var new = edits
        player.pause()
        switch handle {
        case .start:
            let first = min(max(0, (time * fps).rounded()), (end * fps).rounded() - 1)
            new.start = first == 0 ? nil : first / fps
            player.seek(first / fps)
        case .end:
            let last = max(min((time * fps).rounded(), (duration * fps).rounded()), (start * fps).rounded() + 1)
            new.end = last >= (duration * fps).rounded() ? nil : last / fps
            player.seek(last / fps - frame)
        }
        // After a drag the arrow keys go through the clips; Tab gives them to a handle.
        if dragged != nil { (self.handle, hasKeyboard) = (nil, true) }
        if done { save { $0 = new } } else { dragged = new }
    }

    @ViewBuilder private var previewState: some View {
        switch player.preview {
        // On the picture, while it is on its way.
        case .none, .coming: EmptyView()
        case .failed(let error):
            Label { Text(verbatim: error.words) } icon: { PhosphorIcon.warning.image(14).foregroundStyle(Theme.warning) }
        case .ready:
            HoldForOriginal(isHeld: Binding { player.showsOriginal } set: { player.showsOriginal = $0 })
        }
    }

    // MARK: Tools

    private var card: some View {
        Group {
            if isNarrow {
                HStack(spacing: 18) {
                    // The switches on one line, whatever is under them.
                    HStack(alignment: .top, spacing: 18) { if canEdit { tools } }
                    Spacer(minLength: 0)
                    steps
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    if canEdit {
                        tools
                        Hairline()
                    }
                    steps
                }
                .frame(width: 220)
            }
        }
        .padding(isNarrow ? 14 : 18)
        .background(Theme.card, in: .rect(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.border) }
    }

    private var canEdit: Bool { library.isConnected && clip.isReadable && isKnown }

    @ViewBuilder private var tools: some View {
        if clip.hasMotionData {
            if model.isMissing(.gyroflow) {
                InstallGyroflow()
            } else {
                toggle("Stabilize", \.stabilize)
                toggle("Level horizon", \.levelHorizon).disabled(!edits.stabilize)
            }
            if !isNarrow { Hairline() }
        }
        if clip.cameraSound != nil {
            volume("Microphone", \.microphoneVolume, whenOn: 1)
            volume("Camera", \.cameraVolume, whenOn: Edits.addedCameraVolume).padding(.leading, isNarrow ? 10 : 0)
            if !isNarrow { Hairline() }
        }
        VStack(alignment: .leading, spacing: 6) {
            toggle("Compress", \.compress)
            if let size { Text(size).font(Theme.Fonts.caption).foregroundStyle(Theme.mutedForeground).monospacedDigit().accessibilityIdentifier("size") }
        }
    }

    /// Only what is certain: the file never goes over it.
    private var size: String? {
        guard edits.compress else { return nil }
        var other = edits.applied(to: clip)
        other.compress = settings.compress
        if other == Edits(compress: settings.compress), let reason = clip.copyReason { return reason.words }
        guard let most = clip.largestSize(edits) else { return nil }
        // Rounded up, or it would not be the most.
        let unit: Int64 = most > 10_000_000 ? 1_000_000 : 100_000
        return String(localized: "At most \(((most + unit - 1) / unit * unit).asSize)")
    }

    private func toggle(_ name: LocalizedStringKey, _ edit: WritableKeyPath<Edits, Bool>) -> some View {
        Toggle(isOn: Binding { edits[keyPath: edit] } set: { new in save { $0[keyPath: edit] = new } }) {
            Text(name).frame(maxWidth: isNarrow ? nil : .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .lineLimit(1)
    }

    private func volume(_ name: LocalizedStringKey, _ edit: WritableKeyPath<Edits, Double>, whenOn: Double) -> some View {
        let value = edits[keyPath: edit]
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                Button { save { $0[keyPath: edit] = value == 0 ? whenOn : 0 } } label: {
                    (value == 0 ? PhosphorIcon.speakerSlash : .speakerHigh).image().contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                Text(name)
                Spacer(minLength: 4)
                Text(value, format: .percent.precision(.fractionLength(0))).foregroundStyle(Theme.mutedForeground).monospacedDigit()
            }
            Slider(value: Binding { value } set: { new in save { $0[keyPath: edit] = (new * 100).rounded() / 100 } }, in: 0...1)
                .controlSize(.small)
                .accessibilityLabel(Text(name))
                // The system's knob is white, and so is the card.
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background(Theme.muted, in: .capsule)
        }
        .lineLimit(1)
        .frame(minWidth: 90)
    }

    private var steps: some View {
        HStack(spacing: 10) {
            step(-1, "Previous", .caretLeft).buttonStyle(SecondaryButtonStyle())
            step(1, "Next", .caretRight).buttonStyle(PrimaryButtonStyle())
        }
    }

    private func step(_ step: Int, _ name: LocalizedStringKey, _ icon: PhosphorIcon) -> some View {
        let clip = library.neighbour(step)
        return Button { clip.map(library.open) } label: {
            HStack(spacing: 6) {
                if step < 0 || isNarrow { icon.image(14) }
                if !isNarrow { Text(name) }
                if step > 0, !isNarrow { icon.image(14) }
            }
            .frame(maxWidth: isNarrow ? nil : .infinity)
        }
        .disabled(clip == nil)
        .accessibilityLabel(Text(name))
        .help(Text(name))
    }
}

/// On the picture, since the one playing is still the shaky one.
private struct ComingBadge: View {
    let done: Double

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().progressViewStyle(.circular).controlSize(.small)
            Text("Stabilizing")
            Text(done, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(Theme.mutedForeground)
        }
        .font(Theme.Fonts.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.card, in: .capsule)
        .overlay { Capsule().strokeBorder(Theme.border) }
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}

private struct Clock: View {
    let player: ClipPlayer
    var body: some View { Text(verbatim: player.time.asPreciseClock).foregroundStyle(Theme.foreground).frame(minWidth: 48, alignment: .leading) }
}

/// The original in place of the stabilized picture for as long as it, or the O key, is held.
private struct HoldForOriginal: View {
    @Binding var isHeld: Bool

    var body: some View {
        HStack(spacing: 6) {
            PhosphorIcon.eye.image()
            Text("Show original")
            Text(verbatim: "O").font(Theme.Fonts.caption).padding(.horizontal, 6).padding(.vertical, 1)
                .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.input) }
                .accessibilityHidden(true)
        }
        .foregroundStyle(isHeld ? Theme.primary : Theme.mutedForeground)
        .padding(.vertical, 4)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in isHeld = true }.onEnded { _ in isHeld = false })
        .help("Hold to see the original")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { isHeld.toggle() }
    }
}

/// The two pictures, one over the other.
private struct Picture: NSViewRepresentable {
    let player: ClipPlayer
    let showsStabilized: Bool

    func makeNSView(context: Context) -> LayersView { LayersView([player.original, player.stabilized]) }
    func updateNSView(_ view: LayersView, context: Context) { view.show(1, showsStabilized) }

    final class LayersView: NSView {
        private let pictures: [AVPlayerLayer]

        init(_ players: [AVPlayer]) {
            pictures = players.map { AVPlayerLayer(player: $0) }
            super.init(frame: .zero)
            // Its own layer, set first: the view then leaves what is in it alone.
            layer = CALayer()
            wantsLayer = true
            for picture in pictures { layer?.addSublayer(picture) }
            show(1, false)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        func show(_ place: Int, _ isShown: Bool) { still { pictures[place].opacity = isShown ? 1 : 0 } }

        override func layout() {
            super.layout()
            still { for picture in pictures { picture.frame = bounds } }
        }

        private func still(_ change: () -> Void) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            change()
            CATransaction.commit()
        }
    }
}
