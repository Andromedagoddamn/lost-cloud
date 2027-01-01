import SwiftUI
import UIKit

// MARK: - System Share Sheet

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Morphing Play / Pause Silhouette

/// A single filled silhouette that splits along the center as play becomes pause.
struct PlayPauseGlyph: View {
    var playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PlayPauseShape(phase: playing ? 1 : 0)
            .fill(Color.primary)
            .animation(reduceMotion ? nil : .timingCurve(0.32, 0.02, 0.20, 1, duration: 0.28), value: playing)
            .accessibilityHidden(true)
    }
}

private struct PlayPauseShape: Shape {
    var phase: CGFloat
    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let phase = min(1, max(0, phase))
        func point(_ x: CGFloat, _ y: CGFloat, _ px: CGFloat, _ py: CGFloat) -> CGPoint {
            CGPoint(
                x: rect.minX + (x + (px - x) * phase) * rect.width,
                y: rect.minY + (y + (py - y) * phase) * rect.height
            )
        }
        var path = Path()
        if phase <= 0.001 {
            path.move(to: point(0.160, 0.160, 0.15, 0.16))
            path.addCurve(to: point(0.280, 0.0905, 0.22, 0.09),
                          control1: point(0.160, 0.0986, 0.15, 0.121),
                          control2: point(0.2264, 0.0601, 0.181, 0.09))
            path.addLine(to: point(0.8745, 0.4305, 0.78, 0.09))
            path.addCurve(to: point(0.9148, 0.500, 0.85, 0.16),
                          control1: point(0.8994, 0.4448, 0.819, 0.09),
                          control2: point(0.9148, 0.4713, 0.85, 0.121))
            path.addCurve(to: point(0.8745, 0.5695, 0.78, 0.91),
                          control1: point(0.9148, 0.5287, 0.85, 0.879),
                          control2: point(0.8994, 0.5552, 0.819, 0.91))
            path.addLine(to: point(0.280, 0.9095, 0.22, 0.91))
            path.addCurve(to: point(0.160, 0.840, 0.15, 0.84),
                          control1: point(0.2264, 0.9399, 0.181, 0.91),
                          control2: point(0.160, 0.9014, 0.15, 0.879))
            path.closeSubpath()
            return path
        }

        path.move(to: point(0.160, 0.160, 0.15, 0.16))
        path.addCurve(to: point(0.280, 0.0905, 0.22, 0.09),
                      control1: point(0.160, 0.0986, 0.15, 0.121),
                      control2: point(0.2264, 0.0601, 0.181, 0.09))
        path.addLine(to: point(0.47, 0.1993, 0.35, 0.09))
        path.addQuadCurve(to: point(0.47, 0.1993, 0.42, 0.16), control: point(0.47, 0.1993, 0.42, 0.09))
        path.addLine(to: point(0.47, 0.8007, 0.42, 0.84))
        path.addQuadCurve(to: point(0.47, 0.8007, 0.35, 0.91), control: point(0.47, 0.8007, 0.42, 0.91))
        path.addLine(to: point(0.280, 0.9095, 0.22, 0.91))
        path.addCurve(to: point(0.160, 0.840, 0.15, 0.84),
                      control1: point(0.2264, 0.9399, 0.181, 0.91),
                      control2: point(0.160, 0.9014, 0.15, 0.879))
        path.closeSubpath()

        path.move(to: point(0.47, 0.1993, 0.58, 0.16))
        path.addQuadCurve(to: point(0.47, 0.1993, 0.65, 0.09), control: point(0.47, 0.1993, 0.58, 0.09))
        path.addLine(to: point(0.8745, 0.4305, 0.78, 0.09))
        path.addCurve(to: point(0.9148, 0.500, 0.85, 0.16),
                      control1: point(0.8994, 0.4448, 0.819, 0.09),
                      control2: point(0.9148, 0.4713, 0.85, 0.121))
        path.addLine(to: point(0.9148, 0.500, 0.85, 0.84))
        path.addCurve(to: point(0.8745, 0.5695, 0.78, 0.91),
                      control1: point(0.9148, 0.5287, 0.85, 0.879),
                      control2: point(0.8994, 0.5552, 0.819, 0.91))
        path.addLine(to: point(0.47, 0.8007, 0.65, 0.91))
        path.addQuadCurve(to: point(0.47, 0.8007, 0.58, 0.84), control: point(0.47, 0.8007, 0.58, 0.91))
        path.closeSubpath()
        return path
    }
}

// MARK: - Shared Motion

enum AppMotion {
    static let standard = Animation.timingCurve(0.22, 0.78, 0.28, 1, duration: 0.28)
    static let fade = Animation.easeInOut(duration: 0.22)
    static let press = Animation.easeOut(duration: 0.14)
}

extension AnyTransition {
    /// Small symbols and indicators that replace each other in place.
    static let glyph = AnyTransition.scale(scale: 0.6).combined(with: .opacity)

    static func rise(_ distance: CGFloat = 14) -> AnyTransition {
        .offset(y: distance).combined(with: .opacity)
    }
}

/// Explicit counterpart of `motion(_:value:)` for changes made in actions and tasks.
@MainActor
func withMotion(_ animation: Animation = AppMotion.standard, _ changes: () -> Void) {
    withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : animation, changes)
}

private struct MotionModifier<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation
    let value: Value

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

private struct NumericTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.0, *), !reduceMotion {
            content.contentTransition(.numericText())
        } else {
            content
        }
    }
}

extension View {
    /// Animates changes caused by `value` only, and never under Reduce Motion.
    func motion<Value: Equatable>(_ animation: Animation = AppMotion.standard, value: Value) -> some View {
        modifier(MotionModifier(animation: animation, value: value))
    }

    /// Rolls digits when the surrounding transaction is animated.
    func rollingNumber() -> some View { modifier(NumericTransition()) }
}

/// Lets shapes and drawings morph from one set of numbers to another.
/// When the sets differ in length, the shorter one is stretched to the longer one.
struct AnimatableVector: VectorArithmetic {
    var values: [Double]

    static var zero: AnimatableVector { AnimatableVector(values: []) }

    static func + (left: AnimatableVector, right: AnimatableVector) -> AnimatableVector {
        combine(left, right, +)
    }

    static func - (left: AnimatableVector, right: AnimatableVector) -> AnimatableVector {
        combine(left, right, -)
    }

    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }

    mutating func scale(by factor: Double) {
        for index in values.indices { values[index] *= factor }
    }

    private static func combine(
        _ left: AnimatableVector,
        _ right: AnimatableVector,
        _ operation: (Double, Double) -> Double
    ) -> AnimatableVector {
        let count = max(left.values.count, right.values.count)
        return AnimatableVector(
            values: zip(left.stretched(to: count), right.stretched(to: count)).map { operation($0, $1) }
        )
    }

    private func stretched(to count: Int) -> [Double] {
        guard values.count != count else { return values }
        guard values.count > 1 else { return Array(repeating: values.first ?? 0, count: count) }
        let step = Double(values.count - 1) / Double(count - 1)
        return (0..<count).map { index in
            let position = Double(index) * step
            let lower = min(Int(position), values.count - 2)
            return values[lower] + (values[lower + 1] - values[lower]) * (position - Double(lower))
        }
    }
}

/// Crossfades whole versions of its content. Use where the text itself changes,
/// because a plain `Text` swap has no transition of its own before iOS 16.
struct Crossfade<ID: Hashable, Content: View>: View {
    let id: ID
    var alignment: Alignment = .center
    var animation: Animation = AppMotion.standard
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack(alignment: alignment) {
            content()
                .id(id)
                .transition(.opacity)
        }
        .motion(animation, value: id)
    }
}

/// Fades rows in after a reshuffle too large to follow row by row.
/// Keep it in `@State` so that only the rows observe it, never the list around them.
@MainActor
final class RowsReveal: ObservableObject {
    @Published private(set) var opacity = 1.0

    func play() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        opacity = 0
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.25)) { self.opacity = 1 }
        }
    }
}

struct RowsRevealEffect: ViewModifier {
    @ObservedObject var reveal: RowsReveal

    func body(content: Content) -> some View { content.opacity(reveal.opacity) }
}

/// Dims and slightly shrinks a control while the finger is on it.
struct PressFeedback: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pressed: Bool
    var scale: CGFloat = 0.94
    var dim: Double = 0.7

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed && !reduceMotion ? scale : 1)
            .opacity(pressed ? dim : 1)
            .animation(AppMotion.press, value: pressed)
    }
}

// MARK: - Inline Error Row & Delayed Spinner

struct InlineErrorRow: View {
    let message: String
    var icon: String = "exclamationmark.triangle.fill"
    var tint: Color = .orange
    var actionTitle: String = "Повторить"
    var onAction: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(tint)
            Text(message)
                .font(.footnote)
                .foregroundColor(.secondary)
                .lineLimit(3)
            Spacer(minLength: 8)
            if let onAction {
                Button(actionTitle, action: onAction)
                    .font(.footnote.weight(.semibold))
            }
        }
        .padding(.vertical, 2)
    }
}

struct DelayedLoadingSpinner: View {
    let fallbackDuration: Double?
    @State private var showSpinner = false

    var body: some View {
        ZStack(alignment: .trailing) {
            if showSpinner {
                ProgressView()
                    .transition(.glyph)
            } else if let fallbackDuration, fallbackDuration > 0 {
                Text(timeString(fallbackDuration))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
                    .transition(.opacity)
            }
        }
        .task {
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            withMotion { showSpinner = true }
        }
    }
}

// MARK: - Selection Motion & Track Row Views

enum SelectionMotion {
    static let animation = Animation.timingCurve(0.22, 0.78, 0.28, 1, duration: 0.24)
}

struct SelectionIndicatorBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Pure value-type list cell so SwiftUI skips diffing unchanged rows during 120 Hz scrolling.
struct TrackRowCell: View, Equatable {
    static let spacing: CGFloat = 12
    let trackID: String
    let title: String
    let artist: String
    let duration: Double?
    let isCurrent: Bool
    let phase: PlaybackPhase
    let errorMessage: String?
    let isOffline: Bool
    let isDownloading: Bool
    let isPinned: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let artworkLocal: URL?
    let artworkRemote: URL?

    var body: some View {
        HStack(spacing: Self.spacing) {
            if isSelecting {
                ZStack {
                    Image(systemName: "circle")
                        .foregroundColor(.secondary)
                        .opacity(isSelected ? 0 : 1)
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(libraryAccent)
                        .scaleEffect(isSelected ? 1 : 0.55)
                        .opacity(isSelected ? 1 : 0)
                }
                .font(.title3)
                .anchorPreference(key: SelectionIndicatorBounds.self, value: .bounds) { $0 }
                .accessibilityHidden(true)
                .transition(.scale(scale: 0.55).combined(with: .opacity))
            }
            DirectTrackArtwork(trackID: trackID, local: artworkLocal, remote: artworkRemote)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .foregroundColor(isCurrent ? libraryAccent : .primary)
                HStack(spacing: 5) {
                    Text(artist).lineLimit(1)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundColor(libraryAccent)
                            .accessibilityHidden(true)
                            .transition(.glyph)
                    }
                    if isOffline {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption2)
                            .accessibilityHidden(true)
                            .transition(.glyph)
                    }
                }
                .font(.subheadline)
                .foregroundColor(.secondary)
                if isCurrent && phase == .failed {
                    let reason = errorMessage.flatMap { $0.isEmpty ? nil : $0 } ?? "Ошибка воспроизведения"
                    Text(reason)
                        .font(.caption)
                        .foregroundColor(.red)
                        .lineLimit(2)
                        .transition(.opacity)
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                if isDownloading {
                    ProgressView()
                        .accessibilityHidden(true)
                        .transition(.glyph)
                }
                ZStack(alignment: .trailing) { trailingStatus }
            }
        }
        .motion(value: StatusKey(
            isCurrent: isCurrent,
            phase: phase,
            isOffline: isOffline,
            isDownloading: isDownloading,
            isPinned: isPinned
        ))
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityStatus)
        .accessibilityAddTraits(isSelecting && isSelected ? .isSelected : [])
    }

    private struct StatusKey: Equatable {
        let isCurrent: Bool
        let phase: PlaybackPhase
        let isOffline: Bool
        let isDownloading: Bool
        let isPinned: Bool
    }

    @ViewBuilder
    private var trailingStatus: some View {
        if isCurrent {
            switch phase {
            case .loading:
                DelayedLoadingSpinner(fallbackDuration: duration)
                    .transition(.opacity)
            case .playing:
                Image(systemName: "waveform")
                    .foregroundColor(libraryAccent)
                    .accessibilityHidden(true)
                    .transition(.glyph)
            case .paused:
                Image(systemName: "pause.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(libraryAccent)
                    .accessibilityHidden(true)
                    .transition(.glyph)
            case .failed:
                HStack(spacing: 3) {
                    Image(systemName: "arrow.clockwise")
                    Text("Повторить")
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(libraryAccent)
                .accessibilityHidden(true)
                .transition(.glyph)
            case .idle:
                if !isDownloading { durationText }
            }
        } else if !isDownloading {
            durationText
        }
    }

    @ViewBuilder
    private var durationText: some View {
        if let duration, duration > 0 {
            Text(timeString(duration))
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
                .transition(.opacity)
        }
    }

    private var accessibilityStatus: String {
        var parts: [String] = []
        if isSelecting {
            parts.append(isSelected ? "Выбрано" : "Не выбрано")
        }
        if isCurrent {
            switch phase {
            case .playing: parts.append("Играет")
            case .paused: parts.append("На паузе")
            case .loading: parts.append("Загрузка, нажмите, чтобы остановить")
            case .failed: parts.append("Нажмите, чтобы повторить")
            case .idle: break
            }
        }
        if isPinned { parts.append("Закреплено") }
        if isOffline { parts.append("На устройстве") }
        if isDownloading { parts.append("Сохраняется на устройство") }
        return parts.joined(separator: ", ")
    }
}

/// Unified lazy track row host observing ONLY `PlaybackRowState` so row indicators
/// update visible cells without re-evaluating parent lists on play/pause/download/sleep timer ticks.
struct PlaybackTrackRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let track: Track
    let remoteArtwork: URL?
    let player: PlayerStore
    @ObservedObject var rowState: PlaybackRowState
    var isPinned: Bool = false
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var animateSelection: Bool = false

    init(
        track: Track,
        remoteArtwork: URL?,
        player: PlayerStore,
        isPinned: Bool = false,
        isSelecting: Bool = false,
        isSelected: Bool = false,
        animateSelection: Bool = false
    ) {
        self.track = track
        self.remoteArtwork = remoteArtwork
        self.player = player
        self._rowState = ObservedObject(wrappedValue: player.rowState)
        self.isPinned = isPinned
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.animateSelection = animateSelection
    }

    init(track: Track, library: LibraryStore, player: PlayerStore) {
        self.init(
            track: track,
            remoteArtwork: ArtworkLoader.remoteURL(for: track, library: library),
            player: player
        )
    }

    var body: some View {
        let isCurrent = rowState.currentID == track.id
        let phase: PlaybackPhase = isCurrent ? rowState.phase : .idle
        let cell = TrackRowCell(
            trackID: track.id,
            title: track.title,
            artist: track.artist,
            duration: track.duration,
            isCurrent: isCurrent,
            phase: phase,
            errorMessage: phase == .failed ? player.errorMessage : nil,
            isOffline: rowState.offlineIDs.contains(track.id),
            isDownloading: rowState.downloadingIDs.contains(track.id),
            isPinned: isPinned,
            isSelecting: isSelecting,
            isSelected: isSelected,
            artworkLocal: player.offlineArtworkURL(for: track),
            artworkRemote: remoteArtwork
        ).equatable()

        if animateSelection {
            cell
                .animation(reduceMotion ? nil : SelectionMotion.animation, value: isSelecting)
                .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.78), value: isSelected)
        } else {
            cell
        }
    }
}

struct TrackActions: View {
    let track: Track
    let library: LibraryStore
    let player: PlayerStore
    let queue: [Track]
    var delete: (() -> Void)? = nil
    var artist: (() -> Void)? = nil
    var station: (() -> Void)? = nil
    var isPinned: Bool = false
    var togglePin: (() -> Void)? = nil

    var body: some View {
        let primary: (title: String, icon: String) = {
            guard player.current?.id == track.id else {
                return ("Воспроизвести", "play")
            }
            switch player.phase {
            case .playing: return ("Пауза", "pause")
            case .loading: return ("Остановить загрузку", "stop.circle")
            case .paused: return ("Продолжить", "play")
            case .failed: return ("Повторить", "arrow.clockwise")
            case .idle: return ("Воспроизвести", "play")
            }
        }()

        Button {
            AppHaptics.selection()
            player.activate(track, within: queue, using: library)
        } label: {
            Label(primary.title, systemImage: primary.icon)
        }

        Button {
            AppHaptics.selection()
            player.playNext(track, using: library)
        } label: {
            Label("Воспроизвести следующим", systemImage: "text.insert")
        }

        if let station {
            Button {
                AppHaptics.selection()
                station()
            } label: {
                Label("Станция", systemImage: "dot.radiowaves.left.and.right")
            }
        }

        if let artist {
            Button {
                AppHaptics.selection()
                artist()
            } label: {
                Label("Исполнитель", systemImage: "person.crop.circle")
            }
        }

        if let togglePin {
            Button {
                AppHaptics.selection()
                togglePin()
            } label: {
                Label(isPinned ? "Открепить" : "Закрепить вверху", systemImage: isPinned ? "pin.slash" : "pin")
            }
        }

        if player.isOffline(track) {
            if player.isAutomatic(track) {
                Button {
                    AppHaptics.selection()
                    player.pin(track)
                } label: {
                    Label("Хранить постоянно", systemImage: "checkmark.circle")
                }
            }
            Button {
                AppHaptics.selection()
                player.requestRemoval(track)
            } label: {
                Label("Убрать с устройства", systemImage: "minus.circle")
            }
        } else if player.downloadingIDs.contains(track.id) {
            Button {
                AppHaptics.selection()
                player.cancelDownload(track)
            } label: {
                Label("Отменить загрузку", systemImage: "xmark.circle")
            }
        } else {
            Button {
                AppHaptics.selection()
                Task { await player.download(track, using: library) }
            } label: {
                Label("Сохранить на устройство", systemImage: "arrow.down.circle")
            }
        }

        if let delete {
            Button(role: .destructive) {
                AppHaptics.selection()
                delete()
            } label: {
                Label("Удалить из архива", systemImage: "trash")
            }
            .disabled(library.status?.syncRunning == true)
        } else if library.track(withID: track.id) == nil {
            switch library.archiveState(track) {
            case .saving:
                Button {} label: {
                    Label("Сохраняем…", systemImage: "clock")
                }
                .disabled(true)
            case .saved:
                EmptyView()
            case .failed:
                Button {
                    AppHaptics.selection()
                    Task { await library.save(track) }
                } label: {
                    Label("Повторить добавление в архив", systemImage: "arrow.clockwise")
                }
            case .idle:
                Button {
                    AppHaptics.selection()
                    Task { await library.save(track) }
                } label: {
                    Label("Добавить в архив", systemImage: "plus")
                }
            }
        }
    }
}
