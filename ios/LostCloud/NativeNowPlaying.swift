import SwiftUI
import UIKit

private let nowPlayingAccent = Color(red: 0.92, green: 0.35, blue: 0.21)

// A single set of artwork, labels and play control is laid out between the two states.
struct PlayerTransition: View {
    let library: LibraryStore
    @ObservedObject var player: PlayerStore
    let miniFrame: CGRect

    @EnvironmentObject private var router: LibraryRouter
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .title2) private var scaledTitleSize: CGFloat = 22
    @ScaledMetric(relativeTo: .callout) private var scaledArtistSize: CGFloat = 16

    @State private var progress: CGFloat = 0
    @GestureState private var dragTouchActive = false
    @State private var dragStart: CGFloat?
    @State private var dragTrackID: String?
    @State private var dragDismissedKeyboard = false
    @State private var artistTrack: Track?
    @State private var haptics = PlayerTransitionHaptics()
    @State private var dragHapticsActive = false
    @State private var miniOffset: CGFloat = 0
    @State private var pendingPage: PendingPage?
    @State private var furthestDrag: CGFloat = 0
    @State private var touchBeganAt = Date.distantPast
    @State private var lyricsPresentation: LyricsPresentation?
    @State private var soundPage: SoundPage?
    @State private var showingQueue = false
    @State private var share: ShareItem?
    @State private var preparingShare = false
    @State private var shareError: String?
    @State private var shareTemporaryDirectory: URL?
    @State private var paletteEntry: (key: String, palette: ArtworkPalette)?
    @State private var lastReportedExpanded = false

    private struct PendingPage {
        let id = UUID()
        let from: String?
        let to: String
        let forward: Bool
    }

    private enum LyricsPresentation: Int, Identifiable {
        case reader, sources
        var id: Int { rawValue }
    }

    private struct PaletteTaskKey: Equatable {
        let sourceKey: String
        let active: Bool
    }

    private var isPhasePlaying: Bool {
        if case .playing = player.phase { return true }
        return false
    }

    private var isPhaseLoading: Bool {
        if case .loading = player.phase { return true }
        return false
    }

    private var isPhaseFailed: Bool {
        if case .failed = player.phase { return true }
        return false
    }

    private var repeatAccessibilityValue: String {
        switch player.repeatMode {
        case .off: return "Выключен"
        case .all: return "Повтор всех треков"
        case .one: return "Повтор одного трека"
        }
    }

    private var primaryControlLabel: String {
        if isPhaseFailed { return "Повторить воспроизведение" }
        if isPhasePlaying || isPhaseLoading { return "Пауза" }
        return "Воспроизвести"
    }

    private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    private var transitionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.48, dampingFraction: 0.86)
    }

    var body: some View {
        GeometryReader { geo in
            if let track = player.current {
                let size = geo.size
                let rootOrigin = geo.frame(in: .global).origin
                let localMini = CGRect(
                    x: miniFrame.minX - rootOrigin.x,
                    y: miniFrame.minY - rootOrigin.y,
                    width: miniFrame.width,
                    height: miniFrame.height
                )
                let p = min(1, max(0, progress))
                // Keep the initiating gesture mounted until release, even at the opposite endpoint.
                let draggingMini = dragStart == 0
                let draggingExpanded = dragStart == 1
                let compactScreen = size.height < 640 || size.width < 360
                let expandedTitleSize = min(compactScreen ? 25 : 28, max(19, scaledTitleSize))
                let expandedArtistSize = min(compactScreen ? 18 : 20, max(14, scaledArtistSize))
                let miniTitleSize = min(17, max(14, scaledTitleSize * 0.68))

                let layout = PlayerExpandedLayout(
                    size: size,
                    titleSize: expandedTitleSize,
                    artistSize: expandedArtistSize,
                    hasError: isPhaseFailed, twoLines: reduceMotion
                )
                let artSize = layout.artSize
                let detailWidth = layout.detailWidth
                let artX = layout.artX
                let detailX = layout.detailX
                let artY = layout.artY
                let curtainWidth = max(1, min(76, artX - artSize / 2, size.width - artX - artSize / 2))
                let coverPageWidth = artSize + curtainWidth
                let curtainStrength = min(1, max(0, (p - 0.85) / 0.15))

                let miniHeight: CGFloat = 60
                let rawMiniWidth = localMini.width > 40 ? localMini.width - 20 : size.width - 20
                let miniWidth = min(max(0, size.width - 20), max(0, rawMiniWidth))
                let minCenterX = miniWidth / 2 + 10
                let maxCenterX = max(minCenterX, size.width - miniWidth / 2 - 10)
                let miniCenterX = min(maxCenterX, max(minCenterX, localMini.midX))
                let rawMiniCenterY = localMini.maxY - miniHeight / 2 - 8
                let miniCenterY = min(size.height - miniHeight / 2 - 8, max(miniHeight / 2 + 8, rawMiniCenterY))
                let miniLeft = miniCenterX - miniWidth / 2
                let miniRight = miniCenterX + miniWidth / 2
                let miniArtX = miniLeft + 12 + 22
                let miniPlayWidth = min(112, max(60, miniWidth * 0.28))
                let miniPlayRight = miniRight - 4
                let miniPlayX = miniPlayRight - miniPlayWidth / 2
                let miniTextX = miniArtX + 22 + 10
                let miniTextWidth = max(40, miniPlayRight - miniPlayWidth - 8 - miniTextX)

                let artScale = mix(44 / max(1, artSize), 1.0, p)
                let textScale = mix(miniTitleSize / max(1, expandedTitleSize), 1.0, p)
                let currentTextWidth = mix(miniTextWidth, detailWidth, p)
                let currentTextX = mix(miniTextX + miniTextWidth / 2, detailX, p)
                let currentTitleY = mix(miniCenterY - 1, layout.titleY, p)
                let showCurtainMask = p > 0.85 && abs(miniOffset) > 0.5

                let expandedHit = p > 0.95 || draggingExpanded
                let miniHit = p < 0.5 || draggingMini
                let playHit = p < 0.1 || draggingMini
                let artistHit = p > 0.5 || draggingExpanded
                let currentArtSize = mix(44, artSize, p)
                let uiActive = scenePhase == .active
                let settled = (p < 0.01 || p > 0.99) && !dragTouchActive && abs(miniOffset) < 0.5
                let marqueeActive = isPhasePlaying && settled && uiActive
                let artworkURLs = ArtworkLoader.urls(for: track, library: library, player: player)
                let paletteSourceKey = ArtworkPaletteStore.sourceKey(local: artworkURLs.local, remote: artworkURLs.remote)
                    ?? "track:\(track.id)"
                let activePalette: ArtworkPalette? = {
                    if let entry = paletteEntry, entry.key == paletteSourceKey { return entry.palette }
                    return ArtworkPaletteStore.cached(local: artworkURLs.local, remote: artworkURLs.remote)
                }()
                let showMiniErrorSubtitle = isPhaseFailed && p < 0.35

                ZStack {
                    if p > 0.01 || draggingExpanded {
                        ZStack {
                            Color(uiColor: .lostCloudCanvas)
                            PlayerAmbientBackground(
                                palette: activePalette,
                                scheme: scheme,
                                reduceMotion: reduceMotion
                            )
                            .opacity(max(0, (p - 0.15) / 0.85))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                        .gesture(dragGesture(height: size.height, coverPageWidth: coverPageWidth) { expanded in
                            if expanded { setExpanded(false, tapped: true) }
                        })
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Свернуть плеер")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { setExpanded(false, tapped: true) }
                        .accessibilityHidden(p < 0.95)
                        .ignoresSafeArea()
                        .opacity(p)
                    }

                    if p < 0.01, miniOffset != 0,
                       let neighbor = player.swipeNeighbor(forward: miniOffset < 0) {
                        MiniNeighborCard(track: neighbor, library: library, player: player, playing: isPhasePlaying)
                            .frame(width: miniWidth, height: miniHeight)
                            .position(x: miniCenterX + miniOffset + (miniOffset < 0 ? size.width : -size.width), y: miniCenterY)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }

                    // Unmount CABackdropLayer (.regularMaterial) once expanded so GPU stops live backdrop blur sampling.
                    if p < 0.99 || draggingMini {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(.regularMaterial)
                            .overlay(alignment: .bottom) {
                                MiniPlayerProgressLine(
                                    player: player,
                                    trackID: track.id,
                                    isPlaying: isPhasePlaying,
                                    isActive: uiActive && p < 0.05 && !dragTouchActive
                                )
                                .id(track.id)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .frame(width: miniWidth, height: miniHeight)
                            .scaleEffect(1 + 0.03 * p)
                            .opacity(max(0, 1 - p * 2.2))
                            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .gesture(
                                dragGesture(height: size.height) { _ in setExpanded(true, tapped: true) },
                                including: miniHit ? .all : .none
                            )
                            .accessibilityAction { setExpanded(true, tapped: true) }
                            .accessibilityLabel("Открыть плеер")
                            .accessibilityValue(
                                isPhaseFailed
                                    ? "\(track.title), \(track.artist), \(player.errorMessage ?? "Ошибка воспроизведения")"
                                    : "\(track.title), \(track.artist)"
                            )
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHidden(p > 0.5)
                            .allowsHitTesting(miniHit)
                            .position(x: miniCenterX + miniOffset * (1 - p), y: miniCenterY)
                    }

                    // Purely visual artwork layer — never intercepts touches in any state.
                    ZStack {
                        if showCurtainMask {
                            ForEach(0..<2, id: \.self) { side in
                                let forward = side == 1
                                if let neighbor = player.swipeNeighbor(forward: forward) {
                                    cover(neighbor, size: artSize, progress: 1, isCurrent: false)
                                        .position(x: artX + miniOffset + (forward ? coverPageWidth : -coverPageWidth), y: artY)
                                        .opacity(curtainStrength * min(1, max(0, (forward ? -miniOffset : miniOffset) / 24)))
                                        .transition(.identity)
                                }
                            }
                        }
                        // Pre-composited static-radius shadow faded via GPU alpha (never animate shadow radius).
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(Color.black)
                            .frame(width: artSize, height: artSize)
                            .shadow(color: .black.opacity(0.24), radius: 22, y: 10)
                            .opacity(p)
                            .scaleEffect(artScale)
                            .frame(width: currentArtSize, height: currentArtSize)
                            .position(x: mix(miniArtX, artX, p) + miniOffset, y: mix(miniCenterY, artY, p))

                        cover(track, size: artSize, progress: p, isCurrent: true)
                            .scaleEffect(artScale)
                            .frame(width: currentArtSize, height: currentArtSize)
                            .position(x: mix(miniArtX, artX, p) + miniOffset, y: mix(miniCenterY, artY, p))
                    }
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .modifier(OptionalCoverCurtainMask(
                        active: showCurtainMask,
                        center: artX,
                        coverWidth: artSize,
                        fadeWidth: curtainWidth,
                        viewportWidth: size.width,
                        strength: curtainStrength
                    ))

                    if expandedHit {
                        Color.clear
                            .frame(width: artSize, height: artSize)
                            .contentShape(Rectangle())
                            .gesture(dragGesture(height: size.height, coverPageWidth: coverPageWidth) { expanded in
                                if expanded { handlePrimaryAction(for: track) }
                                else { setExpanded(true, tapped: true) }
                            })
                            .accessibilityLabel(primaryControlLabel)
                            .accessibilityValue(isPhaseLoading ? "Загрузка" : "")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { handlePrimaryAction(for: track) }
                            .accessibilityAction(named: Text("Следующий трек")) {
                                guard player.swipeNeighbor(forward: true) != nil else { return }
                                triggerLightHaptic()
                                player.next()
                            }
                            .accessibilityAction(named: Text("Предыдущий трек")) {
                                triggerLightHaptic()
                                player.previous()
                            }
                            .position(x: mix(miniArtX, artX, p) + miniOffset, y: mix(miniCenterY, artY, p))
                    }

                    // GPU-only scaleEffect avoids CoreText glyph re-rasterization across 60+ intermediate font sizes.
                    VStack(alignment: .leading, spacing: 4) {
                        PlayerMarqueeText(
                            text: track.title,
                            trackID: track.id,
                            font: .system(size: expandedTitleSize, weight: .bold),
                            active: marqueeActive,
                            lineLimitWhenStatic: reduceMotion && p > 0.8 && !layout.wide ? 2 : 1
                        )
                        .allowsHitTesting(false)

                        Text(showMiniErrorSubtitle ? (player.errorMessage ?? "Ошибка воспроизведения") : track.artist)
                            .font(.system(size: expandedArtistSize, weight: .medium))
                            .foregroundColor(showMiniErrorSubtitle ? nowPlayingAccent : .secondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .gesture(
                                dragGesture(height: size.height, coverPageWidth: coverPageWidth) { expanded in
                                    if expanded { artistTrack = track }
                                    else { setExpanded(true, tapped: true) }
                                },
                                including: artistHit ? .all : .none
                            )
                            .accessibilityLabel(track.artist)
                            .accessibilityHint(p > 0.5 ? "Открыть страницу исполнителя" : "")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction {
                                if progress > 0.5 { artistTrack = track }
                                else { setExpanded(true, tapped: true) }
                            }
                    }
                    .frame(width: currentTextWidth / max(0.2, textScale), alignment: .leading)
                    .scaleEffect(textScale, anchor: .leading)
                    .frame(width: currentTextWidth, alignment: .leading)
                    .allowsHitTesting(artistHit)
                    .accessibilityHidden(p < 0.5)
                    .position(x: currentTextX + miniOffset * (1 - p), y: currentTitleY)

                    if playHit || p < 0.35 {
                        PlayerControlGlyph(
                            playing: isPhasePlaying,
                            loading: isPhaseLoading,
                            showLoadingIndicator: player.showsLoadingIndicator,
                            failed: isPhaseFailed,
                            glyphSize: 22,
                            ringSize: 30,
                            ringLineWidth: 2.2
                        )
                        .frame(width: 60, height: 60)
                        .frame(width: miniPlayWidth, height: miniHeight, alignment: .trailing)
                        .contentShape(Rectangle())
                        .gesture(
                            dragGesture(height: size.height) { _ in handlePrimaryAction(for: track) },
                            including: playHit ? .all : .none
                        )
                        .accessibilityRepresentation {
                            Button(primaryControlLabel) { handlePrimaryAction(for: track) }
                                .accessibilityValue(isPhaseLoading ? "Загрузка" : "")
                        }
                        .opacity(max(0, 1 - p * 3))
                        .allowsHitTesting(playHit)
                        .accessibilityHidden(p >= 0.1)
                        .position(x: miniPlayX + miniOffset * (1 - p), y: miniCenterY)
                    }

                    if p > 0.01 || draggingExpanded {
                        Group {
                            expandedTopBar(track: track, width: layout.topBarWidth)
                                .position(x: size.width / 2, y: layout.topBarY)

                            if isPhaseFailed {
                                expandedErrorBanner(track: track)
                                    .frame(width: detailWidth)
                                    .position(x: detailX, y: layout.errorY)
                            }

                            NowPlayingProgress(
                                player: player,
                                trackID: track.id,
                                isPlaying: isPhasePlaying,
                                isActive: uiActive && p > 0.98 && !dragTouchActive
                            )
                            .id(track.id)
                            .frame(width: detailWidth)
                            .position(x: detailX, y: layout.progressY)

                            expandedTransportRow(track: track, compact: layout.compactTransport)
                                .frame(width: detailWidth)
                                .position(x: detailX, y: layout.transportY)

                            expandedExtrasRow(track: track, width: detailWidth)
                                .position(x: detailX, y: layout.extrasY)
                        }
                        .opacity(max(0, (p - 0.65) / 0.35))
                        .allowsHitTesting(p > 0.95)
                        .accessibilityHidden(p < 0.95)
                    }
                }
                .frame(width: size.width, height: size.height)
                .fullScreenCover(item: $lyricsPresentation) { presentation in
                    LyricsScreen(library: library, player: player, oled: scheme == .dark, choosingProvider: presentation == .sources)
                }
                .sheet(isPresented: $showingQueue) {
                    NativeQueue(player: player)
                }
                .sheet(item: $soundPage) { page in
                    NavigationView {
                        EqualizerScreen(player: player, library: library, initialPage: page)
                    }.navigationViewStyle(.stack)
                }
                .sheet(item: $artistTrack) { track in
                    NavigationView { ArtistScreen(track: track, library: library, player: player) }.navigationViewStyle(.stack)
                }
                .sheet(item: $share, onDismiss: cleanupShare) { item in
                    ShareSheet(items: [item.url])
                }
                .alert("Не удалось поделиться", isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
                    Button("OK", role: .cancel) { shareError = nil }
                } message: { Text(shareError ?? "") }
                .task(id: PaletteTaskKey(sourceKey: paletteSourceKey, active: p > 0.01 || draggingExpanded)) {
                    guard p > 0.01 || draggingExpanded else { return }
                    let expectedKey = paletteSourceKey
                    if let cached = ArtworkPaletteStore.cached(local: artworkURLs.local, remote: artworkURLs.remote) {
                        if paletteEntry?.key != expectedKey || paletteEntry?.palette != cached {
                            paletteEntry = (expectedKey, cached)
                        }
                        return
                    }
                    let extracted = await ArtworkPaletteStore.shared.palette(
                        local: artworkURLs.local,
                        remote: artworkURLs.remote
                    )
                    guard !Task.isCancelled, let extracted else { return }
                    paletteEntry = (expectedKey, extracted)
                }
                .onChange(of: player.current?.id) { id in
                    if let page = pendingPage, page.from != id { finishPage(page) }
                    if id == nil {
                        progress = 0
                        syncExpanded(false)
                    }
                }
                .onChange(of: dragTouchActive) { active in
                    guard !active else { return }
                    DispatchQueue.main.async {
                        guard !dragTouchActive, let start = dragStart else { return }
                        dragStart = nil
                        dragDismissedKeyboard = false
                        if dragHapticsActive { haptics.endDrag() }
                        dragHapticsActive = false
                        syncExpanded(start == 1)
                        withAnimation(transitionAnimation) {
                            progress = start
                            miniOffset = 0
                        }
                    }
                }
                // A full-screen lyrics presentation also triggers onDisappear.
                // Keep the underlying tabs hidden from VoiceOver until collapse.
                .onDisappear { haptics.endDrag() }
            }
        }
        .onChange(of: player.current == nil) { empty in
            if empty {
                progress = 0
                syncExpanded(false)
            }
        }
        .allowsHitTesting(player.current != nil)
    }

    @ViewBuilder
    private func expandedTopBar(track: Track, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            if let timerLabel = player.sleepTimerLabel, !timerLabel.isEmpty {
                Button {
                    triggerLightHaptic()
                    showingQueue = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "moon.zzz.fill")
                            .font(.caption.weight(.semibold))
                        Text(timerLabel)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .lineLimit(1)
                    }
                    .foregroundColor(nowPlayingAccent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(nowPlayingAccent.opacity(0.16), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Таймер сна: \(timerLabel)")
                .accessibilityHint("Открыть очередь и таймер сна")
            }

            Spacer(minLength: 8)

            if player.isOffline(track) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.callout)
                    .foregroundColor(nowPlayingAccent)
                    .allowsHitTesting(false)
                    .accessibilityLabel("Сохранено на устройстве")
            }

            Menu {
                Button {
                    revealInLibrary(track)
                } label: {
                    Label("Показать в медиатеке", systemImage: "music.note.list")
                }
                Divider()
                TrackActions(track: track, library: library, player: player, queue: player.queue)
                Divider()
                Button { soundPage = .equalizer } label: {
                    Label("Эквалайзер", systemImage: "slider.vertical.3")
                }
                Menu {
                    ForEach([0.0, 2, 4, 6, 8, 12], id: \.self) { seconds in
                        Button {
                            player.crossfadeSeconds = seconds
                        } label: {
                            if player.crossfadeSeconds == seconds {
                                Label(seconds == 0 ? "Бесшовно (0 с)" : "Кроссфейд \(Int(seconds)) с", systemImage: "checkmark")
                            } else {
                                Text(seconds == 0 ? "Бесшовно (0 с)" : "Кроссфейд \(Int(seconds)) с")
                            }
                        }
                    }
                    Divider()
                    Button("Настроить точно…") { soundPage = .transitions }
                } label: {
                    Label(
                        player.crossfadeSeconds == 0 ? "Переход: бесшовно" : "Кроссфейд: \(PlaybackSettings.crossfadeLabel(player.crossfadeSeconds))",
                        systemImage: "waveform.path"
                    )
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

    @ViewBuilder
    private func expandedErrorBanner(track: Track) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundColor(nowPlayingAccent)
                .accessibilityHidden(true)
            Text(player.errorMessage?.isEmpty == false ? (player.errorMessage ?? "") : "Не удалось воспроизвести")
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                triggerLightHaptic()
                retryCurrent(track)
            } label: {
                Text("Повторить")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .background(nowPlayingAccent, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Повторить воспроизведение")
        }
    }

    @ViewBuilder
    private func expandedTransportRow(track: Track, compact: Bool) -> some View {
        let hasNext = player.swipeNeighbor(forward: true) != nil
        let sideSize: CGFloat = compact ? 48 : 54
        let centerSize: CGFloat = compact ? 54 : 64
        let sideIcon: CGFloat = compact ? 22 : 26
        let centerGlyph: CGFloat = compact ? 26 : 32

        HStack(spacing: compact ? 26 : 34) {
            Button {
                triggerLightHaptic()
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: sideIcon, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(width: sideSize, height: sideSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Предыдущий трек")

            Button {
                handlePrimaryAction(for: track)
            } label: {
                PlayerControlGlyph(
                    playing: isPhasePlaying,
                    loading: isPhaseLoading,
                    showLoadingIndicator: player.showsLoadingIndicator,
                    failed: isPhaseFailed,
                    glyphSize: centerGlyph,
                    ringSize: centerSize - 10,
                    ringLineWidth: 2.8
                )
                .frame(width: centerSize, height: centerSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(primaryControlLabel)
            .accessibilityValue(isPhaseLoading ? "Загрузка" : "")

            Button {
                triggerLightHaptic()
                player.next()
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

    @ViewBuilder
    private func expandedExtrasRow(track: Track, width: CGFloat) -> some View {
        HStack(spacing: 0) {
            Image(systemName: "quote.bubble")
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .gesture(LongPressGesture(minimumDuration: 0.55).exclusively(before: TapGesture()).onEnded { result in
                    triggerLightHaptic()
                    switch result {
                    case .first: openLyrics(chooseProvider: true)
                    case .second: openLyrics(chooseProvider: false)
                    }
                })
                .accessibilityLabel("Текст песни")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { openLyrics(chooseProvider: false) }
                .accessibilityAction(named: Text("Выбрать источник текста")) { openLyrics(chooseProvider: true) }

            Spacer(minLength: 0)

            Button {
                triggerLightHaptic()
                showingQueue = true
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
                triggerLightHaptic()
                player.shuffle.toggle()
            } label: {
                Image(systemName: "shuffle")
                    .foregroundColor(player.shuffle ? nowPlayingAccent : .secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Перемешивание")
            .accessibilityValue(player.shuffle ? "Включено" : "Выключено")

            Spacer(minLength: 0)

            Button {
                triggerLightHaptic()
                switch player.repeatMode {
                case .off: player.repeatMode = .all
                case .all: player.repeatMode = .one
                case .one: player.repeatMode = .off
                }
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundColor(player.repeatMode == .off ? .secondary : nowPlayingAccent)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Повтор")
            .accessibilityValue(repeatAccessibilityValue)

            Spacer(minLength: 0)

            Menu {
                Button { shareFile(track) } label: { Label("Отправить файл", systemImage: "waveform") }
                Button { shareLink(track) } label: { Label("Отправить ссылку", systemImage: "link") }
            } label: {
                if preparingShare {
                    ProgressView().frame(width: 44, height: 44)
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
            .disabled(preparingShare)
            .accessibilityLabel("Поделиться")
        }
        .font(.title3)
        .frame(width: width, height: 44)
    }

    private func cover(_ track: Track, size: CGFloat, progress: CGFloat, isCurrent: Bool) -> some View {
        // Constant 22 pt corner radius + Equatable DirectTrackArtwork eliminates per-frame clip-mask
        // re-rasterization and ArtworkLoader URL rebuilding during 120 Hz open/close springs.
        let corner: CGFloat = 22
        let expandedOverlayVisibility = max(0, (progress - 0.65) / 0.35)
        let showPausedScrim = isCurrent && !isPhasePlaying && !isPhaseLoading && !isPhaseFailed
        let showLoadingScrim = isCurrent && isPhaseLoading && player.showsLoadingIndicator
        let showFailedScrim = isCurrent && isPhaseFailed
        let showScrim = showPausedScrim || showLoadingScrim || showFailedScrim
        let scrimOpacity = showScrim ? expandedOverlayVisibility : 0
        let urls = ArtworkLoader.urls(for: track, library: library, player: player)
        return DirectTrackArtwork(trackID: track.id, local: urls.local, remote: urls.remote, size: size, corner: corner, preferredPixels: 1024)
            .equatable()
            .overlay {
                ZStack {
                    RoundedRectangle(cornerRadius: corner, style: .continuous).fill(.black.opacity(0.50))
                    if showFailedScrim {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: min(44, size * 0.18), weight: .semibold))
                            .foregroundColor(.white)
                    } else if showLoadingScrim {
                        LoadingSpinnerRing(lineWidth: 3.2, color: .white)
                            .frame(width: min(48, size * 0.19), height: min(48, size * 0.19))
                    } else {
                        PlayPauseGlyph(playing: false)
                            .environment(\.colorScheme, .dark)
                            .frame(width: min(58, size * 0.22), height: min(58, size * 0.22))
                    }
                }
                .opacity(scrimOpacity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: showScrim)
                .allowsHitTesting(false)
            }
    }

    private func dragGesture(height: CGFloat, coverPageWidth: CGFloat? = nil, tap: ((Bool) -> Void)? = nil) -> some Gesture {
        // Start tracking on contact. The tap/release rules never gate the visual movement.
        DragGesture(minimumDistance: 0, coordinateSpace: .named("playerRoot"))
            .updating($dragTouchActive) { _, active, _ in active = true }
            .onChanged { value in
                if dragStart == nil {
                    if let page = pendingPage { finishPage(page) }
                    dragTrackID = player.current?.id
                    dragStart = progress < 0.5 ? 0 : 1
                    dragDismissedKeyboard = false
                    furthestDrag = 0
                    touchBeganAt = value.time
                }
                guard let start = dragStart else { return }
                furthestDrag = max(furthestDrag, hypot(value.translation.width, value.translation.height))
                let metrics = dragMetrics(height: height, start: start, coverPageWidth: coverPageWidth)
                let motion = metrics.motion(for: value.translation)
                let limit = metrics.pageWidth * (player.swipeNeighbor(forward: motion.width < 0) == nil ? 0.12 : 1)
                miniOffset = min(limit, max(-limit, motion.width))
                progress = min(1, max(0, start - motion.height / metrics.verticalDistance))
                if start == 0, progress > 0.08, !dragDismissedKeyboard {
                    dragDismissedKeyboard = true
                    dismissKeyboard()
                }
                if abs(motion.height) > 8 {
                    if !dragHapticsActive {
                        haptics.beginDrag()
                        dragHapticsActive = true
                    }
                    haptics.updateDrag(progress: progress)
                } else if dragHapticsActive {
                    haptics.endDrag()
                    dragHapticsActive = false
                }
            }
            .onEnded { value in
                guard let start = dragStart else { return }
                dragStart = nil
                dragDismissedKeyboard = false
                if dragHapticsActive { haptics.endDrag() }
                dragHapticsActive = false

                let metrics = dragMetrics(height: height, start: start, coverPageWidth: coverPageWidth)
                let expanded = start == 1
                // An automatic transition during a swipe must not skip the new track too.
                guard player.current?.id == dragTrackID else {
                    syncExpanded(expanded)
                    withAnimation(transitionAnimation) {
                        miniOffset = 0
                        progress = start
                    }
                    return
                }
                let travel = max(furthestDrag, hypot(value.translation.width, value.translation.height))
                if travel < 8, value.time.timeIntervalSince(touchBeganAt) < 0.35, let tap {
                    withAnimation(transitionAnimation) {
                        miniOffset = 0
                        progress = start
                    }
                    tap(expanded)
                    return
                }

                let outcome = metrics.outcome(translation: value.translation, predicted: value.predictedEndTranslation)
                if case .page(let forward) = outcome,
                   let neighbor = player.swipeNeighbor(forward: forward) {
                    syncExpanded(expanded)
                    settlePage(forward: forward, width: metrics.pageWidth, expanded: expanded, expectedID: neighbor.id)
                } else {
                    let targetExpanded: Bool
                    if case .toggle = outcome {
                        targetExpanded = !expanded
                    } else {
                        targetExpanded = expanded
                    }
                    syncExpanded(targetExpanded)
                    withAnimation(transitionAnimation) {
                        miniOffset = 0
                        progress = targetExpanded ? 1 : 0
                    }
                }
            }
    }

    private func dragMetrics(height: CGFloat, start: CGFloat, coverPageWidth: CGFloat?) -> PlayerDragMetrics {
        PlayerDragMetrics(expanded: start == 1,
                          allowsPaging: start == 0 || coverPageWidth != nil,
                          pageWidth: start == 1 ? coverPageWidth ?? miniFrame.width : miniFrame.width,
                          verticalDistance: max(160, height * 0.54))
    }

    private func settlePage(forward: Bool, width: CGFloat, expanded: Bool, expectedID: String) {
        let page = PendingPage(from: player.current?.id, to: expectedID, forward: forward)
        pendingPage = page
        let duration = reduceMotion ? 0.12 : 0.22
        withAnimation(.easeOut(duration: duration)) {
            progress = expanded ? 1 : 0
            miniOffset = forward ? -width : width
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { finishPage(page) }
    }

    private func finishPage(_ page: PendingPage) {
        guard pendingPage?.id == page.id else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            pendingPage = nil
            if player.current?.id == page.from && player.swipeNeighbor(forward: page.forward)?.id == page.to {
                player.swipeToNeighbor(forward: page.forward)
            }
            miniOffset = 0
        }
    }

    private func openLyrics(chooseProvider: Bool) {
        lyricsPresentation = chooseProvider ? .sources : .reader
    }

    private func handlePrimaryAction(for track: Track) {
        triggerLightHaptic()
        if isPhaseFailed {
            retryCurrent(track)
        } else {
            player.toggle()
        }
    }

    private func retryCurrent(_ track: Track) {
        let tracks = player.queue.isEmpty ? [track] : player.queue
        player.activate(track, within: tracks, using: library)
    }

    private func revealInLibrary(_ track: Track) {
        let targetServer = library.serverURL
        setExpanded(false, tapped: true)
        router.reveal(track, server: targetServer)
    }

    private func shareFile(_ track: Track) {
        guard !preparingShare else { return }
        preparingShare = true
        Task {
            defer { preparingShare = false }
            do {
                let file = try await player.shareAudioFile(track, using: library)
                shareTemporaryDirectory = file.deletingLastPathComponent()
                share = ShareItem(url: file)
            } catch {
                shareError = "Не удалось подготовить аудиофайл: " + error.localizedDescription
            }
        }
    }

    private func shareLink(_ track: Track) {
        let storedLink = library.track(withID: track.id)?.permalinkURL ?? track.permalinkURL
        guard let raw = storedLink, let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), host == "soundcloud.com" || host.hasSuffix(".soundcloud.com") else {
            shareError = "Для этого трека нет оригинальной ссылки SoundCloud."
            return
        }
        share = ShareItem(url: url)
    }

    private func cleanupShare() {
        if let directory = shareTemporaryDirectory { try? FileManager.default.removeItem(at: directory) }
        shareTemporaryDirectory = nil
    }

    private func setExpanded(_ expanded: Bool, tapped: Bool) {
        if tapped {
            if expanded { haptics.playOpen() } else { haptics.playClose() }
        }
        syncExpanded(expanded)
        withAnimation(transitionAnimation) { progress = expanded ? 1 : 0 }
    }

    private func syncExpanded(_ expanded: Bool) {
        if expanded {
            dismissKeyboard()
        }
        guard lastReportedExpanded != expanded else { return }
        lastReportedExpanded = expanded
        if router.playerExpanded != expanded {
            router.playerExpanded = expanded
        }
        if UIAccessibility.isVoiceOverRunning {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                UIAccessibility.post(notification: .screenChanged, argument: nil)
            }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func triggerLightHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

private struct PlayerAmbientBackground: View {
    let palette: ArtworkPalette?
    let scheme: ColorScheme
    let reduceMotion: Bool

    var body: some View {
        ZStack {
            if let palette {
                let colors = palette.ambientColors(for: scheme)
                let primaryOpacity: Double = scheme == .dark ? 0.78 : 0.18
                let secondaryOpacity: Double = scheme == .dark ? 0.46 : 0.11

                RadialGradient(
                    colors: [colors.primary.opacity(primaryOpacity), .clear],
                    center: UnitPoint(x: 0.5, y: 0.24),
                    startRadius: 20,
                    endRadius: 460
                )

                RadialGradient(
                    colors: [colors.secondary.opacity(secondaryOpacity), .clear],
                    center: UnitPoint(x: 0.22, y: 0.64),
                    startRadius: 10,
                    endRadius: 380
                )
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.40), value: palette)
    }
}

private struct PlayerControlGlyph: View {
    let playing: Bool
    let loading: Bool
    let showLoadingIndicator: Bool
    let failed: Bool
    let glyphSize: CGFloat
    let ringSize: CGFloat
    let ringLineWidth: CGFloat

    var body: some View {
        if failed {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: glyphSize * 0.90, weight: .semibold))
                .foregroundColor(nowPlayingAccent)
        } else if loading && showLoadingIndicator {
            ZStack {
                LoadingSpinnerRing(lineWidth: ringLineWidth, color: nowPlayingAccent)
                    .frame(width: ringSize, height: ringSize)
                PlayPauseGlyph(playing: true)
                    .frame(width: glyphSize * 0.58, height: glyphSize * 0.58)
            }
        } else {
            PlayPauseGlyph(playing: playing || loading)
                .frame(width: glyphSize, height: glyphSize)
        }
    }
}

private struct LoadingSpinnerRing: View {
    let lineWidth: CGFloat
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.72)
            .stroke(color.opacity(0.88), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(rotating ? 360 : 0))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                    rotating = true
                }
            }
            .accessibilityHidden(true)
    }
}

private struct MiniPlayerProgressLine: View {
    @ObservedObject var player: PlayerStore
    let trackID: String
    let isPlaying: Bool
    let isActive: Bool
    @State private var eventTick: Double = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.30, paused: !isActive || !isPlaying)) { _ in
            let _ = eventTick
            let duration = player.duration.isFinite ? player.duration : 0
            if duration > 0, player.current?.id == trackID {
                let position = min(duration, max(0, player.displayPosition))
                let fraction = min(1, max(0, position / duration))
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.primary.opacity(0.10))
                        Rectangle()
                            .fill(nowPlayingAccent)
                            .frame(width: proxy.size.width * CGFloat(fraction))
                    }
                }
                .frame(height: 2)
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .onReceive(player.clock.$elapsed) { value in
            if !isPlaying { eventTick = value }
        }
    }
}

private struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct MiniNeighborCard: View {
    let track: Track
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    let playing: Bool

    var body: some View {
        HStack(spacing: 10) {
            TrackArtwork(track: track, library: library, player: player, size: 44, corner: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.system(size: 15, weight: .bold)).lineLimit(1)
                Text(track.artist).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            PlayPauseGlyph(playing: playing).frame(width: 22, height: 22).frame(width: 40, height: 44)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct NowPlayingProgress: View {
    @ObservedObject var player: PlayerStore
    let trackID: String
    let isPlaying: Bool
    let isActive: Bool
    @State private var editing = false
    @State private var sliderValue: Double = 0
    @State private var pausedClockTick: Double = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: !isActive || !isPlaying || editing)) { _ in
            let _ = pausedClockTick
            let duration = player.duration.isFinite ? max(0, player.duration) : 0
            let position = min(duration, max(0, editing ? sliderValue : player.displayPosition))
            VStack(spacing: 3) {
                Slider(value: Binding(get: { position }, set: { value in
                    guard player.current?.id == trackID else { return }
                    sliderValue = value
                    // VoiceOver can adjust a slider without beginning a drag.
                    if !editing { player.seek(value) }
                }), in: 0...max(duration, 1), onEditingChanged: { active in
                    guard player.current?.id == trackID else { return }
                    if active { sliderValue = player.displayPosition; editing = true }
                    else if editing { editing = false; player.seek(sliderValue) }
                })
                .disabled(duration <= 0)
                .tint(nowPlayingAccent)
                .accessibilityLabel("Позиция воспроизведения")
                .accessibilityValue("\(timeString(position)) из \(timeString(duration))")
                HStack {
                    Text(timeString(position)); Spacer()
                    Text("−" + timeString(max(0, duration - position)))
                }.font(.caption.monospacedDigit()).foregroundColor(.secondary).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onReceive(player.clock.$elapsed) { value in
            if !isPlaying && !editing { pausedClockTick = value }
        }
    }
}

/// Applies the full-screen horizontal fade mask strictly during active cover paging so
/// open/close springs never incur an offscreen Metal mask render pass.
private struct OptionalCoverCurtainMask: ViewModifier {
    let active: Bool
    let center: CGFloat
    let coverWidth: CGFloat
    let fadeWidth: CGFloat
    let viewportWidth: CGFloat
    let strength: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if active && viewportWidth > 0 {
            let start = (center - coverWidth / 2) / viewportWidth
            let end = (center + coverWidth / 2) / viewportWidth
            let fade = fadeWidth / viewportWidth
            content.mask {
                LinearGradient(stops: [
                    .init(color: .white.opacity(1 - strength), location: max(0, start - fade)),
                    .init(color: .white.opacity(1 - strength * 0.75), location: start - fade * 0.58),
                    .init(color: .white, location: start),
                    .init(color: .white, location: end),
                    .init(color: .white.opacity(1 - strength * 0.75), location: end + fade * 0.58),
                    .init(color: .white.opacity(1 - strength), location: min(1, end + fade))
                ], startPoint: UnitPoint(x: 0, y: 0.5), endPoint: UnitPoint(x: 1, y: 0.5))
            }
        } else {
            content
        }
    }
}
