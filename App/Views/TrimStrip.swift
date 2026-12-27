import SteadyCore
import SwiftUI

/// The whole clip as frames, with a handle at each end of what is kept.
struct TrimStrip: View {
    enum Handle { case start, end }

    static let height = 56.0
    private static let grip = 14.0

    let clip: Clip
    let player: ClipPlayer
    /// Seconds; what is kept, as it is now.
    let start: Double
    let end: Double
    /// Moves a handle; `done` when it is let go.
    let move: (Handle, Double, _ done: Bool) -> Void
    @State private var held: (handle: Handle, offset: Double)?
    @State private var wasPlaying: Bool?
    @FocusState private var focus: Handle?

    private var duration: Double { max(clip.duration ?? 0, 0.001) }
    private var frame: Double { 1 / (clip.frameRate ?? 30) }

    var body: some View {
        GeometryReader { room in
            let width = max(1, room.size.width - 2 * Self.grip)
            let left = Self.grip + start / duration * width, right = Self.grip + end / duration * width
            ZStack(alignment: .topLeading) {
                pictures.padding(.horizontal, Self.grip)
                // What is outside is left out of the export.
                ForEach([(Self.grip, left), (right, Self.grip + width)], id: \.0) { from, to in
                    Theme.background.opacity(0.78).frame(width: max(0, to - from)).offset(x: from)
                }
                RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                    .strokeBorder(Theme.accentFill, lineWidth: 2)
                    .frame(width: right - left + 2 * Self.grip)
                    .offset(x: left - Self.grip)
                Playhead(player: player, duration: duration).padding(.horizontal, Self.grip)
                handle(.start, at: left - Self.grip, width)
                handle(.end, at: right, width)
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                if wasPlaying == nil {
                    wasPlaying = player.isPlaying
                    player.pause()
                }
                player.seek(min(max(0, (drag.location.x - Self.grip) / width * duration), duration - frame))
            }.onEnded { _ in
                if wasPlaying == true, player.time >= start, player.time < end { player.play() }
                wasPlaying = nil
            })
            .coordinateSpace(.named("strip"))
        }
        .frame(height: Self.height)
    }

    private var pictures: some View {
        HStack(spacing: 0) {
            ForEach(Array(player.frames.enumerated()), id: \.offset) { _, picture in
                Theme.muted.overlay {
                    if let picture { Image(decorative: picture, scale: 2).resizable().aspectRatio(contentMode: .fill) }
                }
                .clipped()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.muted)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(Text(verbatim: player.time.asPreciseClock))
        .accessibilityAdjustableAction { player.seek(min(max(0, player.time + ($0 == .increment ? 1 : -1) * duration / 20), duration - frame)) }
    }

    private func handle(_ handle: Handle, at x: Double, _ width: Double) -> some View {
        let time = handle == .start ? start : end
        return UnevenRoundedRectangle(cornerRadii: handle == .start ? .init(topLeading: 6, bottomLeading: 6) : .init(bottomTrailing: 6, topTrailing: 6), style: .continuous)
            .fill(Theme.accentFill)
            .overlay { Capsule().fill(Theme.onAccentFill).frame(width: 2.5, height: 18) }
            .frame(width: Self.grip)
            .overlay { if focus == handle { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.ring, lineWidth: 3).padding(-3) } }
            // Easier to take than it looks.
            .contentShape(.rect.inset(by: -5))
            .pointerStyle(.frameResize(position: handle == .start ? .leading : .trailing))
            .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("strip")).onChanged { drag in
                if held == nil {
                    held = (handle, drag.startLocation.x - x)
                    player.pause()
                }
                let edge = drag.location.x - (held?.offset ?? 0) - (handle == .start ? 0 : Self.grip)
                move(handle, edge / width * duration, false)
            }.onEnded { drag in
                let edge = drag.location.x - (held?.offset ?? 0) - (handle == .start ? 0 : Self.grip)
                held = nil
                move(handle, edge / width * duration, true)
            })
            .focusable()
            .focused($focus, equals: handle)
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                let step = press.modifiers.contains(.shift) ? 1 : frame
                move(handle, time + (press.key == .leftArrow ? -step : step), true)
                return .handled
            }
            .accessibilityElement()
            .accessibilityLabel(handle == .start ? "Start of the cut" : "End of the cut")
            .accessibilityValue(Text(verbatim: time.asPreciseClock))
            .accessibilityIdentifier(handle == .start ? "cut-start" : "cut-end")
            .accessibilityAdjustableAction { move(handle, time + ($0 == .increment ? 1 : -1) * max(frame, duration / 50), true) }
            .offset(x: x)
    }
}

/// On its own, since it is all that moves while the clip plays.
private struct Playhead: View {
    let player: ClipPlayer
    let duration: Double

    var body: some View {
        GeometryReader { room in
            Capsule().fill(.white)
                .overlay { Capsule().stroke(.black.opacity(0.45), lineWidth: 1) }
                .frame(width: 3, height: room.size.height + 6)
                .offset(x: min(1, player.time / duration) * room.size.width - 1.5, y: -3)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
