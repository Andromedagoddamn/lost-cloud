import SwiftUI

/// Observes only `SleepTimerController` so 1 Hz sleep timer updates never re-render `PlayerTransition`.
struct NowPlayingTopBar: View {
    @ObservedObject var sleepTimer: SleepTimerController
    let width: CGFloat
    let onOpenQueue: () -> Void
    let onRevealInLibrary: () -> Void
    let onOpenEqualizer: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let timerLabel = sleepTimer.label, !timerLabel.isEmpty {
                Button {
                    AppHaptics.lightImpact()
                    onOpenQueue()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "moon.zzz.fill")
                            .font(.caption.weight(.semibold))
                        Text(timerLabel)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .lineLimit(1)
                    }
                    .foregroundColor(libraryAccent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(libraryAccent.opacity(0.16), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Таймер сна: \(timerLabel)")
                .accessibilityHint("Открыть очередь и таймер сна")
            }

            Spacer(minLength: 8)

            Menu {
                Button(action: onRevealInLibrary) {
                    Label("Показать в медиатеке", systemImage: "music.note.list")
                }
                Button(action: onOpenEqualizer) {
                    Label("Эквалайзер", systemImage: "slider.vertical.3")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Действия с треком")
        }
        .frame(width: width, height: 44)
    }
}

struct NowPlayingErrorBanner: View {
    let message: String?
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundColor(libraryAccent)
                .accessibilityHidden(true)
            Text(message?.isEmpty == false ? (message ?? "") : "Не удалось воспроизвести")
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                AppHaptics.lightImpact()
                onRetry()
            } label: {
                Text("Повторить")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .background(libraryAccent, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Повторить воспроизведение")
        }
    }
}

struct NowPlayingTransportRow: View {
    let phase: PlaybackPhase
    let hasNext: Bool
    let compact: Bool
    let reduceMotion: Bool
    let primaryLabel: String
    let onPrevious: () -> Void
    let onPrimary: () -> Void
    let onNext: () -> Void

    var body: some View {
        let isPlaying = phase == .playing
        let isLoading = phase == .loading
        let isFailed = phase == .failed
        let sideSize: CGFloat = compact ? 48 : 54
        let centerSize: CGFloat = compact ? 54 : 64
        let sideIcon: CGFloat = compact ? 22 : 26
        let centerGlyph: CGFloat = compact ? 26 : 32

        HStack(spacing: compact ? 26 : 34) {
            Button {
                AppHaptics.lightImpact()
                onPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: sideIcon, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(width: sideSize, height: sideSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Предыдущий трек")

            Button(action: onPrimary) {
                PlayerControlGlyph(
                    playing: isPlaying,
                    loading: isLoading,
                    failed: isFailed,
                    showSpinner: false,
                    glyphSize: centerGlyph
                )
                .frame(width: centerSize, height: centerSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isLoading)
            .accessibilityHidden(isLoading)
            .opacity(isLoading ? 0 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: isLoading)
            .accessibilityLabel(primaryLabel)

            Button {
                AppHaptics.lightImpact()
                onNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: sideIcon, weight: .semibold))
                    .foregroundColor(.primary)
                    .opacity(hasNext ? 1 : 0.30)
                    .frame(width: sideSize, height: sideSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasNext)
            .accessibilityLabel("Следующий трек")
        }
    }
}

struct NowPlayingExtrasRow: View {
    let shuffle: Bool
    let repeatMode: PlaybackRepeatMode
    let preparingShare: Bool
    let width: CGFloat
    let onOpenLyrics: (Bool) -> Void
    let onOpenQueue: () -> Void
    let onToggleShuffle: () -> Void
    let onCycleRepeat: () -> Void
    let onShareFile: () -> Void
    let onShareLink: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "quote.bubble")
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .gesture(LongPressGesture(minimumDuration: 0.55).exclusively(before: TapGesture()).onEnded { result in
                    AppHaptics.lightImpact()
                    switch result {
                    case .first: onOpenLyrics(true)
                    case .second: onOpenLyrics(false)
                    }
                })
                .accessibilityLabel("Текст песни")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onOpenLyrics(false) }
                .accessibilityAction(named: Text("Выбрать источник текста")) { onOpenLyrics(true) }

            Spacer(minLength: 0)

            Button {
                AppHaptics.lightImpact()
                onOpenQueue()
            } label: {
                Image(systemName: "list.bullet")
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Очередь")

            Spacer(minLength: 0)

            Button {
                AppHaptics.lightImpact()
                onToggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .foregroundColor(shuffle ? libraryAccent : .secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Перемешивание")
            .accessibilityValue(shuffle ? "Включено" : "Выключено")

            Spacer(minLength: 0)

            Button {
                AppHaptics.lightImpact()
                onCycleRepeat()
            } label: {
                Image(systemName: repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundColor(repeatMode == .off ? .secondary : libraryAccent)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Повтор")
            .accessibilityValue(repeatMode.accessibilityValue)

            Spacer(minLength: 0)

            Menu {
                Button(action: onShareFile) { Label("Отправить файл", systemImage: "waveform") }
                Button(action: onShareLink) { Label("Отправить ссылку", systemImage: "link") }
            } label: {
                if preparingShare {
                    ProgressView().frame(width: 44, height: 44)
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundStyle(Color.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
            .tint(.secondary)
            .disabled(preparingShare)
            .accessibilityLabel("Поделиться")
        }
        .font(.title3)
        .frame(width: width, height: 44)
    }
}

struct NowPlayingCover: View {
    let trackID: String
    let artworkLocal: URL?
    let artworkRemote: URL?
    let size: CGFloat
    let progress: CGFloat
    let isCurrent: Bool
    let phase: PlaybackPhase
    let showsLoadingIndicator: Bool
    let reduceMotion: Bool

    var body: some View {
        let corner: CGFloat = 22
        let isPlaying = phase == .playing
        let isLoading = phase == .loading
        let isFailed = phase == .failed
        let expandedOverlayVisibility = max(0, (progress - 0.65) / 0.35)
        let showSpinner = isCurrent && isLoading && showsLoadingIndicator && progress > 0.65
        let showPausedScrim = isCurrent && !isPlaying && !isLoading && !isFailed
        let showFailedScrim = isCurrent && isFailed
        let showScrim = showPausedScrim || showFailedScrim
        let scrimOpacity = showScrim ? expandedOverlayVisibility : 0

        DirectTrackArtwork(
            trackID: trackID,
            local: artworkLocal,
            remote: artworkRemote,
            size: size,
            corner: corner,
            preferredPixels: 1024
        )
        .equatable()
        .overlay {
            ZStack {
                RoundedRectangle(cornerRadius: corner, style: .continuous).fill(.black.opacity(0.50))
                if showFailedScrim {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: min(44, size * 0.18), weight: .semibold))
                        .foregroundColor(.white)
                } else {
                    PlayPauseGlyph(playing: false)
                        .environment(\.colorScheme, .dark)
                        .frame(width: min(58, size * 0.22), height: min(58, size * 0.22))
                }
            }
            .opacity(scrimOpacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: showScrim)
            .overlay {
                if showSpinner {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.large)
                        .tint(.white)
                        .shadow(color: .black.opacity(0.75), radius: 3)
                        .opacity(expandedOverlayVisibility)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: showSpinner)
            .allowsHitTesting(false)
        }
    }
}
