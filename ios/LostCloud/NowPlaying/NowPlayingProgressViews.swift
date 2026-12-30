import SwiftUI

struct MiniPlayerProgressLine: View {
    @ObservedObject var player: PlayerStore
    let trackID: String
    @ObservedObject var clock: PlaybackClock
    var isVisible: Bool = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 10, paused: !player.isPlaying || !isVisible)) { _ in
            let duration = player.duration.isFinite ? player.duration : 0
            if duration > 0, player.current?.id == trackID {
                let position = min(duration, max(0, player.displayPosition))
                let fraction = min(1, max(0, position / duration))
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.primary.opacity(0.10))
                        Rectangle()
                            .fill(libraryAccent)
                            .frame(width: proxy.size.width * CGFloat(fraction))
                    }
                }
                .frame(height: 2)
            } else {
                Color.clear.frame(height: 0)
            }
        }
    }
}

struct NowPlayingProgress: View {
    @ObservedObject var player: PlayerStore
    let trackID: String
    @ObservedObject var clock: PlaybackClock
    var isVisible: Bool = true
    @State private var editing = false
    @State private var sliderValue: Double = 0

    var body: some View {
        // Sample the AVPlayer audio clock at native refresh rate (60/120 Hz) while visible and playing
        // so the thumb never aliases against 50 ms (20 Hz) intervals on short tracks.
        TimelineView(.animation(minimumInterval: nil, paused: !player.isPlaying || editing || !isVisible)) { _ in
            let duration = player.duration.isFinite ? max(0, player.duration) : 0
            let position = min(duration, max(0, editing ? sliderValue : player.displayPosition))
            let elapsedWholeSeconds = Int(position.rounded(.down))
            let remainingWholeSeconds = Int(max(0, duration - position).rounded(.down))
            VStack(spacing: 3) {
                Slider(
                    value: Binding(
                        get: { position },
                        set: { value in
                            guard player.current?.id == trackID else { return }
                            sliderValue = value
                            if !editing { player.seek(value) }
                        }
                    ),
                    in: 0...max(duration, 1),
                    onEditingChanged: { active in
                        guard player.current?.id == trackID else { return }
                        if active {
                            sliderValue = player.displayPosition
                            editing = true
                        } else if editing {
                            player.seek(sliderValue)
                            editing = false
                        }
                    }
                )
                .disabled(duration <= 0)
                .tint(libraryAccent)
                .accessibilityLabel("Позиция воспроизведения")
                .accessibilityValue("\(timeString(Double(elapsedWholeSeconds))) из \(timeString(duration))")

                NowPlayingTimeLabels(
                    elapsedSeconds: elapsedWholeSeconds,
                    remainingSeconds: remainingWholeSeconds
                )
                .equatable()
            }
        }
    }
}

private struct NowPlayingTimeLabels: View, Equatable {
    let elapsedSeconds: Int
    let remainingSeconds: Int

    var body: some View {
        HStack {
            Text(timeString(Double(elapsedSeconds)))
            Spacer()
            Text("−" + timeString(Double(remainingSeconds)))
        }
        .font(.caption.monospacedDigit())
        .foregroundColor(.secondary)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
