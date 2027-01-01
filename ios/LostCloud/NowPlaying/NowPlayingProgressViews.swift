import SwiftUI

struct MiniPlayerProgressLine: View {
    @ObservedObject var player: PlayerStore
    let trackID: String
    @ObservedObject var clock: PlaybackClock
    var isVisible: Bool = true
    @AppStorage(AppAccent.key) private var accentRGB = AppAccent.initial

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
                            .fill(AppAccent.color(accentRGB))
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
    @AppStorage(AppAccent.key) private var accentRGB = AppAccent.initial
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editing = false
    @State private var sliderValue: Double = 0
    @State private var shown = Shown()
    @State private var handover: Handover?

    /// The last values drawn for a track. A plain reference, so recording them publishes nothing.
    private final class Shown {
        var trackID: String?
        var fraction = 0.0
        var elapsed = 0.0
        var remaining = 0.0

        func record(_ id: String, fraction: Double, elapsed: Double, remaining: Double) {
            guard trackID == nil || trackID == id else { return }
            trackID = id
            self.fraction = fraction
            self.elapsed = elapsed
            self.remaining = remaining
        }
    }

    /// Carries the slider and both labels from the previous track to the new one.
    private struct Handover {
        static let duration: TimeInterval = 0.38
        let id = UUID()
        let fraction: Double
        let elapsed: Double
        let remaining: Double
        let start = Date()

        func weight(at date: Date) -> Double {
            let rest = 1 - min(1, max(0, date.timeIntervalSince(start) / Self.duration))
            return rest * rest * rest
        }
    }

    var body: some View {
        // Sample the AVPlayer audio clock at native refresh rate (60/120 Hz) while visible and playing
        // so the thumb never aliases against 50 ms (20 Hz) intervals on short tracks.
        let paused = (!player.isPlaying || editing || !isVisible) && handover == nil
        TimelineView(.animation(minimumInterval: nil, paused: paused)) { context in
            let duration = player.duration.isFinite ? max(0, player.duration) : 0
            let range = max(duration, 1)
            let actual = min(duration, max(0, editing ? sliderValue : player.displayPosition))
            let old = editing ? nil : handover
            let weight = old?.weight(at: context.date) ?? 0
            let fraction = (old?.fraction ?? 0) * weight + actual / range * (1 - weight)
            let position = fraction * range
            let elapsed = (old?.elapsed ?? 0) * weight + actual * (1 - weight)
            let remaining = (old?.remaining ?? 0) * weight + max(0, duration - actual) * (1 - weight)
            let elapsedWholeSeconds = Int(elapsed.rounded(.down))
            let remainingWholeSeconds = Int(remaining.rounded(.down))
            let _ = shown.record(trackID, fraction: fraction, elapsed: elapsed, remaining: remaining)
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
                    in: 0...range,
                    onEditingChanged: { active in
                        guard player.current?.id == trackID else { return }
                        if active {
                            handover = nil
                            sliderValue = player.displayPosition
                            editing = true
                        } else if editing {
                            player.seek(sliderValue)
                            editing = false
                        }
                    }
                )
                .disabled(duration <= 0)
                .tint(AppAccent.color(accentRGB))
                .accessibilityLabel("Позиция воспроизведения")
                .accessibilityValue("\(timeString(Double(elapsedWholeSeconds))) из \(timeString(duration))")

                NowPlayingTimeLabels(
                    elapsedSeconds: elapsedWholeSeconds,
                    remainingSeconds: remainingWholeSeconds
                )
                .equatable()
            }
        }
        .onChange(of: trackID) { id in
            editing = false
            let last = shown
            shown = Shown()
            shown.trackID = id
            guard isVisible, !reduceMotion, last.trackID != nil else {
                handover = nil
                return
            }
            let next = Handover(fraction: last.fraction, elapsed: last.elapsed, remaining: last.remaining)
            handover = next
            Task {
                try? await Task.sleep(nanoseconds: UInt64(Handover.duration * 1_000_000_000) + 30_000_000)
                if handover?.id == next.id { handover = nil }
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
