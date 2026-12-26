import SwiftUI
import UIKit

private let nowPlayingAccent = Color(red: 0.92, green: 0.35, blue: 0.21)

// A single set of artwork, labels and play control is laid out between the two states.
struct PlayerTransition: View {
    let library: LibraryStore
    @ObservedObject var player: PlayerStore
    let miniFrame: CGRect
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0
    @GestureState private var dragTouchActive = false
    @State private var dragStart: CGFloat?
    @State private var dragTrackID: String?
    @State private var artistTrack: Track?
    @State private var haptics = PlayerTransitionHaptics()
    @State private var dragHapticsActive = false
    @State private var miniOffset: CGFloat = 0
    @State private var pendingPage: PendingPage?
    @State private var furthestDrag: CGFloat = 0
    @State private var touchBeganAt = Date.distantPast

    private struct PendingPage {
        let id = UUID()
        let from: String?
        let to: String
        let forward: Bool
    }
    @State private var lyricsPresentation: LyricsPresentation?

    private enum LyricsPresentation: Int, Identifiable {
        case reader, sources
        var id: Int { rawValue }
    }
    @State private var soundPage: SoundPage?
    @State private var share: ShareItem?
    @State private var preparingShare = false
    @State private var shareError: String?
    @State private var shareTemporaryDirectory: URL?

    private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    private var transitionAnimation: Animation { reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.48, dampingFraction: 0.86) }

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
                let wide = size.width > 560 && size.width > size.height * 1.15
                let artSize = wide ? max(80, min(380, size.height - 84, size.width * 0.38)) : max(80, min(340, size.width - 56, size.height - 360))
                let detailWidth = wide ? min(400, size.width * 0.44) : min(520, size.width - 50)
                let wideGap: CGFloat = min(44, max(24, size.width * 0.045))
                let wideLeft = (size.width - (artSize + wideGap + detailWidth)) / 2
                let artX = wide ? wideLeft + artSize / 2 : size.width / 2
                let detailX = wide ? wideLeft + artSize + wideGap + detailWidth / 2 : size.width / 2
                let wideCenterY = size.height / 2 + 10
                let extrasY = wide ? min(size.height - 34, wideCenterY + 72) : size.height - 52
                let progressY = wide ? extrasY - 66 : extrasY - 72
                let titleY = wide ? progressY - 74 : progressY - 82
                let artY = wide ? wideCenterY : max(32 + artSize / 2, titleY - 122 - artSize / 2)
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
                let textScale = mix(15.0 / 23.0, 1.0, p)
                let currentTextWidth = mix(miniTextWidth, detailWidth, p)
                let currentTextX = mix(miniTextX + miniTextWidth / 2, detailX, p)
                let currentTitleY = mix(miniCenterY, titleY, p)
                let showCurtainMask = p > 0.85 && abs(miniOffset) > 0.5

                let expandedHit = p > 0.95 || draggingExpanded
                let miniHit = p < 0.5 || draggingMini
                let playHit = p < 0.1 || draggingMini
                let artistHit = p > 0.5 || draggingExpanded
                let currentArtSize = mix(44, artSize, p)

                ZStack {
                    if p > 0.01 || draggingExpanded {
                        Color(uiColor: .lostCloudCanvas)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .gesture(dragGesture(height: size.height, coverPageWidth: coverPageWidth))
                            .opacity(p)
                    }
                    if p < 0.01, miniOffset != 0,
                       let neighbor = player.swipeNeighbor(forward: miniOffset < 0) {
                        MiniNeighborCard(track: neighbor, library: library, player: player)
                            .frame(width: miniWidth, height: miniHeight)
                            .position(x: miniCenterX + miniOffset + (miniOffset < 0 ? size.width : -size.width), y: miniCenterY)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    // Unmount CABackdropLayer (.regularMaterial) once expanded so GPU stops live backdrop blur sampling.
                    if p < 0.99 || draggingMini {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(.regularMaterial)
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
                                    cover(neighbor, size: artSize, progress: 1)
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

                        cover(track, size: artSize, progress: p)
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
                                if expanded { player.toggle() }
                                else { setExpanded(true, tapped: true) }
                            })
                            .accessibilityLabel(player.isPlaying ? "Пауза" : "Воспроизвести")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { player.toggle() }
                            .accessibilityAction(named: Text("Следующий трек")) { player.swipeToNeighbor(forward: true) }
                            .accessibilityAction(named: Text("Предыдущий трек")) { player.swipeToNeighbor(forward: false) }
                            .position(x: mix(miniArtX, artX, p) + miniOffset, y: mix(miniCenterY, artY, p))
                    }

                    // GPU-only scaleEffect avoids CoreText glyph re-rasterization across 60+ intermediate font sizes.
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title)
                            .font(.system(size: 23, weight: .bold))
                            .lineLimit(p > 0.8 ? 2 : 1)
                            .allowsHitTesting(false)
                        Text(track.artist)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .contentShape(Rectangle())
                            .gesture(
                                dragGesture(height: size.height, coverPageWidth: coverPageWidth) { expanded in
                                    if expanded { artistTrack = track }
                                    else { setExpanded(true, tapped: true) }
                                },
                                including: artistHit ? .all : .none
                            )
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
                    .position(x: currentTextX + miniOffset * (1 - p), y: currentTitleY)

                    if playHit || p < 0.35 {
                        PlayPauseGlyph(playing: player.isPlaying)
                            .frame(width: 23, height: 23)
                            .frame(width: 60, height: 60)
                            .frame(width: miniPlayWidth, height: miniHeight, alignment: .trailing)
                            .contentShape(Rectangle())
                            .gesture(
                                dragGesture(height: size.height) { _ in player.toggle() },
                                including: playHit ? .all : .none
                            )
                            .accessibilityRepresentation {
                                Button(player.isPlaying ? "Пауза" : "Воспроизвести") { player.toggle() }
                            }
                            .opacity(max(0, 1 - p * 3))
                            .allowsHitTesting(playHit)
                            .accessibilityHidden(p >= 0.1)
                            .position(x: miniPlayX + miniOffset * (1 - p), y: miniCenterY)
                    }

                    if p > 0.01 || draggingExpanded {
                        Group {
                            NowPlayingProgress(player: player, trackID: track.id, isActive: p > 0.98 && !dragTouchActive).id(track.id)
                                .frame(width: detailWidth).position(x: detailX, y: progressY)
                            HStack(spacing: min(14, max(2, (detailWidth - 244) / 4))) {
                                Menu {
                                    Button { shareFile(track) } label: { Label("Отправить файл", systemImage: "waveform") }
                                    Button { shareLink(track) } label: { Label("Отправить ссылку", systemImage: "link") }
                                } label: {
                                    if preparingShare { ProgressView().frame(width: 44, height: 44) }
                                    else { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }
                                }.disabled(preparingShare).accessibilityLabel("Поделиться")
                                Image(systemName: "quote.bubble")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                                    .gesture(LongPressGesture(minimumDuration: 0.55).exclusively(before: TapGesture()).onEnded { result in
                                        switch result {
                                        case .first: openLyrics(chooseProvider: true)
                                        case .second: openLyrics(chooseProvider: false)
                                        }
                                    })
                                    .accessibilityLabel("Текст песни")
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityAction { openLyrics(chooseProvider: false) }
                                    .accessibilityAction(named: Text("Выбрать источник текста")) { openLyrics(chooseProvider: true) }
                                Button { player.shuffle.toggle() } label: { Image(systemName: "shuffle").foregroundColor(player.shuffle ? nowPlayingAccent : .secondary).frame(width: 44, height: 44) }.accessibilityLabel("Перемешивание").accessibilityValue(player.shuffle ? "Включено" : "Выключено")
                                Button {
                                    switch player.repeatMode { case .off: player.repeatMode = .all; case .all: player.repeatMode = .one; case .one: player.repeatMode = .off }
                                } label: { Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat").foregroundColor(player.repeatMode == .off ? .secondary : nowPlayingAccent).frame(width: 44, height: 44) }.accessibilityLabel("Повтор")
                                Menu {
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
                                } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }.accessibilityLabel("Действия с треком")
                                if player.isOffline(track) { Image(systemName: "arrow.down.circle.fill").foregroundColor(nowPlayingAccent).accessibilityLabel("Сохранено на устройстве") }
                            }.font(.title3).position(x: detailX, y: extrasY)
                        }
                        .opacity(max(0, (p - 0.65) / 0.35))
                        .allowsHitTesting(p > 0.95)
                        .accessibilityHidden(p < 0.95)
                        Image(systemName: "chevron.down").font(.headline)
                            .frame(width: 52, height: 44).contentShape(Rectangle())
                            .gesture(dragGesture(height: size.height, coverPageWidth: coverPageWidth) { _ in
                                setExpanded(false, tapped: true)
                            })
                            .accessibilityLabel("Свернуть плеер")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { setExpanded(false, tapped: true) }
                            .position(x: size.width / 2, y: wide ? 14 : 8)
                            .opacity(max(0, (p - 0.65) / 0.35))
                            .allowsHitTesting(p > 0.95 || draggingExpanded)
                            .accessibilityHidden(p < 0.95)
                    }
                }
                .frame(width: size.width, height: size.height)
                .fullScreenCover(item: $lyricsPresentation) { presentation in
                    LyricsScreen(library: library, player: player, oled: scheme == .dark, choosingProvider: presentation == .sources)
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
                .onChange(of: player.current?.id) { id in
                    if let page = pendingPage, page.from != id { finishPage(page) }
                }
                .onChange(of: dragTouchActive) { active in
                    guard !active else { return }
                    DispatchQueue.main.async {
                        guard !dragTouchActive, let start = dragStart else { return }
                        dragStart = nil
                        if dragHapticsActive { haptics.endDrag() }
                        dragHapticsActive = false
                        withAnimation(transitionAnimation) {
                            progress = start
                            miniOffset = 0
                        }
                    }
                }
                .onDisappear { haptics.endDrag() }
            }
        }
        .allowsHitTesting(player.current != nil)
    }

    private func cover(_ track: Track, size: CGFloat, progress: CGFloat) -> some View {
        // Constant 22 pt corner radius + Equatable DirectTrackArtwork eliminates per-frame clip-mask
        // re-rasterization and ArtworkLoader URL rebuilding during 120 Hz open/close springs.
        let corner: CGFloat = 22
        let pausedOverlay = player.isPlaying ? 0 : max(0, (progress - 0.65) / 0.35)
        let urls = ArtworkLoader.urls(for: track, library: library, player: player)
        return DirectTrackArtwork(trackID: track.id, local: urls.local, remote: urls.remote, size: size, corner: corner, preferredPixels: 1024)
            .equatable()
            .overlay {
                ZStack {
                    RoundedRectangle(cornerRadius: corner, style: .continuous).fill(.black.opacity(0.52))
                    PlayPauseGlyph(playing: false)
                        .environment(\.colorScheme, .dark)
                        .frame(width: min(58, size * 0.22), height: min(58, size * 0.22))
                }
                .opacity(pausedOverlay)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: player.isPlaying)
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
                if dragHapticsActive { haptics.endDrag() }
                dragHapticsActive = false

                let metrics = dragMetrics(height: height, start: start, coverPageWidth: coverPageWidth)
                let expanded = start == 1
                // An automatic transition during a swipe must not skip the new track too.
                guard player.current?.id == dragTrackID else {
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
                    settlePage(forward: forward, width: metrics.pageWidth, expanded: expanded, expectedID: neighbor.id)
                } else {
                    withAnimation(transitionAnimation) {
                        miniOffset = 0
                        if case .toggle = outcome {
                            progress = expanded ? 0 : 1
                        } else {
                            progress = start
                        }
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

    private func shareFile(_ track: Track) {
        guard !preparingShare else { return }
        preparingShare = true
        Task {
            defer { preparingShare = false }
            do {
                let file = try await player.shareAudioFile(track, using: library)
                shareTemporaryDirectory = file.deletingLastPathComponent()
                share = ShareItem(url: file)
            }
            catch { shareError = "Не удалось подготовить аудиофайл: " + error.localizedDescription }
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
        if tapped { if expanded { haptics.playOpen() } else { haptics.playClose() } }
        withAnimation(transitionAnimation) { progress = expanded ? 1 : 0 }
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
    var body: some View {
        HStack(spacing: 10) {
            TrackArtwork(track: track, library: library, player: player, size: 44, corner: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.system(size: 15, weight: .bold)).lineLimit(1)
                Text(track.artist).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            PlayPauseGlyph(playing: player.isPlaying).frame(width: 23, height: 23).frame(width: 40, height: 44)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct NowPlayingProgress: View {
    @ObservedObject var player: PlayerStore
    let trackID: String
    let isActive: Bool
    @State private var editing = false
    @State private var sliderValue: Double = 0
    @State private var pausedClockTick: Double = 0

    init(player: PlayerStore, trackID: String, isActive: Bool) {
        self.player = player
        self.trackID = trackID
        self.isActive = isActive
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.20, paused: !isActive || !player.isPlaying || editing)) { _ in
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
                }.font(.caption.monospacedDigit()).foregroundColor(.secondary).accessibilityHidden(true)
            }
        }
        .onReceive(player.clock.$elapsed) { value in
            if !player.isPlaying && !editing { pausedClockTick = value }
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
