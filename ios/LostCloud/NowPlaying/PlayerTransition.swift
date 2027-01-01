import SwiftUI
import UIKit

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// A single set of artwork, labels, and play control morphs continuously between
/// the collapsed mini-player bar and the full-screen Now Playing surface.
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

    @StateObject private var haptics = PlayerTransitionHaptics()
    @StateObject private var transition = PlayerTransitionDriver()
    @StateObject private var paging = PlayerPageDriver()
    @GestureState private var dragTouchActive = false
    @GestureState private var pressed: PressTarget?
    @State private var dragStart: CGFloat?
    @State private var dragOriginProgress: CGFloat = 0
    @State private var dragWasRegrab = false
    @State private var dragTrackID: String?
    @State private var dragDismissedKeyboard = false
    @State private var artistTrack: Track?
    @State private var dragHapticsActive = false
    @State private var dragBaseOffset: CGFloat = 0
    @State private var pendingPage: PendingPage?
    @State private var departure: Departure?
    @State private var settledTrack: Track?
    @State private var swipedToID: String?
    @State private var steppingBack = false
    @State private var entered = false
    @State private var furthestDrag: CGFloat = 0
    @State private var touchBeganAt = Date.distantPast
    @State private var lyricsPresentation: LyricsPresentation?
    @State private var soundPage: SoundPage?
    @State private var showingQueue = false
    @State private var share: ShareItem?
    @State private var shareTask: Task<Void, Never>?
    @State private var shareError: String?
    @State private var shareTemporaryDirectory: URL?
    @State private var paletteEntry: (key: String, palette: ArtworkPalette)?
    @State private var lastReportedExpanded = false
    @State private var lastTargetExpanded = false

    private struct PendingPage {
        let id = UUID()
        let from: String?
        let to: String
        let forward: Bool
        let width: CGFloat
    }

    /// The track on its way out after a button press or an automatic change.
    private struct Departure {
        let track: Track
        let forward: Bool
    }

    private enum PressTarget { case cover, play }

    private enum LyricsPresentation: Int, Identifiable {
        case reader, sources
        var id: Int { rawValue }
    }

    private struct PaletteTaskKey: Equatable {
        let sourceKey: String
        let active: Bool
    }

    private var isPhasePlaying: Bool { player.phase == .playing }
    private var isPhaseLoading: Bool { player.phase == .loading }
    private var isPhaseFailed: Bool { player.phase == .failed }
    private var preparingShare: Bool { shareTask != nil }

    private var primaryControlLabel: String {
        if isPhaseFailed { return "Повторить воспроизведение" }
        if isPhasePlaying || isPhaseLoading { return "Пауза" }
        return "Воспроизвести"
    }

    private var miniOffset: CGFloat { paging.offset }

    /// Whatever should be visible next to the current track on the given side.
    private func neighbor(forward: Bool) -> Track? {
        if let departure { return departure.forward == forward ? nil : departure.track }
        return player.swipeNeighbor(forward: forward)
    }

    private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    var body: some View {
        GeometryReader { surface(in: $0) }
            .onAppear { withMotion { entered = true } }
            .onChange(of: player.current == nil) { empty in
                if empty {
                    lastTargetExpanded = false
                    transition.snap(to: 0)
                    syncExpanded(false)
                }
            }
            .allowsHitTesting(player.current != nil)
    }

    private func surface(in geo: GeometryProxy) -> some View {
        ZStack {
            if entered, let track = player.current {
                let size = geo.size
                let rootOrigin = geo.frame(in: .global).origin
                let localMini = CGRect(
                    x: miniFrame.minX - rootOrigin.x,
                    y: miniFrame.minY - rootOrigin.y,
                    width: miniFrame.width,
                    height: miniFrame.height
                )
                let p = min(1, max(0, transition.progress))
                let transitioning = transition.isTransitioning
                let draggingMini = dragStart == 0
                let draggingExpanded = dragStart == 1
                let keepExpanded = transitioning || p > 0.001
                let keepMini = transitioning || p < 0.999
                let compactScreen = size.height < 640 || size.width < 360
                let expandedTitleSize = min(compactScreen ? 25 : 28, max(19, scaledTitleSize))
                let expandedArtistSize = min(compactScreen ? 18 : 20, max(14, scaledArtistSize))
                let miniTitleSize = min(17, max(14, scaledTitleSize * 0.68))

                let layout = PlayerExpandedLayout(
                    size: size,
                    titleSize: expandedTitleSize,
                    artistSize: expandedArtistSize,
                    hasError: isPhaseFailed,
                    twoLines: reduceMotion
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

                let miniArtScale = 44 / max(1, artSize)
                let artScale = mix(miniArtScale, 1.0, p)
                let coverCorner = mix(8, 22, p) / max(0.05, artScale)
                let miniTextScale = miniTitleSize / max(1, expandedTitleSize)
                let textScale = mix(miniTextScale, 1.0, p)
                let currentTextWidth = mix(miniTextWidth, detailWidth, p)
                let currentTextX = mix(miniTextX + miniTextWidth / 2, detailX, p)
                let currentTitleY = mix(miniCenterY - 1, layout.titleY, p)
                let showCurtainMask = p > 0.85 && abs(miniOffset) > 0.5
                // Beside the artwork there is no room to travel, so captions shift a little and fade.
                let captionTravel = layout.wide ? detailWidth * 0.35 : size.width
                let pageFraction = min(1, max(-1, miniOffset / max(1, coverPageWidth)))
                let captionOffset = mix(miniOffset, pageFraction * captionTravel, p)
                let captionOpacity = layout.wide ? 1 - abs(pageFraction) * p : 1

                let miniOpacity = max(0, min(1, 1 - p * 2.0))
                let playOpacity = max(0, min(1, 1 - p * 2.2))
                let expandedOpacity = max(0, min(1, (p - 0.45) / 0.55))

                let expandedHit = !transitioning && p > 0.95 || draggingExpanded
                let miniHit = !transitioning && p < 0.5 || draggingMini
                let playHit = !transitioning && p < 0.1 || draggingMini
                let artistHit = !transitioning && p > 0.5 || draggingExpanded
                let uiActive = scenePhase == .active
                let freezeMarqueeLayout = transitioning || (p > 0.001 && p < 0.999)
                let settled = !transitioning && (p <= 0.001 || p >= 0.999) && !dragTouchActive && abs(miniOffset) < 0.5 && pendingPage == nil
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
                    if keepExpanded {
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
                        .gesture(
                            dragGesture(height: size.height, coverPageWidth: coverPageWidth) { expanded in
                                if expanded { setExpanded(false, tapped: true) }
                            },
                            including: (expandedHit || transitioning) ? .all : .none
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Свернуть плеер")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { setExpanded(false, tapped: true) }
                        .accessibilityHidden(p < 0.95)
                        .ignoresSafeArea()
                        .opacity(p)
                    }

                    if p < 0.25, abs(miniOffset) > 0.1,
                       let neighbor = neighbor(forward: miniOffset < 0) {
                        let neighborURLs = ArtworkLoader.urls(for: neighbor, library: library, player: player)
                        MiniNeighborCard(
                            track: neighbor,
                            artworkLocal: neighborURLs.local,
                            artworkRemote: neighborURLs.remote,
                            playing: isPhasePlaying,
                            loading: isPhaseLoading,
                            failed: isPhaseFailed,
                            showSpinner: player.showsLoadingIndicator,
                            titleSize: miniTitleSize,
                            artistSize: expandedArtistSize * miniTextScale,
                            lineSpacing: 4 * miniTextScale,
                            playWidth: miniPlayWidth
                        )
                        .frame(width: miniWidth, height: miniHeight)
                        .position(x: miniCenterX + miniOffset + (miniOffset < 0 ? size.width : -size.width), y: miniCenterY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }

                    if keepMini {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(.regularMaterial)
                            .overlay(alignment: .bottom) {
                                MiniPlayerProgressLine(
                                    player: player,
                                    trackID: track.id,
                                    clock: player.clock,
                                    isVisible: !transitioning && p < 0.01
                                )
                                .id(track.id)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .frame(width: miniWidth, height: miniHeight)
                            .scaleEffect(1 + 0.03 * p)
                            .opacity(miniOpacity)
                            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .gesture(
                                dragGesture(height: size.height) { _ in setExpanded(true, tapped: true) },
                                including: (miniHit || transitioning) ? .all : .none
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
                                if let neighbor = neighbor(forward: forward) {
                                    let neighborURLs = ArtworkLoader.urls(for: neighbor, library: library, player: player)
                                    NowPlayingCover(
                                        trackID: neighbor.id,
                                        artworkLocal: neighborURLs.local,
                                        artworkRemote: neighborURLs.remote,
                                        size: artSize,
                                        corner: 22,
                                        progress: 1,
                                        isCurrent: false,
                                        phase: .idle,
                                        showsLoadingIndicator: false,
                                        transitioning: transitioning,
                                        reduceMotion: reduceMotion
                                    )
                                    .position(x: artX + miniOffset + (forward ? coverPageWidth : -coverPageWidth), y: artY)
                                    .opacity(curtainStrength * min(1, max(0, (forward ? -miniOffset : miniOffset) / 24)))
                                    .transition(.identity)
                                }
                            }
                        }
                        RoundedRectangle(cornerRadius: coverCorner, style: .continuous)
                            .fill(Color.black)
                            .frame(width: artSize, height: artSize)
                            .shadow(color: .black.opacity(0.24), radius: 22, y: 10)
                            .modifier(PressFeedback(pressed: pressed == .cover, scale: 0.97, dim: 1))
                            .opacity(p)
                            .scaleEffect(artScale)
                            .position(x: mix(miniArtX, artX, p) + miniOffset, y: mix(miniCenterY, artY, p))

                        NowPlayingCover(
                            trackID: track.id,
                            artworkLocal: artworkURLs.local,
                            artworkRemote: artworkURLs.remote,
                            size: artSize,
                            corner: coverCorner,
                            progress: p,
                            isCurrent: true,
                            phase: player.phase,
                            showsLoadingIndicator: player.showsLoadingIndicator,
                            transitioning: transitioning,
                            reduceMotion: reduceMotion
                        )
                        .modifier(PressFeedback(pressed: pressed == .cover, scale: 0.97, dim: 0.86))
                        .scaleEffect(artScale)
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

                    if keepExpanded {
                        Color.clear
                            .frame(width: artSize, height: artSize)
                            .contentShape(Rectangle())
                            .gesture(
                                dragGesture(height: size.height, coverPageWidth: coverPageWidth, press: .cover) { expanded in
                                    if expanded { handlePrimaryAction(for: track) }
                                    else { setExpanded(true, tapped: true) }
                                },
                                including: (expandedHit || transitioning) ? .all : .none
                            )
                            .accessibilityLabel(primaryControlLabel)
                            .accessibilityValue(isPhaseLoading ? "Загрузка" : "")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { handlePrimaryAction(for: track) }
                            .accessibilityAction(named: Text("Следующий трек")) {
                                guard player.swipeNeighbor(forward: true) != nil else { return }
                                AppHaptics.lightImpact()
                                player.next()
                            }
                            .accessibilityAction(named: Text("Предыдущий трек")) {
                                AppHaptics.lightImpact()
                                stepBack()
                            }
                            .allowsHitTesting(expandedHit)
                            .accessibilityHidden(!expandedHit)
                            .position(x: mix(miniArtX, artX, p) + miniOffset, y: mix(miniCenterY, artY, p))
                    }

                    if showCurtainMask, let neighbor = neighbor(forward: miniOffset < 0) {
                        NeighborCaption(
                            track: neighbor,
                            titleSize: expandedTitleSize,
                            artistSize: expandedArtistSize,
                            lineLimit: reduceMotion && !layout.wide ? 2 : 1
                        )
                        .frame(width: detailWidth)
                        .opacity(curtainStrength * (layout.wide ? abs(pageFraction) : 1))
                        .position(
                            x: detailX + captionOffset + (miniOffset < 0 ? captionTravel : -captionTravel),
                            y: layout.titleY
                        )
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.identity)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        PlayerMarqueeText(
                            text: track.title,
                            trackID: track.id,
                            font: .system(size: expandedTitleSize, weight: .bold),
                            active: marqueeActive,
                            lineLimitWhenStatic: reduceMotion && p > 0.8 && !layout.wide ? 2 : 1,
                            freezeLayout: freezeMarqueeLayout
                        )
                        .allowsHitTesting(false)

                        subtitle(for: track, size: expandedArtistSize, showsError: showMiniErrorSubtitle)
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
                                if p > 0.5 { artistTrack = track }
                                else { setExpanded(true, tapped: true) }
                            }
                    }
                    .frame(width: currentTextWidth / max(0.2, textScale), alignment: .leading)
                    .scaleEffect(textScale, anchor: .leading)
                    .frame(width: currentTextWidth, alignment: .leading)
                    .allowsHitTesting(artistHit)
                    .accessibilityHidden(p < 0.5)
                    .opacity(captionOpacity)
                    .position(x: currentTextX + captionOffset, y: currentTitleY)

                    if keepMini {
                        PlayerControlGlyph(
                            playing: isPhasePlaying,
                            loading: isPhaseLoading,
                            failed: isPhaseFailed,
                            showSpinner: player.showsLoadingIndicator,
                            glyphSize: 22
                        )
                        .modifier(PressFeedback(pressed: pressed == .play, scale: 0.85, dim: 0.55))
                        .frame(width: 60, height: 60)
                        .frame(width: miniPlayWidth, height: miniHeight, alignment: .trailing)
                        .contentShape(Rectangle())
                        .gesture(
                            dragGesture(height: size.height, press: .play) { _ in handlePrimaryAction(for: track) },
                            including: (playHit || transitioning) ? .all : .none
                        )
                        .accessibilityRepresentation {
                            Button(primaryControlLabel) { handlePrimaryAction(for: track) }
                                .accessibilityValue(isPhaseLoading ? "Загрузка" : "")
                        }
                        .opacity(playOpacity)
                        .allowsHitTesting(playHit)
                        .accessibilityHidden(p >= 0.1)
                        .position(x: miniPlayX + miniOffset * (1 - p), y: miniCenterY)
                    }

                    if keepExpanded {
                        Group {
                            NowPlayingTopBar(
                                sleepTimer: player.sleepTimer,
                                width: layout.topBarWidth,
                                onOpenQueue: { showingQueue = true },
                                onRevealInLibrary: { revealInLibrary(track) },
                                onOpenEqualizer: { soundPage = .equalizer }
                            )
                            .position(x: size.width / 2, y: layout.topBarY)

                            if isPhaseFailed {
                                NowPlayingErrorBanner(
                                    message: player.errorMessage,
                                    onRetry: { retryCurrent(track) }
                                )
                                .frame(width: detailWidth)
                                .position(x: detailX, y: layout.errorY)
                                .transition(.opacity)
                            }

                            NowPlayingProgress(
                                player: player,
                                trackID: track.id,
                                clock: player.clock,
                                isVisible: !transitioning && p > 0.99
                            )
                            .frame(width: detailWidth)
                            .position(x: detailX, y: layout.progressY)

                            NowPlayingTransportRow(
                                phase: player.phase,
                                hasNext: player.swipeNeighbor(forward: true) != nil,
                                compact: layout.compactTransport,
                                reduceMotion: reduceMotion,
                                primaryLabel: primaryControlLabel,
                                onPrevious: { stepBack() },
                                onPrimary: { handlePrimaryAction(for: track) },
                                onNext: { player.next() }
                            )
                            .frame(width: detailWidth)
                            .position(x: detailX, y: layout.transportY)

                            NowPlayingExtrasRow(
                                track: track,
                                library: library,
                                shuffle: player.shuffle,
                                repeatMode: player.repeatMode,
                                preparingShare: preparingShare,
                                width: detailWidth,
                                onOpenLyrics: { openLyrics(chooseProvider: $0) },
                                onToggleShuffle: { player.shuffle.toggle() },
                                onCycleRepeat: { player.repeatMode = player.repeatMode.next },
                                onShareFile: { shareFile(track) },
                                onShareLink: { shareLink(track) }
                            )
                            .position(x: detailX, y: layout.extrasY)
                        }
                        .opacity(expandedOpacity)
                        .allowsHitTesting(!transitioning && p > 0.95)
                        .accessibilityHidden(transitioning || p < 0.95)
                    }
                }
                .frame(width: size.width, height: size.height)
                .motion(value: isPhaseFailed)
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
                    let previous = settledTrack
                    let swiped = swipedToID == id
                    let backward = steppingBack
                    settledTrack = player.current
                    swipedToID = nil
                    steppingBack = false
                    if let page = pendingPage, page.from != id { finishPage(page) }
                    if id == nil {
                        lastTargetExpanded = false
                        transition.snap(to: 0)
                        syncExpanded(false)
                    } else if !swiped, let previous {
                        depart(previous, backward: backward, width: p >= 0.5 ? coverPageWidth : size.width)
                    }
                }
                .onChange(of: scenePhase) { newPhase in
                    guard newPhase == .background else { return }
                    // The display link sleeps in the background, so nothing may wait for its last frame.
                    if let page = pendingPage { finishPage(page) }
                    if dragStart == nil { resetPaging() }
                    guard transition.isTransitioning else { return }
                    let targetExpanded = lastTargetExpanded
                    dragStart = nil
                    dragWasRegrab = false
                    dragDismissedKeyboard = false
                    if dragHapticsActive { haptics.endDrag() }
                    dragHapticsActive = false
                    resetPaging()
                    transition.snap(to: targetExpanded ? 1 : 0)
                    syncExpanded(targetExpanded)
                }
                .onChange(of: dragTouchActive) { active in
                    guard !active else { return }
                    DispatchQueue.main.async {
                        guard !dragTouchActive, let start = dragStart else { return }
                        let target = dragWasRegrab ? (transition.progress >= 0.5 ? CGFloat(1) : 0) : start
                        let targetExpanded = target >= 0.5
                        dragStart = nil
                        dragWasRegrab = false
                        dragDismissedKeyboard = false
                        if dragHapticsActive { haptics.endDrag() }
                        dragHapticsActive = false
                        lastTargetExpanded = targetExpanded
                        settleMiniOffsetToZero()
                        transition.settle(
                            to: target,
                            time: Date().timeIntervalSinceReferenceDate,
                            reduceMotion: reduceMotion
                        ) { expanded in
                            syncExpanded(expanded)
                        }
                    }
                }
                .onDisappear {
                    let targetExpanded = lastTargetExpanded
                    dragStart = nil
                    dragWasRegrab = false
                    dragDismissedKeyboard = false
                    resetPaging()
                    transition.snap(to: targetExpanded ? 1 : 0)
                    syncExpanded(targetExpanded)
                    haptics.endDrag()
                    shareTask?.cancel()
                    shareTask = nil
                }
                .onAppear { settledTrack = player.current }
                .transition(.rise(90))
            }
        }
        .motion(value: player.current != nil)
    }

    private func subtitle(for track: Track, size: CGFloat, showsError: Bool) -> some View {
        Crossfade(id: showsError, alignment: .leading) {
            Text(showsError ? (player.errorMessage ?? "Ошибка воспроизведения") : track.artist)
                .font(.system(size: size, weight: .medium))
                .foregroundColor(showsError ? libraryAccent : .secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Gestures & Paging

    private func dragGesture(
        height: CGFloat,
        coverPageWidth: CGFloat? = nil,
        press: PressTarget? = nil,
        tap: ((Bool) -> Void)? = nil
    ) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("playerRoot"))
            .updating($dragTouchActive) { _, active, _ in active = true }
            .updating($pressed) { value, target, _ in
                target = hypot(value.translation.width, value.translation.height) < 8 ? press : nil
            }
            .onChanged { value in
                if dragStart == nil {
                    dragBaseOffset = catchPage()
                    let currentProgress = transition.progress
                    dragWasRegrab = transition.phase == .settling
                    dragOriginProgress = currentProgress
                    dragTrackID = player.current?.id
                    dragStart = currentProgress < 0.5 ? 0 : 1
                    dragDismissedKeyboard = false
                    furthestDrag = 0
                    touchBeganAt = value.time
                    transition.beginDrag()
                }
                guard let start = dragStart else { return }
                furthestDrag = max(furthestDrag, hypot(value.translation.width, value.translation.height))
                let metrics = dragMetrics(
                    height: height,
                    start: start,
                    coverPageWidth: coverPageWidth,
                    regrab: dragWasRegrab
                )
                let motion = metrics.motion(for: value.translation)
                // Starts from wherever the touch caught the page, zero when it was at rest.
                let travel = dragBaseOffset + (dragWasRegrab ? 0 : motion.width)
                let reach = metrics.pageWidth * (player.swipeNeighbor(forward: travel < 0) == nil ? 0.12 : 1)
                let limit = max(reach, abs(dragBaseOffset))
                paging.set(min(limit, max(-limit, travel)))
                let nextProgress = min(1, max(0, dragOriginProgress - motion.height / metrics.verticalDistance))
                transition.updateDrag(progress: nextProgress, time: value.time.timeIntervalSinceReferenceDate)
                if start == 0, nextProgress > 0.08, !dragDismissedKeyboard {
                    dragDismissedKeyboard = true
                    dismissKeyboard()
                }
                if abs(motion.height) > 8 {
                    if !dragHapticsActive {
                        haptics.beginDrag(expanded: start == 1)
                        dragHapticsActive = true
                    }
                    haptics.updateDrag(progress: nextProgress)
                } else if dragHapticsActive {
                    haptics.endDrag()
                    dragHapticsActive = false
                }
            }
            .onEnded { value in
                guard let start = dragStart else { return }
                let wasRegrab = dragWasRegrab
                let originProgress = dragOriginProgress
                dragStart = nil
                dragWasRegrab = false
                dragDismissedKeyboard = false
                if dragHapticsActive { haptics.endDrag() }
                dragHapticsActive = false

                let metrics = dragMetrics(
                    height: height,
                    start: start,
                    coverPageWidth: coverPageWidth,
                    regrab: wasRegrab
                )
                let expanded = start == 1
                let releaseTime = value.time.timeIntervalSinceReferenceDate
                guard player.current?.id == dragTrackID else {
                    lastTargetExpanded = expanded
                    settleMiniOffsetToZero()
                    transition.settle(to: start, time: releaseTime, reduceMotion: reduceMotion) { finalExpanded in
                        syncExpanded(finalExpanded)
                    }
                    return
                }
                let travel = max(furthestDrag, hypot(value.translation.width, value.translation.height))
                if !wasRegrab, travel < 8, value.time.timeIntervalSince(touchBeganAt) < 0.35, let tap {
                    settleMiniOffsetToZero()
                    transition.settle(to: start, time: releaseTime, reduceMotion: reduceMotion, initialVelocity: 0) { finalExpanded in
                        syncExpanded(finalExpanded)
                    }
                    tap(expanded)
                    return
                }

                if wasRegrab {
                    let projected = metrics.motion(for: value.predictedEndTranslation)
                    let projectedProgress = min(1, max(0, originProgress - projected.height / metrics.verticalDistance))
                    let targetExpanded = projectedProgress >= 0.5
                    lastTargetExpanded = targetExpanded
                    settleMiniOffsetToZero()
                    transition.settle(
                        to: targetExpanded ? 1 : 0,
                        time: releaseTime,
                        reduceMotion: reduceMotion
                    ) { finalExpanded in
                        syncExpanded(finalExpanded)
                    }
                    return
                }

                let outcome = metrics.outcome(translation: value.translation, predicted: value.predictedEndTranslation)
                if case .page(let forward) = outcome,
                   let neighbor = player.swipeNeighbor(forward: forward) {
                    lastTargetExpanded = expanded
                    settlePage(
                        forward: forward,
                        width: metrics.pageWidth,
                        expanded: expanded,
                        releaseTime: releaseTime,
                        expectedID: neighbor.id
                    )
                } else {
                    let targetExpanded: Bool
                    if case .toggle = outcome {
                        targetExpanded = !expanded
                    } else {
                        targetExpanded = expanded
                    }
                    lastTargetExpanded = targetExpanded
                    settleMiniOffsetToZero()
                    transition.settle(
                        to: targetExpanded ? 1 : 0,
                        time: releaseTime,
                        reduceMotion: reduceMotion
                    ) { finalExpanded in
                        syncExpanded(finalExpanded)
                    }
                }
            }
    }

    private func settleMiniOffsetToZero() {
        dragBaseOffset = 0
        paging.glide(to: 0, duration: reduceMotion ? 0.12 : 0.28)
    }

    private func resetPaging() {
        dragBaseOffset = 0
        departure = nil
        paging.set(0)
    }

    /// Stops a page under the finger. A page already on its way to the next track counts as
    /// turned, so the offset is returned relative to that track and nothing moves on screen.
    private func catchPage() -> CGFloat {
        var offset = paging.offset
        if let page = pendingPage {
            finishPage(page)
            offset = player.current?.id == page.to ? offset + (page.forward ? page.width : -page.width) : 0
        }
        departure = nil
        paging.set(offset)
        return paging.offset
    }

    /// Slides the previous track out and the current one in after a change no finger made.
    private func depart(_ previous: Track, backward: Bool, width: CGFloat) {
        guard !reduceMotion, scenePhase == .active, dragStart == nil, !transition.isTransitioning else {
            departure = nil
            if dragStart == nil { paging.set(0) }
            return
        }
        let wentBack = backward || (
            player.swipeNeighbor(forward: true)?.id == previous.id
                && player.swipeNeighbor(forward: false)?.id != previous.id
        )
        departure = Departure(track: previous, forward: !wentBack)
        // Continue from the current offset when tracks are skipped faster than they slide,
        // but keep the next one close enough to never leave the screen empty.
        let carried = min(width * 0.5, max(-width * 0.5, paging.offset))
        paging.set(carried + (wentBack ? -width : width))
        paging.glide(to: 0, duration: 0.36) { departure = nil }
    }

    private func stepBack() {
        let before = player.current?.id
        steppingBack = true
        player.previous()
        // Late in a track the button only rewinds it.
        if player.current?.id == before { steppingBack = false }
    }

    private func dragMetrics(height: CGFloat, start: CGFloat, coverPageWidth: CGFloat?, regrab: Bool) -> PlayerDragMetrics {
        PlayerDragMetrics(
            expanded: start == 1,
            allowsPaging: !regrab && (start == 0 || coverPageWidth != nil),
            pageWidth: start == 1 ? coverPageWidth ?? miniFrame.width : miniFrame.width,
            verticalDistance: max(160, height * 0.54),
            bidirectionalVertical: regrab
        )
    }

    private func settlePage(
        forward: Bool,
        width: CGFloat,
        expanded: Bool,
        releaseTime: TimeInterval,
        expectedID: String
    ) {
        let page = PendingPage(from: player.current?.id, to: expectedID, forward: forward, width: width)
        pendingPage = page
        let duration = reduceMotion ? 0.12 : 0.28
        // Settle any diagonal vertical drift smoothly instead of snapping cover scale by ~46 pt.
        transition.settle(
            to: expanded ? 1 : 0,
            time: releaseTime,
            reduceMotion: true,
            initialVelocity: 0
        ) { finalExpanded in
            syncExpanded(finalExpanded)
        }
        dragBaseOffset = 0
        paging.glide(to: forward ? -width : width, duration: duration) { finishPage(page) }
    }

    private func finishPage(_ page: PendingPage) {
        guard pendingPage?.id == page.id else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            pendingPage = nil
            if player.current?.id == page.from && player.swipeNeighbor(forward: page.forward)?.id == page.to {
                swipedToID = page.to
                player.swipeToNeighbor(forward: page.forward)
                if player.current?.id != page.to { swipedToID = nil }
            }
            paging.set(0)
        }
    }

    // MARK: - Actions & Sharing

    private func openLyrics(chooseProvider: Bool) {
        lyricsPresentation = chooseProvider ? .sources : .reader
    }

    private func handlePrimaryAction(for track: Track) {
        AppHaptics.lightImpact()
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
        guard shareTask == nil else { return }
        let server = library.serverURL
        shareTask = Task {
            defer { shareTask = nil }
            do {
                let file = try await player.shareAudioFile(track, using: library)
                guard !Task.isCancelled, library.serverURL == server else {
                    AudioShareExporter.removeExportedDirectories(for: [file])
                    return
                }
                cleanupShare()
                shareTemporaryDirectory = file.deletingLastPathComponent()
                share = ShareItem(url: file)
            } catch {
                guard !Task.isCancelled, library.serverURL == server else { return }
                shareError = "Не удалось подготовить аудиофайл: " + error.localizedDescription
            }
        }
    }

    private func shareLink(_ track: Track) {
        guard let url = track.shareLink(stored: library.track(withID: track.id)) else {
            shareError = "Для этого трека нет оригинальной ссылки SoundCloud."
            return
        }
        share = ShareItem(url: url)
    }

    private func cleanupShare() {
        if let directory = shareTemporaryDirectory {
            try? FileManager.default.removeItem(at: directory)
        }
        shareTemporaryDirectory = nil
    }

    private func setExpanded(_ expanded: Bool, tapped: Bool) {
        if tapped {
            if expanded { haptics.playOpen() } else { haptics.playClose() }
        }
        if expanded && !lastReportedExpanded { dismissKeyboard() }
        lastTargetExpanded = expanded
        transition.settle(
            to: expanded ? 1 : 0,
            time: Date().timeIntervalSinceReferenceDate,
            reduceMotion: reduceMotion,
            initialVelocity: 0
        ) { finalExpanded in
            syncExpanded(finalExpanded)
        }
    }

    private func syncExpanded(_ expanded: Bool) {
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
}
