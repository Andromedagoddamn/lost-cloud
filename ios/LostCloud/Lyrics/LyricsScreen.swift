import SwiftUI

struct LyricsScreen: View {
    let library: LibraryStore
    @ObservedObject var player: PlayerStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let oled: Bool
    @State var choosingProvider: Bool
    @State private var results: [LyricsProvider: LyricsResult] = [:]
    @State private var selected: LyricsProvider?
    @State private var automaticProvider: LyricsProvider?
    @State private var automaticRank = 0
    @State private var searchedPrimary = false
    @State private var searchedAll = false
    @State private var isLoading = false
    @State private var follow = true
    @State private var refreshNonce = 0
    @State private var refreshTrackID: String?
    @State private var loadedTrackID: String?
    /// Nothing is known about a track until its saved lyrics have been read.
    @State private var checkedCache = false
    @State private var loadingID = UUID()
    @GestureState private var dismissDragOffset: CGFloat = 0
    /// Keeps the content where the finger left it while the screen slides away.
    @State private var releasedOffset: CGFloat = 0

    private var activeProvider: LyricsProvider? {
        loadedTrackID == player.current?.id ? (selected ?? automaticProvider) : nil
    }

    private var activeDocument: LyricsDocument? {
        guard let source = activeProvider, case .found(let document) = results[source] else { return nil }
        return document
    }

    private var isSearching: Bool {
        activeDocument == nil && (isLoading || !checkedCache || loadedTrackID != player.current?.id)
    }

    private enum Stage: Equatable {
        case document(String), searching, empty
    }

    private var stage: Stage {
        if let source = activeProvider, activeDocument != nil { return .document(source.id) }
        return isSearching ? .searching : .empty
    }

    var body: some View {
        let artworkURLs = player.current.map { ArtworkLoader.urls(for: $0, library: library, player: player) }

        ZStack {
            if oled {
                Color.black.ignoresSafeArea()
            } else if let track = player.current, let artworkURLs {
                LyricsBackdrop(
                    trackID: track.id,
                    localURL: artworkURLs.local,
                    remoteURL: artworkURLs.remote,
                    isPlaying: player.isPlaying
                )
                .ignoresSafeArea()
            } else {
                Color(white: 0.06).ignoresSafeArea()
            }

            VStack(spacing: 0) {
                if let track = player.current {
                    header(track, artworkURLs: artworkURLs)

                    ZStack(alignment: .bottom) {
                        Group {
                            if let source = activeProvider, let document = activeDocument {
                                LyricsStageView(
                                    document: document,
                                    source: source,
                                    player: player,
                                    follow: $follow
                                )
                                .id("\(track.id)-\(source.id)")
                                .transition(.opacity)
                            } else if isSearching {
                                LyricsLoadingSkeleton()
                                    .transition(.opacity)
                            } else {
                                emptyState
                                    .transition(.opacity)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .motion(.easeInOut(duration: 0.28), value: stage)

                        if let document = activeDocument, document.synchronized, !follow {
                            returnToCurrentPill
                                .padding(.bottom, 12)
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .opacity.combined(with: .move(edge: .bottom))
                                )
                        }
                    }
                    .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86), value: follow)

                    bottomDock(track: track)
                }
            }
            .offset(y: max(dismissDragOffset, releasedOffset))
            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85), value: dismissDragOffset == 0)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $choosingProvider) {
            providerPicker
                .preferredColorScheme(.dark)
        }
        .task(id: "\(player.current?.id ?? "")-\(refreshNonce)") {
            guard !Task.isCancelled, let track = player.current else { return }
            let force = refreshTrackID == track.id
            refreshTrackID = nil
            await loadLyrics(for: track, forceRefresh: force)
        }
        .onChange(of: choosingProvider) { opened in
            // An in-flight lookup already checks the picker before its second stage.
            if opened && !isLoading && !searchedAll { refreshNonce += 1 }
        }
    }

    // MARK: - Header

    private func header(_ track: Track, artworkURLs: (local: URL?, remote: URL?)?) -> some View {
        VStack(spacing: 10) {
            Capsule()
                .fill(Color.white.opacity(0.28))
                .frame(width: 36, height: 4)
                .padding(.top, 8)
                .accessibilityHidden(true)

            HStack(spacing: 12) {
                Crossfade(id: track.id, alignment: .leading) {
                    HStack(spacing: 12) {
                        DirectTrackArtwork(
                            trackID: track.id,
                            local: artworkURLs?.local,
                            remote: artworkURLs?.remote,
                            size: 46,
                            corner: 9
                        )
                        .shadow(color: .black.opacity(0.32), radius: 10, y: 4)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(track.artist)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white.opacity(0.62))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.12), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Закрыть текст")
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 6)
        }
        .contentShape(Rectangle())
        .gesture(headerDismissGesture)
    }

    private var headerDismissGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($dismissDragOffset) { value, state, _ in
                state = value.translation.height > 0 ? value.translation.height * 0.65 : 0
            }
            .onEnded { value in
                let shouldDismiss = value.translation.height > 90 || value.predictedEndTranslation.height > 180
                if shouldDismiss {
                    releasedOffset = max(0, value.translation.height * 0.65)
                    dismiss()
                }
            }
    }

    // MARK: - Return Pill & Empty State

    private var returnToCurrentPill: some View {
        Button {
            AppHaptics.lightImpact()
            follow = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "scope")
                    .font(.system(size: 12, weight: .semibold))
                Text("К текущей строке")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        }
        .buttonStyle(LyricPressScaleStyle())
    }

    private var emptyState: some View {
        let hadNetworkError = results.values.contains {
            if case .failed = $0 { return true }
            return false
        }
        return VStack(spacing: 14) {
            Image(systemName: hadNetworkError ? "wifi.exclamationmark" : "quote.bubble")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.white.opacity(0.42))

            VStack(spacing: 5) {
                Text(hadNetworkError ? "Не удалось загрузить текст" : "Текст не найден")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.90))
                Text(hadNetworkError ? "Проверьте подключение и попробуйте ещё раз" : "Ни один из источников не вернул текст для этого трека")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(.white.opacity(0.52))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }

            HStack(spacing: 10) {
                Button {
                    AppHaptics.lightImpact()
                    refreshTrackID = player.current?.id
                    refreshNonce += 1
                } label: {
                    Text("Повторить")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(LyricPressScaleStyle())

                Button {
                    choosingProvider = true
                } label: {
                    Text("Источники")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(LyricPressScaleStyle())
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 32)
    }

    // MARK: - Bottom Dock

    private func bottomDock(track: Track) -> some View {
        VStack(spacing: 10) {
            LyricsScrubber(
                player: player,
                trackID: track.id,
                sourceLabel: sourceCaption,
                onTapSource: { choosingProvider = true }
            )
            .id(track.id)

            HStack(spacing: 40) {
                Button {
                    AppHaptics.lightImpact()
                    player.previous()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LyricPressScaleStyle())
                .accessibilityLabel("Предыдущий трек")

                Button {
                    AppHaptics.lightImpact()
                    player.toggle()
                } label: {
                    PlayPauseGlyph(playing: player.isPlaying)
                        .frame(width: 24, height: 24)
                        .frame(width: 54, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LyricPressScaleStyle())
                .accessibilityLabel(player.isPlaying ? "Пауза" : "Воспроизвести")

                Button {
                    AppHaptics.lightImpact()
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LyricPressScaleStyle())
                .accessibilityLabel("Следующий трек")
            }
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 26)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private var sourceCaption: String {
        if let source = activeProvider {
            return source.rawValue
        }
        return isSearching ? "Поиск…" : "Источники"
    }

    // MARK: - Provider Picker Sheet

    private var providerPicker: some View {
        let foundProviders = LyricsProvider.allCases
            .filter { hasLyrics($0) }
            .sorted { qualityRank(of: $0) > qualityRank(of: $1) }
        let otherProviders = LyricsProvider.allCases.filter { !hasLyrics($0) }
        let order = PickerKey(
            found: foundProviders,
            checked: results.count,
            active: activeProvider,
            loading: isLoading
        )

        return NavigationView {
            List {
                if !foundProviders.isEmpty {
                    Section(header: Text("Доступно")) {
                        ForEach(foundProviders) { provider in
                            providerRow(provider)
                        }
                    }
                }
                if !otherProviders.isEmpty {
                    Section(header: Text(foundProviders.isEmpty ? "Источники" : "Остальные")) {
                        ForEach(otherProviders) { provider in
                            providerRow(provider)
                        }
                    }
                }
            }
            .motion(value: order)
            .screenCanvas()
            .navigationTitle("Источники текста")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Готово") { choosingProvider = false }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Обновить") {
                        refreshTrackID = player.current?.id
                        refreshNonce += 1
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private struct PickerKey: Equatable {
        let found: [LyricsProvider]
        let checked: Int
        let active: LyricsProvider?
        let loading: Bool
    }

    private func providerRow(_ provider: LyricsProvider) -> some View {
        let available = hasLyrics(provider)
        let isActive = activeProvider == provider
        return Button {
            selected = provider
            follow = true
            persistCache()
            choosingProvider = false
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(provider.rawValue)
                        .font(.system(size: 16, weight: isActive ? .semibold : .regular))
                        .foregroundColor(available ? .primary : .secondary)
                    Crossfade(id: status(provider), alignment: .leading) {
                        Text(status(provider))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                ZStack {
                    if results[provider] == nil && isLoading {
                        ProgressView()
                            .transition(.glyph)
                    } else if isActive {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .transition(.glyph)
                    }
                }
            }
        }
        .disabled(!available)
    }

    // MARK: - Staged Loading & Persistent Cache

    private func loadLyrics(for track: Track, forceRefresh: Bool) async {
        let requestID = UUID()
        loadingID = requestID
        if loadedTrackID != track.id {
            // Otherwise the previous track's lyrics would be shown under the new title.
            forgetResults()
            loadedTrackID = track.id
            checkedCache = false
        }
        isLoading = false
        follow = true
        let offlineURL = player.offline.offlineLyricsURL(for: track.id)
        let cached = await LyricsSessionCache.shared.loadEntry(for: track.id, offlineURL: offlineURL)
        guard !Task.isCancelled, loadingID == requestID, player.current?.id == track.id else { return }

        if let cached, !forceRefresh {
            results = cached.results.filter { _, result in
                if case .failed = result { return false }
                return true
            }
            selected = cached.selected
            automaticProvider = cached.automatic
            automaticRank = cached.automaticRank
            searchedPrimary = cached.searchedPrimary && LyricsProvider.primary.allSatisfy { results[$0] != nil }
            searchedAll = cached.searchedAll && results.count == LyricsProvider.allCases.count
            checkedCache = true
            if activeDocument != nil && !choosingProvider { return }
            if searchedAll { return }
        } else {
            forgetResults()
            checkedCache = true
        }

        isLoading = true
        defer { if loadingID == requestID { isLoading = false } }

        // Stage 1: Query only the top 3 fast/high-quality providers first.
        if !searchedPrimary {
            let tier1 = LyricsProvider.primary.filter { results[$0] == nil }
            await queryProviders(tier1, for: track)
            guard !Task.isCancelled, player.current?.id == track.id else { return }
            searchedPrimary = true
            persistCache()
        }

        // Stop early if Stage 1 already found synchronized lyrics (saves 9 HTTP requests),
        // unless the user explicitly opened the source picker to compare all sources.
        let hasSynced = activeDocument?.synchronized == true
        if hasSynced && !choosingProvider {
            return
        }

        // Stage 2: Fallback to the remaining providers if no synced lyrics were found yet.
        let remaining = LyricsProvider.allCases.filter { results[$0] == nil }
        if !remaining.isEmpty {
            await queryProviders(remaining, for: track)
            guard !Task.isCancelled, player.current?.id == track.id else { return }
        }
        // Preserve the last working offline text if refreshing found no replacement.
        if forceRefresh, activeDocument == nil, let cached,
           let source = cached.selected ?? cached.automatic, case .found = cached.results[source] {
            results[source] = cached.results[source]
            selected = source
            automaticProvider = source
            automaticRank = qualityRank(of: source)
        }
        searchedAll = true
        persistCache()
    }

    private func forgetResults() {
        results = [:]
        selected = nil
        automaticProvider = nil
        automaticRank = 0
        searchedPrimary = false
        searchedAll = false
    }

    private func queryProviders(_ providers: [LyricsProvider], for track: Track) async {
        guard !providers.isEmpty else { return }
        await withTaskGroup(of: (LyricsProvider, LyricsResult).self) { group in
            for provider in providers {
                group.addTask {
                    do {
                        let document = try await LyricsLookup.fetch(provider, track: track)
                        return (provider, document.map(LyricsResult.found) ?? .missing)
                    } catch {
                        return (provider, .failed)
                    }
                }
            }
            for await (provider, result) in group {
                guard !Task.isCancelled, player.current?.id == track.id else {
                    group.cancelAll()
                    break
                }
                results[provider] = result
                if case .found(let document) = result {
                    let rank = document.qualityRank
                    if automaticProvider == nil || rank > automaticRank {
                        automaticProvider = provider
                        automaticRank = rank
                    }
                }
                persistCache()
            }
        }
    }

    private func persistCache() {
        guard let trackID = loadedTrackID, player.current?.id == trackID, activeDocument != nil else { return }
        LyricsSessionCache.shared.store(
            .init(
                results: results,
                selected: selected,
                automatic: automaticProvider,
                automaticRank: automaticRank,
                searchedPrimary: searchedPrimary,
                searchedAll: searchedAll
            ),
            for: trackID,
            offlineSink: { [weak player] saved in
                player?.offline.saveOfflineLyrics(saved, for: trackID)
            }
        )
    }

    private func hasLyrics(_ provider: LyricsProvider) -> Bool {
        if case .found = results[provider] { return true }
        return false
    }

    private func qualityRank(of provider: LyricsProvider) -> Int {
        if case .found(let document) = results[provider] { return document.qualityRank }
        return 0
    }

    private func status(_ provider: LyricsProvider) -> String {
        switch results[provider] {
        case .found(let document):
            let kind: String
            if document.hasWordTimings {
                kind = "По словам"
            } else if document.synchronized {
                kind = "С таймкодами"
            } else {
                kind = "Обычный текст"
            }
            return activeProvider == provider ? "Выбран · \(kind)" : kind
        case .missing: return "Текст не найден"
        case .failed: return "Источник недоступен"
        case nil: return isLoading ? "Идёт поиск…" : "Не проверялся"
        }
    }
}
