import SwiftUI

struct LyricsScrubber: View {
    @ObservedObject var player: PlayerStore
    @ObservedObject private var clock: PlaybackClock
    let trackID: String
    let sourceLabel: String
    let onTapSource: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragProgress: Double? = nil
    private var dragging: Bool { dragProgress != nil }

    init(player: PlayerStore, trackID: String, sourceLabel: String, onTapSource: @escaping () -> Void) {
        self.player = player
        self.clock = player.clock
        self.trackID = trackID
        self.sourceLabel = sourceLabel
        self.onTapSource = onTapSource
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.10, paused: !player.isPlaying || dragging)) { _ in
            let duration = player.duration.isFinite ? max(0, player.duration) : 0
            let rawPosition = duration > 0
                ? min(duration, max(0, dragProgress.map { $0 * duration } ?? player.displayPosition))
                : 0
            let fraction = duration > 0 ? min(1, max(0, rawPosition / duration)) : 0

            VStack(spacing: 6) {
                GeometryReader { geo in
                    let width = max(1, geo.size.width)
                    let barHeight: CGFloat = dragging ? 8 : 4.5
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.22))
                            .frame(height: barHeight)
                        Capsule()
                            .fill(Color.white.opacity(dragging ? 0.98 : 0.86))
                            .frame(width: max(barHeight, width * CGFloat(fraction)), height: barHeight)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($dragProgress) { value, progress, _ in
                                guard duration > 0, player.current?.id == trackID else { return }
                                if progress == nil { AppHaptics.lightImpact() }
                                progress = min(1, max(0, Double(value.location.x / width)))
                            }
                            .onEnded { value in
                                guard duration > 0, player.current?.id == trackID else { return }
                                let finalFraction = min(1, max(0, Double(value.location.x / width)))
                                player.seek(finalFraction * duration)
                            }
                    )
                    .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: dragging)
                }
                .frame(height: 24)
                .accessibilityElement()
                .accessibilityLabel("Позиция воспроизведения")
                .accessibilityValue("\(timeString(rawPosition)) из \(timeString(duration))")
                .accessibilityAdjustableAction { direction in
                    guard duration > 0, player.current?.id == trackID else { return }
                    let step = max(5, duration * 0.05)
                    switch direction {
                    case .increment: player.seek(min(duration, rawPosition + step))
                    case .decrement: player.seek(max(0, rawPosition - step))
                    @unknown default: break
                    }
                }

                HStack {
                    Text(timeString(rawPosition))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.54))

                    Spacer(minLength: 8)

                    Button(action: onTapSource) {
                        HStack(spacing: 4) {
                            Crossfade(id: sourceLabel) {
                                Text(sourceLabel)
                                    .lineLimit(1)
                            }
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.56))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .motion(value: sourceLabel)
                    }
                    .buttonStyle(LyricPressScaleStyle())
                    .accessibilityLabel("Источник текста: \(sourceLabel)")

                    Spacer(minLength: 8)

                    Text("−" + timeString(max(0, duration - rawPosition)))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.54))
                }
            }
        }
    }
}
