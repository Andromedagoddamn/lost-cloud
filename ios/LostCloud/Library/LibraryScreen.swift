import SwiftUI
import UIKit

@MainActor
struct LibraryScreen: View {
    @ObservedObject var library: LibraryStore
    /// Non-observed reference: prevents 1,500-row ForEach storms on play/pause/auto-cache/download.
    let player: PlayerStore
    @EnvironmentObject var router: LibraryRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("lostcloud.native.query") private var query = ""
    @AppStorage("lostcloud.native.sort") private var sort: TrackSort = .downloaded
    @State private var activeFilter: LibraryFilter = .all
    @State private var pinnedIDs: [String]
    @State private var pinnedSet: Set<String>
    @State private var displayed: [Track]
    @State private var displayedItems: [LibraryRowItem]
    @State private var displayedIndex: [String: Int]
    @State private var displayedRevision: UInt64 = 0
    @State private var hasLoadedOnce = false
    @State private var playerError: String?
    @State private var isFiltering = false
    @State private var isVisible = false
    @State private var lastPrefetchIndex = -100
    @State private var artworkPrefetchTask: Task<Void, Never>?
    @State private var filteringTask: Task<Void, Never>?
    @State private var visibleTracker = VisibleRowsTracker()
    /// Query and filter of the last empty result, kept on screen while the next one is computed.
    @State private var emptyContext: EmptyContext?
    /// Held by reference and observed by rows only, so a fade never re-evaluates the list.
    @State private var rowsReveal = RowsReveal()

    // Reveal in library
    @State private var queuedRevealTrack: Track?
    @State private var revealPrompt: RevealPrompt?
    @State private var temporaryRevealActive = false
    @State private var savedSnapshot: SavedLibrarySnapshot?
    @State private var pendingScrollTrackID: String?
    @State private var highlightPendingScroll = false
    @State private var highlightedTrackID: String?
    @State private var scrollTask: Task<Void, Never>?
    @State private var highlightTask: Task<Void, Never>?

    // Multi-select & batch actions
    @StateObject private var rangeDrag = LibraryRangeDrag()
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var pendingDeleteTracks: [Track] = []
    @State private var batchDeleteRunning = false
    @State private var batchDeleteReport: BatchDeleteReport?
    @State private var batchDeleteTask: Task<Void, Never>?
    @State private var batchDownloadTask: Task<Void, Never>?

    // Sync state tracking
    @State private var startingSync = false
    @State private var wasSyncRunning: Bool
    @State private var trackedRunID: Int?
    @State private var syncSummaryTask: Task<Void, Never>?

    // Sheets & station
    @State private var showHistory = false
    @State private var showKaraoke = false
    @State private var showEqualizer = false
    @State private var artistTrack: Track?
    @State private var stationTask: Task<Void, Never>?
    @State private var stationLoading = false
    @State private var stationError: String?
    @State private var stationRequestID = UUID()

    init(library: LibraryStore, player: PlayerStore) {
        _library = ObservedObject(wrappedValue: library)
        self.player = player
        let savedQuery = UserDefaults.standard.string(forKey: "lostcloud.native.query") ?? ""
        let savedSort = TrackSort(rawValue: UserDefaults.standard.string(forKey: "lostcloud.native.sort") ?? "") ?? .downloaded
        let initialPins = LibraryPins.load(for: library.serverURL)
        let initialPinSet = Set(initialPins)
        let initial = Self.filteredTracks(
            library.tracks,
            filter: .all,
            pinnedIDs: initialPinSet,
            query: savedQuery,
            sort: savedSort
        )
        let server = library.serverURL
        _pinnedIDs = State(initialValue: initialPins)
        _pinnedSet = State(initialValue: initialPinSet)
        _displayed = State(initialValue: initial)
        _displayedItems = State(initialValue: Self.buildRowItems(initial, server: server))
        _displayedIndex = State(initialValue: Dictionary(
            initial.enumerated().map { ($0.element.id, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        ))
        _playerError = State(initialValue: player.errorMessage)
        _wasSyncRunning = State(initialValue: library.status?.syncRunning == true)
        _trackedRunID = State(initialValue: library.status?.activeRunID)
    }

    private struct EmptyContext {
        let query: String
        let filter: LibraryFilter
    }

    private struct BannerKey: Equatable {
        let temporaryReveal: Bool
        let prompt: RevealPrompt?
        let deleting: Bool
        let deleteFailures: Int?
        let station: Bool
        let libraryError: String?
        let playerError: String?
    }

    private var bannerKey: BannerKey {
        BannerKey(
            temporaryReveal: temporaryRevealActive,
            prompt: revealPrompt,
            deleting: batchDeleteRunning,
            deleteFailures: batchDeleteReport?.failed.count,
            station: stationLoading,
            libraryError: library.tracks.isEmpty ? nil : library.errorMessage,
            playerError: playerError
        )
    }

    private var effectiveFilter: LibraryFilter { temporaryRevealActive ? .all : activeFilter }
    private var effectiveQuery: String { temporaryRevealActive ? "" : query }
    private var isSyncRunning: Bool { library.status?.syncRunning == true }

    private var hasConfiguredProfile: Bool {
        guard let status = library.status else { return false }
        return !status.profileURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var selectedTracks: [Track] {
        guard !selectedIDs.isEmpty else { return [] }
        return displayed.filter { selectedIDs.contains($0.id) }
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: { temporaryRevealActive ? "" : query },
            set: { newValue in
                if temporaryRevealActive {
                    if !newValue.isEmpty {
                        temporaryRevealActive = false
                        savedSnapshot = nil
                        revealPrompt = nil
                        query = newValue
                    }
                } else {
                    query = newValue
                }
            }
        )
    }

    private var filterBinding: Binding<LibraryFilter> {
        Binding(
            get: { effectiveFilter },
            set: { next in
                AppHaptics.selection()
                if temporaryRevealActive {
                    temporaryRevealActive = false
                    savedSnapshot = nil
                    revealPrompt = nil
                }
                if activeFilter != next {
                    activeFilter = next
                } else {
                    updateDisplayed()
                }
            }
        )
    }

    nonisolated private static func buildRowItems(_ tracks: [Track], server: URL) -> [LibraryRowItem] {
        tracks.map { track in
            LibraryRowItem(
                track: track,
                remoteArtwork: APIQueryBuilder.resolveRemoteURL(track.artworkURL, relativeTo: server)
            )
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                LibraryBannerSections(
                    library: library,
                    player: player,
                    displayed: displayed,
                    temporaryRevealActive: temporaryRevealActive,
                    revealPrompt: revealPrompt,
                    batchDeleteRunning: batchDeleteRunning,
                    batchDeleteReport: batchDeleteReport,
                    stationLoading: stationLoading,
                    playerError: playerError,
                    isSyncRunning: isSyncRunning,
                    onRestoreSavedView: restoreSavedView,
                    onShowTemporarily: showTemporarily,
                    onDismissRevealPrompt: { revealPrompt = nil },
                    onRetryBatchDelete: runBatchDelete,
                    onDismissBatchDeleteReport: { batchDeleteReport = nil },
                    onCancelStation: cancelStation
                )
                tracksSection
            }
            .motion(value: bannerKey)
            .listStyle(.insetGrouped)
            .screenCanvas()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isSelecting {
                    LibrarySelectionActionBar(
                        targets: selectedTracks,
                        library: library,
                        player: player,
                        rowState: player.rowState,
                        isSyncRunning: isSyncRunning,
                        batchDeleteRunning: batchDeleteRunning,
                        onDownload: startBatchDownload,
                        onRemoveOffline: requestBatchOfflineRemoval,
                        onRequestDelete: { pendingDeleteTracks = $0 }
                    )
                    .background(SelectionBarBoundary(drag: rangeDrag))
                    .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationTitle("Медиатека")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: searchBinding, prompt: "Треки и исполнители")
            .onAppear {
                isVisible = true
                if !hasLoadedOnce {
                    hasLoadedOnce = true
                    if displayed.isEmpty && !(effectiveFilter == .offline ? player.offlineTracks : library.tracks).isEmpty {
                        updateDisplayed()
                    } else {
                        prefetchArtwork(around: 0)
                    }
                } else {
                    prefetchArtwork(around: 0)
                }
                captureRouterReveal(proxy: proxy)
                resolveQueuedRevealIfReady(proxy: proxy)
                if let activeHighlight = highlightedTrackID, displayedIndex[activeHighlight] != nil {
                    scheduleScroll(to: activeHighlight, highlight: false, delayNs: 50_000_000, proxy: proxy)
                }
            }
            .onDisappear {
                rangeDrag.finish()
                isVisible = false
                artworkPrefetchTask?.cancel()
            }
            .onChange(of: router.pendingReveal) { _ in
                if isVisible { captureRouterReveal(proxy: proxy) }
            }
            .onChange(of: query) { _ in
                if !temporaryRevealActive { updateDisplayed(motion: .rows) }
            }
            .onChange(of: sort) { _ in updateDisplayed(motion: .reorder) }
            .onChange(of: activeFilter) { _ in
                if !temporaryRevealActive { updateDisplayed(motion: .rows) }
            }
            .onChange(of: library.catalogRevision) { _ in updateDisplayed(motion: .catalog) }
            .onChange(of: library.status?.syncRunning) { running in
                handleSyncStateChange(running: running == true, activeRunID: library.status?.activeRunID)
            }
            .onChange(of: library.status?.activeRunID) { runID in
                if library.status?.syncRunning == true, let runID {
                    trackedRunID = runID
                }
            }
            .onChange(of: library.isLoading) { loading in
                if !loading { resolveQueuedRevealIfReady(proxy: proxy) }
            }
            .onChange(of: isFiltering) { filtering in
                guard !filtering else { return }
                resolveQueuedRevealIfReady(proxy: proxy)
            }
            .onChange(of: displayedRevision) { _ in
                rangeDrag.finish()
                guard !isFiltering else { return }
                if let targetID = pendingScrollTrackID {
                    let shouldHighlight = highlightPendingScroll
                    pendingScrollTrackID = nil
                    highlightPendingScroll = false
                    if displayedIndex[targetID] != nil {
                        scheduleScroll(to: targetID, highlight: shouldHighlight, proxy: proxy)
                    }
                }
                if case let .notInArchive(track) = revealPrompt, library.track(withID: track.id) != nil {
                    if displayedIndex[track.id] != nil {
                        revealPrompt = nil
                        scheduleScroll(to: track.id, highlight: true, proxy: proxy)
                    } else {
                        revealPrompt = .filteredOut(track)
                    }
                }
                resolveQueuedRevealIfReady(proxy: proxy)
            }
            .onReceive(player.offline.$offlineTracks) { tracks in
                if effectiveFilter == .offline { updateDisplayed(offlineSnapshot: tracks, motion: .catalog) }
            }
            .onReceive(player.$current) { _ in if stationLoading { cancelStation() } }
            .onReceive(player.$errorMessage) { msg in if playerError != msg { playerError = msg } }
            .onChange(of: library.serverURL) { newServer in
                handleServerChange(to: newServer)
            }
            .refreshable { await library.refresh() }
            .modifier(LibraryToolbarModifier(
                isSelecting: isSelecting,
                selectedCount: selectedIDs.count,
                isAllSelected: selectedIDs.count == displayed.count && !displayed.isEmpty,
                isDisplayedEmpty: displayed.isEmpty,
                isSyncRunning: isSyncRunning,
                onToggleSelectAll: toggleSelectAll,
                onExitSelection: {
                    AppHaptics.selection()
                    exitSelectionMode()
                },
                leadingMenu: { libraryActionsMenu },
                trailingMenu: { librarySortMenu }
            ))
            .sheet(isPresented: $showHistory) {
                NavigationView { HistoryScreen(store: library) }.navigationViewStyle(.stack)
            }
            .sheet(isPresented: $showKaraoke) {
                NavigationView { KaraokeScreen() }.navigationViewStyle(.stack)
            }
            .sheet(isPresented: $showEqualizer) {
                NavigationView { EqualizerScreen(player: player, library: library) }.navigationViewStyle(.stack)
            }
            .sheet(item: $artistTrack) { track in
                NavigationView { ArtistScreen(track: track, library: library, player: player) }.navigationViewStyle(.stack)
            }
            .alert("Не удалось запустить станцию", isPresented: Binding(
                get: { stationError != nil }, set: { if !$0 { stationError = nil } }
            )) {
                Button("OK", role: .cancel) { stationError = nil }
            } message: { Text(stationError ?? "") }
            .alert(
                pendingDeleteTracks.count > 1
                    ? "Удалить из архива (\(pendingDeleteTracks.count))?"
                    : "Удалить из архива?",
                isPresented: Binding(
                    get: { !pendingDeleteTracks.isEmpty }, set: { if !$0 { pendingDeleteTracks = [] } }
                )
            ) {
                Button(
                    pendingDeleteTracks.count > 1 ? "Удалить (\(pendingDeleteTracks.count))" : "Удалить",
                    role: .destructive
                ) {
                    let targets = pendingDeleteTracks
                    pendingDeleteTracks = []
                    runBatchDelete(targets)
                }
                Button("Отмена", role: .cancel) { pendingDeleteTracks = [] }
            } message: {
                if pendingDeleteTracks.count > 1 {
                    Text("Выбранные треки (\(pendingDeleteTracks.count)) будут удалены с сервера. Это не удалит лайки в SoundCloud.")
                } else {
                    Text("Трек будет удалён с сервера. Это не удалит лайк в SoundCloud.")
                }
            }
        }
    }

    // MARK: - Sections & Rows

    @ViewBuilder
    private var tracksSection: some View {
        Section {
            if library.isLoading && displayed.isEmpty && library.tracks.isEmpty {
                HStack { Spacer(); ProgressView("Загружаем медиатеку…"); Spacer() }.padding(.vertical, 30)
            } else if displayed.isEmpty && (!isFiltering || emptyContext != nil) {
                let held = isFiltering ? emptyContext : nil
                LibraryEmptyState(
                    library: library,
                    effectiveQuery: held?.query ?? effectiveQuery,
                    effectiveFilter: held?.filter ?? effectiveFilter,
                    hasConfiguredProfile: hasConfiguredProfile,
                    isSyncRunning: isSyncRunning,
                    startingSync: startingSync,
                    onResetFilters: resetFilters,
                    onOpenSettings: {
                        AppHaptics.selection()
                        router.showSettings()
                    },
                    onShowHistory: {
                        AppHaptics.selection()
                        showHistory = true
                    },
                    onTriggerSync: triggerSync
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(displayedItems) { item in
                    trackRow(item)
                }
            }
        } header: {
            HStack {
                Text(effectiveFilter.sectionTitle)
                Spacer()
                Text("\(displayed.count)").monospacedDigit()
            }
            .transaction { $0.animation = nil }
        }
    }

    @ViewBuilder
    private func trackRow(_ item: LibraryRowItem) -> some View {
        let track = item.track
        let isPinned = pinnedSet.contains(track.id)
        let isSelected = selectedIDs.contains(track.id)
        let isHighlighted = highlightedTrackID == track.id
        Button {
            if isSelecting {
                toggleSelection(track)
            } else {
                AppHaptics.selection()
                cancelStation()
                player.activate(track, within: displayed, using: library)
            }
        } label: {
            PlaybackTrackRow(
                track: track,
                remoteArtwork: item.remoteArtwork,
                player: player,
                isPinned: isPinned,
                isSelecting: isSelecting,
                isSelected: isSelected,
                animateSelection: true
            )
            .overlayPreferenceValue(SelectionIndicatorBounds.self) { indicator in
                if isSelecting, let indicator, let index = displayedIndex[track.id] {
                    GeometryReader { proxy in
                        RangeTarget(drag: rangeDrag, index: index) {
                            guard isSelecting, displayed.indices.contains(index),
                                  displayed[index].id == track.id else { return nil }
                            return (TrackRangeSelection(tracks: displayed, anchor: index, original: selectedIDs), $selectedIDs)
                        }
                        .frame(width: proxy[indicator].width + TrackRowCell.spacing, height: proxy.size.height)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
        .id(item.id)
        .buttonStyle(.plain)
        .modifier(RowsRevealEffect(reveal: rowsReveal))
        .listRowBackground(isHighlighted ? libraryAccent.opacity(0.18) : nil)
        .onAppear {
            visibleTracker.insert(track.id)
            if let index = displayedIndex[track.id] { prefetchArtwork(around: index) }
        }
        .onDisappear {
            visibleTracker.remove(track.id)
        }
        .contextMenu {
            if !isSelecting {
                TrackActions(
                    track: track,
                    library: library,
                    player: player,
                    queue: displayed,
                    delete: { pendingDeleteTracks = [track] },
                    artist: { artistTrack = track },
                    station: { startStation(track) },
                    isPinned: isPinned,
                    togglePin: { togglePin(track) }
                )
            }
        }
        .swipeActions(edge: .leading) {
            if !isSelecting {
                Button {
                    AppHaptics.selection()
                    artistTrack = track
                } label: {
                    Label("Исполнитель", systemImage: "person.crop.circle")
                }
                .tint(.indigo)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isSelecting {
                Button {
                    AppHaptics.selection()
                    startStation(track)
                } label: {
                    Label("Станция", systemImage: "dot.radiowaves.left.and.right")
                }
                .tint(libraryAccent)
            }
        }
    }

    private var libraryActionsMenu: some View {
        Menu {
            Button { enterSelectionMode() } label: {
                Label("Выбрать", systemImage: "checkmark.circle")
            }
            .disabled(displayed.isEmpty)
            Divider()
            Button { triggerSync() } label: {
                Label("Синхронизировать", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(startingSync || isSyncRunning)
            Button { showEqualizer = true } label: {
                Label("Эквалайзер", systemImage: "slider.vertical.3")
            }
            Button { showKaraoke = true } label: {
                Label("Караоке", systemImage: "mic")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Действия медиатеки")
    }

    private var librarySortMenu: some View {
        Menu {
            Picker("Показывать", selection: filterBinding) {
                ForEach(LibraryFilter.allCases) { item in
                    Label(item.rawValue, systemImage: item.icon).tag(item)
                }
            }
            Picker("Сортировка", selection: $sort) {
                ForEach(TrackSort.allCases) { item in
                    Label(item.rawValue, systemImage: item.icon).tag(item)
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
        }
        .accessibilityLabel("Фильтр и сортировка")
    }

    // MARK: - Actions & Filtering

    private func setPins(_ next: [String], server: URL) {
        pinnedIDs = next
        pinnedSet = Set(next)
        LibraryPins.save(next, for: server)
    }

    private func togglePin(_ track: Track) {
        var next = pinnedIDs
        if let index = next.firstIndex(of: track.id) {
            next.remove(at: index)
        } else {
            next.insert(track.id, at: 0)
        }
        setPins(next, server: library.serverURL)
        updateDisplayed(motion: .rows)
    }

    private func startStation(_ track: Track) {
        stationTask?.cancel()
        let requestID = UUID()
        stationRequestID = requestID
        stationLoading = true
        let base = library.serverURL
        stationTask = Task {
            do {
                let tracks = try await TrackStation.tracks(for: track, server: base)
                guard !Task.isCancelled, stationRequestID == requestID, base == library.serverURL else { return }
                stationLoading = false
                player.play(track, within: tracks, using: library)
            } catch is CancellationError {
                if stationRequestID == requestID { stationLoading = false }
            } catch {
                guard stationRequestID == requestID else { return }
                stationLoading = false
                stationError = error.localizedDescription
            }
        }
    }

    private func cancelStation() {
        stationRequestID = UUID()
        stationTask?.cancel()
        stationLoading = false
    }

    private func triggerSync() {
        guard !startingSync, !isSyncRunning else { return }
        AppHaptics.selection()
        startingSync = true
        let server = library.serverURL
        Task {
            defer {
                if server == library.serverURL { startingSync = false }
            }
            await library.sync()
        }
    }

    private func startBatchDownload(_ tracks: [Track]) {
        let targets = tracks.filter { !player.isOffline($0) && !player.downloadingIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        AppHaptics.selection()
        batchDownloadTask?.cancel()
        let server = library.serverURL
        player.feedback.show("Сохранение на устройство: \(targets.count)")
        batchDownloadTask = Task {
            for track in targets {
                guard !Task.isCancelled, server == library.serverURL else { break }
                await player.download(track, using: library)
            }
        }
    }

    private func requestBatchOfflineRemoval(_ tracks: [Track]) {
        let offlineTargets = tracks.filter { player.isOffline($0) }
        guard !offlineTargets.isEmpty else { return }
        AppHaptics.selection()
        player.feedback.scheduleRemoval(offlineTargets, player: player)
        selectedIDs.subtract(offlineTargets.map(\.id))
    }

    private func runBatchDelete(_ targets: [Track]) {
        guard !targets.isEmpty, !batchDeleteRunning else { return }
        guard !isSyncRunning else {
            player.feedback.show("Удаление недоступно во время синхронизации")
            return
        }
        AppHaptics.selection()
        batchDeleteTask?.cancel()
        batchDeleteRunning = true
        batchDeleteReport = nil
        let server = library.serverURL
        batchDeleteTask = Task {
            let failed = await library.deleteBatch(targets)
            guard !Task.isCancelled, server == library.serverURL else {
                if server == library.serverURL { batchDeleteRunning = false }
                return
            }
            batchDeleteRunning = false
            let failedIDs = Set(failed.map(\.id))
            let deletedIDs = Set(targets.map(\.id)).subtracting(failedIDs)
            if !deletedIDs.isEmpty {
                let remainingPins = pinnedIDs.filter { !deletedIDs.contains($0) }
                if remainingPins != pinnedIDs {
                    setPins(remainingPins, server: server)
                }
            }
            let succeeded = max(0, targets.count - failed.count)
            if failed.isEmpty {
                selectedIDs.subtract(deletedIDs)
                if isSelecting { exitSelectionMode() }
                player.feedback.show(succeeded == 1 ? "Трек удалён из архива" : "Удалено из архива: \(succeeded)")
            } else {
                selectedIDs = failedIDs
                batchDeleteReport = BatchDeleteReport(succeeded: succeeded, failed: failed)
                let message = succeeded > 0
                    ? "Удалено: \(succeeded), ошибок: \(failed.count)"
                    : "Не удалось удалить: \(failed.count)"
                player.feedback.show(message, action: isSyncRunning ? nil : "Повторить") {
                    runBatchDelete(failed)
                }
            }
        }
    }

    private func enterSelectionMode() {
        guard !displayed.isEmpty else { return }
        AppHaptics.selection()
        setSelectionMode(true)
    }

    private func exitSelectionMode() {
        setSelectionMode(false)
    }

    private func setSelectionMode(_ enabled: Bool) {
        if !enabled { rangeDrag.stop() }
        withAnimation(reduceMotion ? nil : SelectionMotion.animation) {
            isSelecting = enabled
            selectedIDs.removeAll()
        }
    }

    private func toggleSelection(_ track: Track) {
        AppHaptics.selection()
        if selectedIDs.contains(track.id) {
            selectedIDs.remove(track.id)
        } else {
            selectedIDs.insert(track.id)
        }
    }

    private func toggleSelectAll() {
        AppHaptics.selection()
        let allIDs = Set(displayed.map(\.id))
        if selectedIDs.count == allIDs.count && !allIDs.isEmpty {
            selectedIDs.removeAll()
        } else {
            selectedIDs = allIDs
        }
    }

    private func handleSyncStateChange(running: Bool, activeRunID: Int?) {
        if running {
            wasSyncRunning = true
            if let activeRunID { trackedRunID = activeRunID }
        } else if wasSyncRunning {
            wasSyncRunning = false
            let finishedRunID = trackedRunID
            trackedRunID = nil
            fetchSyncCompletionSummary(runID: finishedRunID)
        }
    }

    private func fetchSyncCompletionSummary(runID: Int?) {
        syncSummaryTask?.cancel()
        let server = library.serverURL
        syncSummaryTask = Task {
            do {
                let page: SyncHistoryPage = try await library.request("/api/sync/history?include_tracks=false")
                guard !Task.isCancelled, server == library.serverURL else { return }
                let run = runID.flatMap { id in page.items.first { $0.id == id } }
                    ?? page.items.first { $0.status != "running" }
                if let run {
                    switch run.status {
                    case "completed":
                        if run.newTracks > 0 {
                            player.feedback.show("Синхронизация завершена · новых треков: \(run.newTracks)", action: "История") {
                                showHistory = true
                            }
                        } else {
                            player.feedback.show("Синхронизация завершена · новых треков нет")
                        }
                    case "failed":
                        player.feedback.show("Синхронизация завершилась с ошибкой", action: "История") {
                            showHistory = true
                        }
                    case "interrupted":
                        player.feedback.show("Синхронизация прервана", action: "История") {
                            showHistory = true
                        }
                    default:
                        player.feedback.show("Синхронизация завершена")
                    }
                } else {
                    player.feedback.show("Синхронизация завершена")
                }
            } catch {
                guard !Task.isCancelled, server == library.serverURL else { return }
                player.feedback.show("Синхронизация завершена")
            }
        }
    }

    private func captureRouterReveal(proxy: ScrollViewProxy) {
        guard let track = router.pendingReveal else { return }
        router.pendingReveal = nil
        queuedRevealTrack = track
        if isSelecting { exitSelectionMode() }
        resolveQueuedRevealIfReady(proxy: proxy)
    }

    private func resolveQueuedRevealIfReady(proxy: ScrollViewProxy) {
        guard !isFiltering, let track = queuedRevealTrack else { return }
        if library.isLoading && library.tracks.isEmpty { return }
        queuedRevealTrack = nil

        if displayedIndex[track.id] != nil {
            revealPrompt = nil
            scheduleScroll(to: track.id, highlight: true, delayNs: isVisible ? 50_000_000 : 250_000_000, proxy: proxy)
            UIAccessibility.post(notification: .announcement, argument: "Показан трек \(track.title)")
        } else if library.track(withID: track.id) != nil {
            revealPrompt = .filteredOut(track)
            UIAccessibility.post(notification: .announcement, argument: "Трек скрыт текущим фильтром. Доступно временное отображение.")
        } else {
            revealPrompt = .notInArchive(track)
            UIAccessibility.post(notification: .announcement, argument: "Трека нет в архиве. Можно добавить в архив.")
        }
    }

    private func showTemporarily(_ track: Track) {
        AppHaptics.selection()
        if savedSnapshot == nil {
            savedSnapshot = SavedLibrarySnapshot(
                filter: activeFilter,
                query: query,
                sort: sort,
                anchorTrackID: visibleTracker.topTrackID(in: displayedIndex)
            )
        }
        revealPrompt = nil
        temporaryRevealActive = true
        pendingScrollTrackID = track.id
        highlightPendingScroll = true
        updateDisplayed()
    }

    private func restoreSavedView() {
        AppHaptics.selection()
        guard let snapshot = savedSnapshot else {
            temporaryRevealActive = false
            updateDisplayed()
            return
        }
        temporaryRevealActive = false
        savedSnapshot = nil
        revealPrompt = nil
        activeFilter = snapshot.filter
        sort = snapshot.sort
        if query != snapshot.query { query = snapshot.query }
        pendingScrollTrackID = snapshot.anchorTrackID
        highlightPendingScroll = false
        updateDisplayed()
    }

    private func scheduleScroll(to trackID: String, highlight: Bool, delayNs: UInt64 = 50_000_000, proxy: ScrollViewProxy) {
        scrollTask?.cancel()
        let server = library.serverURL
        scrollTask = Task {
            do { try await Task.sleep(nanoseconds: delayNs) } catch { return }
            guard !Task.isCancelled, server == library.serverURL, displayedIndex[trackID] != nil else { return }
            if reduceMotion {
                proxy.scrollTo(trackID, anchor: .center)
            } else {
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(trackID, anchor: .center) }
            }
            if highlight { triggerHighlight(trackID) }
        }
    }

    private func triggerHighlight(_ trackID: String) {
        highlightTask?.cancel()
        if reduceMotion {
            highlightedTrackID = trackID
        } else {
            withAnimation(.easeInOut(duration: 0.25)) { highlightedTrackID = trackID }
        }
        highlightTask = Task {
            do { try await Task.sleep(nanoseconds: 2_200_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            if reduceMotion {
                highlightedTrackID = nil
            } else {
                withAnimation(.easeOut(duration: 0.35)) { highlightedTrackID = nil }
            }
        }
    }

    private func resetFilters() {
        AppHaptics.selection()
        temporaryRevealActive = false
        savedSnapshot = nil
        revealPrompt = nil
        activeFilter = .all
        if !query.isEmpty { query = "" } else { updateDisplayed() }
    }

    private func handleServerChange(to newServer: URL) {
        cancelStation()
        scrollTask?.cancel()
        highlightTask?.cancel()
        batchDeleteTask?.cancel()
        batchDownloadTask?.cancel()
        syncSummaryTask?.cancel()
        queuedRevealTrack = nil
        revealPrompt = nil
        temporaryRevealActive = false
        savedSnapshot = nil
        pendingScrollTrackID = nil
        highlightedTrackID = nil
        pendingDeleteTracks = []
        batchDeleteRunning = false
        batchDeleteReport = nil
        rangeDrag.stop()
        isSelecting = false
        selectedIDs.removeAll()
        startingSync = false
        wasSyncRunning = false
        trackedRunID = nil
        artistTrack = nil
        visibleTracker.clear()
        let loaded = LibraryPins.load(for: newServer)
        pinnedIDs = loaded
        pinnedSet = Set(loaded)
        updateDisplayed()
    }

    private enum ListMotion {
        /// Replace the contents at once.
        case none
        /// Rows leave, arrive and close up in place.
        case rows
        /// A refresh from outside: animate small changes, never a whole new catalog.
        case catalog
        /// Nearly every row changes its place.
        case reorder
    }

    private func updateDisplayed(offlineSnapshot: [Track]? = nil, motion: ListMotion = .none) {
        artworkPrefetchTask?.cancel()
        let filter = effectiveFilter
        let source: [Track] = (filter == .offline) ? (offlineSnapshot ?? player.offlineTracks) : library.tracks
        let currentQuery = effectiveQuery
        let currentSort = sort
        let pins = pinnedSet
        filteringTask?.cancel()
        if source.isEmpty {
            displayed = []
            displayedItems = []
            displayedIndex = [:]
            displayedRevision &+= 1
            visibleTracker.clear()
            if isSelecting { selectedIDs.removeAll() }
            emptyContext = nil
            isFiltering = false
            return
        }
        let server = library.serverURL
        isFiltering = true
        filteringTask = Task {
            if !currentQuery.isEmpty { try? await Task.sleep(nanoseconds: 16_000_000) }
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) { () -> ([Track], [LibraryRowItem]) in
                let result = Self.filteredTracks(
                    source,
                    filter: filter,
                    pinnedIDs: pins,
                    query: currentQuery,
                    sort: currentSort
                )
                let items = Self.buildRowItems(result, server: server)
                return (result, items)
            }
            let (result, items) = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, library.serverURL == server else { return }
            let indexMap = Dictionary(
                result.enumerated().map { ($0.element.id, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            let apply = {
                displayed = result
                displayedItems = items
                displayedIndex = indexMap
                if isSelecting {
                    selectedIDs = selectedIDs.filter { indexMap[$0] != nil }
                }
                displayedRevision &+= 1
                emptyContext = result.isEmpty ? EmptyContext(query: currentQuery, filter: filter) : nil
                isFiltering = false
            }
            // A queued scroll needs the final row positions straight away.
            switch pendingScrollTrackID == nil ? motion : .none {
            case .rows:
                withMotion { apply() }
            case .catalog where Self.changedRows(from: displayedIndex, to: indexMap) <= 200:
                withMotion { apply() }
            case .reorder where result.count <= 200:
                withMotion { apply() }
            case .reorder:
                apply()
                rowsReveal.play()
            case .none, .catalog:
                apply()
            }
            prefetchArtwork(around: 0, force: true)
        }
    }

    /// Added and removed rows, or everything when the list was or becomes empty.
    nonisolated private static func changedRows(from old: [String: Int], to new: [String: Int]) -> Int {
        guard !old.isEmpty, !new.isEmpty else { return .max }
        let removed = old.keys.reduce(0) { new[$1] == nil ? $0 + 1 : $0 }
        return removed + new.count - (old.count - removed)
    }

    private func prefetchArtwork(around index: Int, force: Bool = false) {
        guard displayed.indices.contains(index) else { return }
        if !force && abs(index - lastPrefetchIndex) < 6 { return }
        lastPrefetchIndex = index
        artworkPrefetchTask?.cancel()
        let end = min(displayed.count, index + 25)
        let start = max(0, index - 6)
        let nearby = Array(displayed[index..<end]) + Array(displayed[start..<index].reversed())
        artworkPrefetchTask = Task {
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            await ArtworkPrefetch.warm(nearby, library: library, player: player)
        }
    }

    nonisolated private static func filteredTracks(
        _ source: [Track],
        filter: LibraryFilter,
        pinnedIDs: Set<String>,
        query: String,
        sort: TrackSort
    ) -> [Track] {
        guard !Task.isCancelled else { return [] }
        let scoped = filter == .pinned ? source.filter { pinnedIDs.contains($0.id) } : source
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.isEmpty ? scoped : NativeSearch.filter(scoped, query: trimmed)
        guard !Task.isCancelled else { return [] }
        let sorted = NativeSearch.sort(filtered, by: sort, isFullCatalog: trimmed.isEmpty && filter == .all)
        guard !Task.isCancelled else { return [] }
        guard filter != .pinned, !pinnedIDs.isEmpty else { return sorted }
        var pinned: [Track] = []
        var rest: [Track] = []
        pinned.reserveCapacity(min(pinnedIDs.count, sorted.count))
        rest.reserveCapacity(sorted.count)
        for track in sorted {
            if pinnedIDs.contains(track.id) {
                pinned.append(track)
            } else {
                rest.append(track)
            }
        }
        return pinned + rest
    }
}
