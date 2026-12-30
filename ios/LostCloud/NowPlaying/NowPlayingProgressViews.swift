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
        // Sample the actual AVPlayer audio clock smoothly up to 20 fps while visible and playing.
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !player.isPlaying || editing || !isVisible)) { _ in
            let duration = player.duration.isFinite ? max(0, player.duration) : 0
            let position = min(duration, max(0, editing ? sliderValue : player.displayPosition))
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
                .accessibilityValue("\(timeString(position)) из \(timeString(duration))")

                HStack {
                    Text(timeString(position))
                    Spacer()
                    Text("−" + timeString(max(0, duration - position)))
                }
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}
