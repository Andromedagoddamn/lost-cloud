import SwiftUI
import UIKit

private let accent = libraryAccent

@MainActor
private func lightHaptic() {
    UISelectionFeedbackGenerator().selectionChanged()
}

private struct LibraryRowItem: Identifiable, Sendable {
    let track: Track
    let remoteArtwork: URL?
    var id: String { track.id }
}

private enum LibraryFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "Все"
    case offline = "На устройстве"
    case pinned = "Закреплённые"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "music.note.list"
        case .offline: return "arrow.down.circle"
        case .pinned: return "pin"
        }
    }

    var sectionTitle: String {
        switch self {
        case .all: return "Все треки"
        case .offline: return "На устройстве"
        case .pinned: return "Закреплённые"
        }
    }
}

private enum LibraryPins {
    private static func key(for server: URL) -> String {
        "lostcloud.pinned." + server.absoluteString
    }

    static func load(for server: URL) -> [String] {
        UserDefaults.standard.stringArray(forKey: key(for: server)) ?? []
    }

    static func save(_ ids: [String], for server: URL) {
        UserDefaults.standard.set(ids, forKey: key(for: server))
    }
}

/// Tracks currently visible row IDs without publishing so 120 Hz scrolling never
/// invalidates LibraryScreen.
private final class VisibleRowsTracker {
    private var visibleIDs: Set<String> = []

    func insert(_ id: String) {
        visibleIDs.insert(id)
    }

    func remove(_ id: String) {
        visibleIDs.remove(id)
    }

    func clear() {
        visibleIDs.removeAll()
    }

    func topTrackID(in indexMap: [String: Int]) -> String? {
        visibleIDs.compactMap { id -> (String, Int)? in
            guard let index = indexMap[id] else { return nil }
            return (id, index)
        }
        .min { $0.1 < $1.1 }?.0
    }
}

private struct SavedLibrarySnapshot {
    let filter: LibraryFilter
    let query: String
    let sort: TrackSort
    let anchorTrackID: String?
}

private enum RevealPrompt: Equatable {
    case filteredOut(Track)
    case notInArchive(Track)

    var track: Track {
        switch self {
        case let .filteredOut(track), let .notInArchive(track):
            return track
        }
    }
}

private struct BatchDeleteReport: Equatable {
    let total: Int
    let succeeded: Int
    let failed: [Track]
}

private struct LibrarySyncHistoryPage: Decodable {
    let items: [LibrarySyncRun]
}

private struct LibrarySyncRun: Decodable {
    let id: Int
    let status: String
    let newTracks: Int

    private struct FlexKey: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: FlexKey.self)
        id = try values.decode(Int.self, forKey: FlexKey("id"))
        status = try values.decode(String.self, forKey: FlexKey("status"))
        if values.contains(FlexKey("newTracks")) {
            newTracks = try values.decode(Int.self, forKey: FlexKey("newTracks"))
        } else {
            newTracks = try values.decodeIfPresent(Int.self, forKey: FlexKey("new_tracks")) ?? 0
        }
    }
}

private struct LibrarySyncIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        SyncSymbol(rotating: !reduceMotion && scenePhase == .active)
            .frame(width: 32, height: 32)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Идёт синхронизация")
    }
}

private struct SyncSymbol: UIViewRepresentable {
    let rotating: Bool

    func makeUIView(context: Context) -> SyncSymbolView {
        SyncSymbolView(frame: .zero)
    }

    func updateUIView(_ view: SyncSymbolView, context: Context) {
        view.rotating = rotating
    }
}

private final class SyncSymbolView: UIView {
    private let symbol = UIImageView()
    private let rotationKey = "sync.rotation"
    var rotating = false {
        didSet { updateRotation() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let config = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        symbol.image = UIImage(systemName: "arrow.triangle.2.circlepath", withConfiguration: config)
        symbol.tintColor = .systemGray
        symbol.contentMode = .center
        symbol.frame = bounds
        symbol.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(symbol)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateRotation()
    }

    private func updateRotation() {
        let layer = symbol.layer
        guard rotating, window != nil else {
            layer.removeAnimation(forKey: rotationKey)
            return
        }
        guard layer.animation(forKey: rotationKey) == nil else { return }

        // Match speed across the loop boundary. Even the slowest part keeps
        // moving at 75% of the average speed, without a pause between turns.
        let turn = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        turn.values = (0...60).map { step -> NSNumber in
            let angle = Double(step) * (2 * Double.pi / 60)
            return NSNumber(value: angle - 0.25 * sin(angle))
        }
        turn.calculationMode = .linear
        turn.duration = 2
        turn.repeatCount = .infinity
        // A recreated toolbar item joins the same cycle instead of restarting.
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        turn.beginTime = now - now.truncatingRemainder(dividingBy: turn.duration)
        layer.add(turn, forKey: rotationKey)
    }
}

private struct LibraryToolbarModifier<LeadingMenu: View, TrailingMenu: View>: ViewModifier {
    let isSelecting: Bool
    let isAllSelected: Bool
    let isDisplayedEmpty: Bool
    let isSyncRunning: Bool
    let onToggleSelectAll: () -> Void
    let onExitSelection: () -> Void
    @ViewBuilder let leadingMenu: () -> LeadingMenu
    @ViewBuilder let trailingMenu: () -> TrailingMenu

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.toolbar {
                if isSelecting {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(isAllSelected ? "Снять всё" : "Выбрать всё", action: onToggleSelectAll)
                            .disabled(isDisplayedEmpty)
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Готово", action: onExitSelection)
                            .font(.body.weight(.semibold))
                    }
                } else {
                    ToolbarItem(placement: .navigationBarLeading) { leadingMenu() }
                    if isSyncRunning {
                        ToolbarItem(placement: .navigationBarLeading) { LibrarySyncIndicator() }
                            .sharedBackgroundVisibility(.hidden)
                    }
                    ToolbarItem(placement: .navigationBarTrailing) { trailingMenu() }
                }
            }
        } else {
            legacyToolbar(content)
        }
        #else
        legacyToolbar(content)
        #endif
    }

    private func legacyToolbar(_ content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if isSelecting {
                    Button(isAllSelected ? "Снять всё" : "Выбрать всё", action: onToggleSelectAll)
                        .disabled(isDisplayedEmpty)
                } else {
                    HStack(spacing: 4) {
                        leadingMenu()
                        if isSyncRunning { LibrarySyncIndicator() }
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                if isSelecting {
                    Button("Готово", action: onExitSelection)
                        .font(.body.weight(.semibold))
                } else {
                    trailingMenu()
                }
            }
        }
    }
}

private struct DelayedLoadingSpinner: View {
    let fallbackDuration: Double?
    @State private var showSpinner = false

    var body: some View {
        Group {
            if showSpinner {
                ProgressView()
            } else if let fallbackDuration, fallbackDuration > 0 {
                Text(timeString(fallbackDuration))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
        }
        .task {
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            showSpinner = true
        }
    }
}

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
    @State private var displayed: [Track]
    @State private var displayedItems: [LibraryRowItem]
    @State private var displayedIndex: [String: Int]
    @State private var displayedRevision: UInt64 = 0
    @State private var playerError: String?
    @State private var isFiltering = false
    @State private var isVisible = false
    @State private var lastPrefetchIndex = -100
    @State private var artworkPrefetchTask: Task<Void, Never>?
    @State private var filteringTask: Task<Void, Never>?
    @State private var visibleTracker = VisibleRowsTracker()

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

    // Multi-select and batch actions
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
    @State private var showRecommendations = false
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
        let initial = Self.filteredTracks(
            library.tracks,
            filter: .all,
            pinnedIDs: Set(initialPins),
            query: savedQuery,
            sort: savedSort
        )
        let server = library.serverURL
        _pinnedIDs = State(initialValue: initialPins)
        _displayed = State(initialValue: initial)
        _displayedItems = State(initialValue: Self.buildRowItems(initial, server: server))
        _displayedIndex = State(initialValue: Dictionary(initial.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first }))
        _playerError = State(initialValue: player.errorMessage)
        _wasSyncRunning = State(initialValue: library.status?.syncRunning == true)
        _trackedRunID = State(initialValue: library.status?.activeRunID)
    }

    private var pinnedSet: Set<String> { Set(pinnedIDs) }

    private var effectiveFilter: LibraryFilter {
        temporaryRevealActive ? .all : activeFilter
    }

    private var effectiveQuery: String {
        temporaryRevealActive ? "" : query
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
                lightHaptic()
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

    private var selectedTracks: [Track] {
        guard !selectedIDs.isEmpty else { return [] }
        return displayed.filter { selectedIDs.contains($0.id) }
    }

    private var isSyncRunning: Bool {
        library.status?.syncRunning == true
    }

    private var hasConfiguredProfile: Bool {
        guard let status = library.status else { return false }
        return !status.profileURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    nonisolated private static func buildRowItems(_ tracks: [Track], server: URL) -> [LibraryRowItem] {
        tracks.map { track in
            let remote: URL? = track.artworkURL.flatMap { value in
                guard !value.isEmpty else { return nil }
                if value.hasPrefix("https://") || value.hasPrefix("http://") { return URL(string: value) }
                return URL(string: value, relativeTo: server)?.absoluteURL
            }
            return LibraryRowItem(track: track, remoteArtwork: remote)
        }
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
        lightHaptic()
        startingSync = true
        let server = library.serverURL
        Task {
            defer {
                if server == library.serverURL {
                    startingSync = false
                }
            }
            await library.sync()
        }
    }

    private func togglePin(_ track: Track) {
        var next = pinnedIDs
        if let index = next.firstIndex(of: track.id) {
            next.remove(at: index)
        } else {
            next.insert(track.id, at: 0)
        }
        pinnedIDs = next
        LibraryPins.save(next, for: library.serverURL)
        updateDisplayed()
    }

    private func applyBatchPin(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        lightHaptic()
        let currentSet = pinnedSet
        let allPinned = tracks.allSatisfy { currentSet.contains($0.id) }
        var next = pinnedIDs
        if allPinned {
            let toRemove = Set(tracks.map(\.id))
            next.removeAll { toRemove.contains($0) }
            player.feedback.show("Откреплено треков: \(tracks.count)")
        } else {
            for track in tracks.reversed() where !next.contains(track.id) {
                next.insert(track.id, at: 0)
            }
            player.feedback.show("Закреплено треков: \(tracks.count)")
        }
        pinnedIDs = next
        LibraryPins.save(next, for: library.serverURL)
        updateDisplayed()
    }

    private func startBatchDownload(_ tracks: [Track]) {
        let targets = tracks.filter { !player.isOffline($0) && !player.downloadingIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        lightHaptic()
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
        lightHaptic()
        player.feedback.scheduleRemoval(offlineTargets, player: player)
        selectedIDs.subtract(offlineTargets.map(\.id))
    }

    private func runBatchDelete(_ targets: [Track]) {
        guard !targets.isEmpty, !batchDeleteRunning else { return }
        guard !isSyncRunning else {
            player.feedback.show("Удаление недоступно во время синхронизации")
            return
        }
        lightHaptic()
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
                    pinnedIDs = remainingPins
                    LibraryPins.save(remainingPins, for: server)
                }
            }
            let succeeded = max(0, targets.count - failed.count)
            if failed.isEmpty {
                selectedIDs.subtract(deletedIDs)
                if isSelecting {
                    isSelecting = false
                    selectedIDs.removeAll()
                }
                player.feedback.show(succeeded == 1 ? "Трек удалён из архива" : "Удалено из архива: \(succeeded)")
            } else {
                selectedIDs = failedIDs
                let report = BatchDeleteReport(total: targets.count, succeeded: succeeded, failed: failed)
                batchDeleteReport = report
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
        lightHaptic()
        selectedIDs.removeAll()
        isSelecting = true
    }

    private func exitSelectionMode() {
        isSelecting = false
        selectedIDs.removeAll()
    }

    private func toggleSelection(_ track: Track) {
        lightHaptic()
        if selectedIDs.contains(track.id) {
            selectedIDs.remove(track.id)
        } else {
            selectedIDs.insert(track.id)
        }
    }

    private func toggleSelectAll() {
        lightHaptic()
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
            if let activeRunID {
                trackedRunID = activeRunID
            }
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
                let page: LibrarySyncHistoryPage = try await library.request("/api/sync/history?include_tracks=false")
                guard !Task.isCancelled, server == library.serverURL else { return }
                let run: LibrarySyncRun?
                if let runID {
                    run = page.items.first { $0.id == runID }
                } else {
                    run = page.items.first { $0.status != "running" }
                }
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
        if isSelecting {
            exitSelectionMode()
        }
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
        lightHaptic()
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
        lightHaptic()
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
        if query != snapshot.query {
            query = snapshot.query
        }
        pendingScrollTrackID = snapshot.anchorTrackID
        highlightPendingScroll = false
        updateDisplayed()
    }

    private func scheduleScroll(to trackID: String, highlight: Bool, delayNs: UInt64 = 50_000_000, proxy: ScrollViewProxy) {
        scrollTask?.cancel()
        let server = library.serverURL
        scrollTask = Task {
            // Allow List and any active tab slide to settle before scrolling.
            do { try await Task.sleep(nanoseconds: delayNs) } catch { return }
            guard !Task.isCancelled, server == library.serverURL, displayedIndex[trackID] != nil else { return }
            if reduceMotion {
                proxy.scrollTo(trackID, anchor: .center)
            } else {
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(trackID, anchor: .center)
                }
            }
            if highlight {
                triggerHighlight(trackID)
            }
        }
    }

    private func triggerHighlight(_ trackID: String) {
        highlightTask?.cancel()
        if reduceMotion {
            highlightedTrackID = trackID
        } else {
            withAnimation(.easeInOut(duration: 0.25)) {
                highlightedTrackID = trackID
            }
        }
        highlightTask = Task {
            do { try await Task.sleep(nanoseconds: 2_200_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            if reduceMotion {
                highlightedTrackID = nil
            } else {
                withAnimation(.easeOut(duration: 0.35)) {
                    highlightedTrackID = nil
                }
            }
        }
    }

    private func resetFilters() {
        lightHaptic()
        temporaryRevealActive = false
        savedSnapshot = nil
        revealPrompt = nil
        activeFilter = .all
        if !query.isEmpty {
            query = ""
        } else {
            updateDisplayed()
        }
    }

    private func updateDisplayed(offlineSnapshot: [Track]? = nil) {
        artworkPrefetchTask?.cancel()
        let filter = effectiveFilter
        let source: [Track]
        switch filter {
        case .all, .pinned:
            source = library.tracks
        case .offline:
            source = offlineSnapshot ?? player.offlineTracks
        }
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
            isFiltering = false
            return
        }
        let server = library.serverURL
        isFiltering = true
        filteringTask = Task {
            // Native bit-parallel search runs in <0.5 ms; only coalesce rapid keystrokes by 1 frame (16 ms).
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
            let (result, items) = await withTaskCancellationHandler(operation: {
                await work.value
            }, onCancel: {
                work.cancel()
            })
            guard !Task.isCancelled, library.serverURL == server else { return }
            displayed = result
            displayedItems = items
            let indexMap = Dictionary(result.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
            displayedIndex = indexMap
            if isSelecting {
                selectedIDs = selectedIDs.filter { indexMap[$0] != nil }
            }
            displayedRevision &+= 1
            isFiltering = false
            prefetchArtwork(around: 0, force: true)
        }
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

    var body: some View {
        ScrollViewReader { proxy in
            List {
                bannerSections
                tracksSection
            }
            .listStyle(.insetGrouped)
            .screenCanvas()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isSelecting {
                    selectionActionBar
                }
            }
            .navigationTitle(isSelecting ? "Выбрано: \(selectedTracks.count)" : "Медиатека")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: searchBinding, prompt: "Треки и исполнители")
            .onAppear {
                isVisible = true
                if displayed.isEmpty && !(effectiveFilter == .offline ? player.offlineTracks : library.tracks).isEmpty {
                    updateDisplayed()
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
                isVisible = false
                artworkPrefetchTask?.cancel()
            }
            .onChange(of: router.pendingReveal) { _ in
                if isVisible { captureRouterReveal(proxy: proxy) }
            }
            .onChange(of: query) { _ in
                if !temporaryRevealActive { updateDisplayed() }
            }
            .onChange(of: sort) { _ in updateDisplayed() }
            .onChange(of: activeFilter) { _ in
                if !temporaryRevealActive { updateDisplayed() }
            }
            .onChange(of: library.tracks) { _ in updateDisplayed() }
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
            .onReceive(player.$offlineTracks) { tracks in
                // @Published emits before the property itself changes.
                if effectiveFilter == .offline { updateDisplayed(offlineSnapshot: tracks) }
            }
            .onReceive(player.$current) { _ in if stationLoading { cancelStation() } }
            .onReceive(player.$errorMessage) { msg in if playerError != msg { playerError = msg } }
            .onChange(of: library.serverURL) { newServer in
                handleServerChange(to: newServer)
            }
            .refreshable { await library.refresh() }
            .modifier(LibraryToolbarModifier(
                isSelecting: isSelecting,
                isAllSelected: selectedIDs.count == displayed.count && !displayed.isEmpty,
                isDisplayedEmpty: displayed.isEmpty,
                isSyncRunning: isSyncRunning,
                onToggleSelectAll: { toggleSelectAll() },
                onExitSelection: {
                    lightHaptic()
                    exitSelectionMode()
                },
                leadingMenu: { libraryActionsMenu },
                trailingMenu: { librarySortMenu }
            ))
            .sheet(isPresented: $showRecommendations) {
                RecommendationsScreen(library: library, player: player)
                    .id(library.serverURL)
            }
            .sheet(isPresented: $showHistory) { NavigationView { HistoryScreen(store: library) }.navigationViewStyle(.stack) }
            .sheet(isPresented: $showKaraoke) { NavigationView { KaraokeScreen() }.navigationViewStyle(.stack) }
            .sheet(isPresented: $showEqualizer) { NavigationView { EqualizerScreen(player: player, library: library) }.navigationViewStyle(.stack) }
            .sheet(item: $artistTrack) { track in NavigationView { ArtistScreen(track: track, library: library, player: player) }.navigationViewStyle(.stack) }
            .alert("Не удалось запустить станцию", isPresented: Binding(get: { stationError != nil }, set: { if !$0 { stationError = nil } })) {
                Button("OK", role: .cancel) { stationError = nil }
            } message: { Text(stationError ?? "") }
            .alert(
                pendingDeleteTracks.count > 1
                    ? "Удалить из архива (\(pendingDeleteTracks.count))?"
                    : "Удалить из архива?",
                isPresented: Binding(get: { !pendingDeleteTracks.isEmpty }, set: { if !$0 { pendingDeleteTracks = [] } })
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
        isSelecting = false
        selectedIDs.removeAll()
        startingSync = false
        wasSyncRunning = false
        trackedRunID = nil
        artistTrack = nil
        visibleTracker.clear()
        pinnedIDs = LibraryPins.load(for: newServer)
        updateDisplayed()
    }

    @ViewBuilder
    private var bannerSections: some View {
        if temporaryRevealActive {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "eye")
                        .foregroundColor(accent)
                    Text("Временный просмотр всей медиатеки")
                        .font(.footnote)
                    Spacer(minLength: 8)
                    Button("Вернуться к выдаче") {
                        restoreSavedView()
                    }
                    .font(.footnote.weight(.semibold))
                    .tint(accent)
                }
            }
        }

        if let prompt = revealPrompt {
            Section {
                revealPromptBanner(prompt)
            }
        }

        if batchDeleteRunning {
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Удаляем треки из архива…")
                        .font(.footnote)
                    Spacer()
                }
            }
        }

        if let report = batchDeleteReport {
            Section {
                batchDeleteReportView(report)
            }
        }

        if stationLoading {
            Section {
                HStack {
                    ProgressView()
                    Text("Создаём станцию…")
                    Spacer()
                    Button("Отмена") {
                        lightHaptic()
                        cancelStation()
                    }
                }
                .font(.footnote)
            }
        }

        if let error = library.errorMessage, !error.isEmpty, !library.tracks.isEmpty {
            Section {
                HStack(spacing: 10) {
                    Label(error, systemImage: "wifi.exclamationmark")
                        .foregroundColor(.secondary)
                        .font(.footnote)
                    Spacer(minLength: 8)
                    Button("Повторить") {
                        lightHaptic()
                        Task { await library.refresh() }
                    }
                    .font(.footnote.weight(.semibold))
                    .tint(accent)
                }
            }
        }

        if let error = playerError, !error.isEmpty {
            Section {
                HStack(spacing: 10) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundColor(.secondary)
                        .font(.footnote)
                    Spacer(minLength: 8)
                    if let current = player.current {
                        Button("Повторить") {
                            lightHaptic()
                            player.activate(current, within: displayed, using: library)
                        }
                        .font(.footnote.weight(.semibold))
                        .tint(accent)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var tracksSection: some View {
        Section {
            if library.isLoading && displayed.isEmpty && library.tracks.isEmpty {
                HStack { Spacer(); ProgressView("Загружаем медиатеку…"); Spacer() }.padding(.vertical, 30)
            } else if displayed.isEmpty && !isFiltering {
                emptyStateView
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
                lightHaptic()
                cancelStation()
                player.activate(track, within: displayed, using: library)
            }
        } label: {
            LibraryTrackRowHost(
                item: item,
                player: player,
                rowState: player.rowState,
                isPinned: isPinned,
                isSelecting: isSelecting,
                isSelected: isSelected
            )
        }
        .id(item.id)
        .buttonStyle(.plain)
        .listRowBackground(isHighlighted ? accent.opacity(0.18) : nil)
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
                    lightHaptic()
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
                    lightHaptic()
                    startStation(track)
                } label: {
                    Label("Станция", systemImage: "dot.radiowaves.left.and.right")
                }
                .tint(accent)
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
            Button { showRecommendations = true } label: {
                Label("Для вас", systemImage: "sparkles")
            }
            Button { triggerSync() } label: {
                Label("Синхронизировать", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(startingSync || isSyncRunning)
            Button { showHistory = true } label: {
                Label("История синхронизаций", systemImage: "clock.arrow.circlepath")
            }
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

    @ViewBuilder
    private func revealPromptBanner(_ prompt: RevealPrompt) -> some View {
        switch prompt {
        case let .filteredOut(track):
            VStack(alignment: .leading, spacing: 10) {
                Text("«\(track.title)» скрыт текущим фильтром или поиском.")
                    .font(.subheadline)
                HStack(spacing: 12) {
                    Button("Показать временно") {
                        showTemporarily(track)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(accent)
                    Button("Закрыть") {
                        revealPrompt = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.vertical, 4)

        case let .notInArchive(track):
            let state = library.archiveState(track)
            VStack(alignment: .leading, spacing: 10) {
                Text("«\(track.title)» отсутствует в архиве.")
                    .font(.subheadline)
                HStack(spacing: 12) {
                    switch state {
                    case .saving:
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Сохраняем…").font(.footnote).foregroundColor(.secondary)
                        }
                    case .saved:
                        Label("В архиве", systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(accent)
                    case .failed:
                        Button("Повторить") {
                            lightHaptic()
                            Task { await library.save(track) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(accent)
                    case .idle:
                        Button("Добавить в архив") {
                            lightHaptic()
                            Task { await library.save(track) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(accent)
                    }
                    Button("Закрыть") {
                        revealPrompt = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func batchDeleteReportView(_ report: BatchDeleteReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                report.succeeded > 0
                    ? "Удалено: \(report.succeeded). Не удалось удалить: \(report.failed.count)."
                    : "Не удалось удалить треки: \(report.failed.count).",
                systemImage: "exclamationmark.triangle"
            )
            .font(.subheadline.weight(.medium))
            .foregroundColor(.primary)

            let preview = report.failed.prefix(3).map(\.title).joined(separator: ", ")
            let suffix = report.failed.count > 3 ? " и ещё \(report.failed.count - 3)" : ""
            Text(preview + suffix)
                .font(.caption)
                .foregroundColor(.secondary)

            HStack(spacing: 12) {
                Button("Повторить (\(report.failed.count))") {
                    runBatchDelete(report.failed)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(accent)
                .disabled(isSyncRunning || batchDeleteRunning)

                Button("Скрыть") {
                    batchDeleteReport = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var selectionActionBar: some View {
        let targets = selectedTracks
        let downloadableCount = targets.filter { !player.isOffline($0) && !player.downloadingIDs.contains($0.id) }.count
        let offlineCount = targets.filter { player.isOffline($0) }.count
        let allPinned = !targets.isEmpty && targets.allSatisfy { pinnedSet.contains($0.id) }

        VStack(spacing: 6) {
            if isSyncRunning {
                Text("Удаление из архива недоступно во время синхронизации")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 8) {
                Button {
                    startBatchDownload(targets)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "arrow.down.circle")
                            .font(.body)
                        Text("Скачать")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(downloadableCount == 0)
                .accessibilityLabel("Сохранить выбранные на устройство")

                Button {
                    requestBatchOfflineRemoval(targets)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "minus.circle")
                            .font(.body)
                        Text("С устройства")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(offlineCount == 0)
                .accessibilityLabel("Убрать выбранные с устройства")

                Button {
                    applyBatchPin(targets)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: allPinned ? "pin.slash" : "pin")
                            .font(.body)
                        Text(allPinned ? "Открепить" : "Закрепить")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(targets.isEmpty)
                .accessibilityLabel(allPinned ? "Открепить выбранные" : "Закрепить выбранные вверху")

                Button(role: .destructive) {
                    lightHaptic()
                    pendingDeleteTracks = targets
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "trash")
                            .font(.body)
                        Text("Из архива")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(targets.isEmpty || isSyncRunning || batchDeleteRunning)
                .accessibilityLabel("Удалить выбранные из архива")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial)
        .overlay(Divider(), alignment: .top)
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if !effectiveQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            EmptyLibraryView(
                icon: "magnifyingglass",
                title: "Ничего не найдено",
                message: "Попробуйте изменить запрос или сбросить фильтры.",
                primaryTitle: "Сбросить фильтр",
                primaryDisabled: false,
                primaryAction: { resetFilters() }
            )
        } else if effectiveFilter == .offline && !library.tracks.isEmpty {
            EmptyLibraryView(
                icon: "arrow.down.circle",
                title: "Здесь будут ваши загрузки",
                message: "Сохраните трек на устройство через меню рядом с ним.",
                primaryTitle: "Показать все треки",
                primaryDisabled: false,
                primaryAction: { resetFilters() }
            )
        } else if effectiveFilter == .pinned && !library.tracks.isEmpty {
            EmptyLibraryView(
                icon: "pin",
                title: "Нет закреплённых треков",
                message: "Закрепляйте треки вверху списка через меню строки или режим выбора.",
                primaryTitle: "Показать все треки",
                primaryDisabled: false,
                primaryAction: { resetFilters() }
            )
        } else if let error = library.errorMessage, !error.isEmpty {
            EmptyLibraryView(
                icon: "wifi.exclamationmark",
                title: "Не удалось загрузить медиатеку",
                message: error,
                primaryTitle: "Повторить",
                primaryDisabled: library.isLoading,
                primaryAction: {
                    lightHaptic()
                    Task { await library.refresh() }
                },
                secondaryTitle: "Настройки подключения",
                secondaryAction: {
                    lightHaptic()
                    router.showSettings()
                }
            )
        } else if !hasConfiguredProfile {
            EmptyLibraryView(
                icon: "person.crop.circle.badge.plus",
                title: "Подключите профиль",
                message: "Укажите адрес сервера в настройках приложения. Профиль SoundCloud подключается на сервере.",
                primaryTitle: "Открыть настройки",
                primaryDisabled: false,
                primaryAction: {
                    lightHaptic()
                    router.showSettings()
                },
                secondaryTitle: library.status == nil ? "Повторить" : nil,
                secondaryAction: library.status == nil ? {
                    lightHaptic()
                    Task { await library.refresh() }
                } : nil
            )
        } else if isSyncRunning {
            EmptyLibraryView(
                icon: "arrow.triangle.2.circlepath",
                title: "Идёт синхронизация",
                message: "Треки появятся здесь по завершении загрузки на сервере.",
                primaryTitle: "История синхронизаций",
                primaryDisabled: false,
                primaryAction: {
                    lightHaptic()
                    showHistory = true
                }
            )
        } else {
            EmptyLibraryView(
                icon: "music.note.list",
                title: "Медиатека пока пуста",
                message: "Профиль подключён. Запустите синхронизацию, чтобы загрузить коллекцию.",
                primaryTitle: startingSync ? "Запускаем…" : "Синхронизировать",
                primaryDisabled: startingSync || isSyncRunning,
                primaryAction: { triggerSync() }
            )
        }
    }
}

private struct EmptyLibraryView: View {
    let icon: String
    let title: String
    let message: String
    let primaryTitle: String
    let primaryDisabled: Bool
    let primaryAction: () -> Void
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 31, weight: .light))
                .foregroundColor(accent)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 8) {
                Button(primaryTitle, action: primaryAction)
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .disabled(primaryDisabled)
                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                        .buttonStyle(.bordered)
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 24)
    }
}

/// Mounted lazily ONLY for visible list rows so row-indicator changes update ~12
/// cells on screen instead of re-evaluating 1,500 ForEach elements.
private struct LibraryTrackRowHost: View {
    let item: LibraryRowItem
    let player: PlayerStore
    @ObservedObject var rowState: PlaybackRowState
    let isPinned: Bool
    let isSelecting: Bool
    let isSelected: Bool

    var body: some View {
        let track = item.track
        let isCurrent = rowState.currentID == track.id
        let phase: PlaybackPhase = isCurrent ? rowState.phase : .idle
        TrackRowCell(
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
            artworkRemote: item.remoteArtwork
        ).equatable()
    }
}

/// Pure value-type list cell so SwiftUI skips diffing unchanged rows during 120 Hz scrolling.
struct TrackRowCell: View, Equatable {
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
        HStack(spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(isSelected ? accent : .secondary)
                    .accessibilityHidden(true)
            }
            DirectTrackArtwork(trackID: trackID, local: artworkLocal, remote: artworkRemote)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .foregroundColor(isCurrent ? accent : .primary)
                HStack(spacing: 5) {
                    Text(artist).lineLimit(1)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundColor(accent)
                            .accessibilityHidden(true)
                    }
                    if isOffline {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption2)
                            .accessibilityHidden(true)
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
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                if isDownloading {
                    ProgressView()
                        .accessibilityHidden(true)
                }
                trailingStatus
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityStatus)
        .accessibilityAddTraits(isSelecting && isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var trailingStatus: some View {
        if isCurrent {
            switch phase {
            case .loading:
                DelayedLoadingSpinner(fallbackDuration: duration)
            case .playing:
                Image(systemName: "waveform")
                    .foregroundColor(accent)
                    .accessibilityHidden(true)
            case .paused:
                Image(systemName: "pause.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(accent)
                    .accessibilityHidden(true)
            case .failed:
                HStack(spacing: 3) {
                    Image(systemName: "arrow.clockwise")
                    Text("Повторить")
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(accent)
                .accessibilityHidden(true)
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

struct TrackRow: View {
    let track: Track
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore

    var body: some View {
        let urls = ArtworkLoader.urls(for: track, library: library, player: player)
        let isCurrent = player.current?.id == track.id
        let phase: PlaybackPhase = isCurrent ? player.phase : .idle
        TrackRowCell(
            trackID: track.id,
            title: track.title,
            artist: track.artist,
            duration: track.duration,
            isCurrent: isCurrent,
            phase: phase,
            errorMessage: phase == .failed ? player.errorMessage : nil,
            isOffline: player.isOffline(track),
            isDownloading: player.downloadingIDs.contains(track.id),
            isPinned: false,
            isSelecting: false,
            isSelected: false,
            artworkLocal: urls.local,
            artworkRemote: urls.remote
        ).equatable()
    }
}

struct TrackActions: View {
    let track: Track
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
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
            case .playing:
                return ("Пауза", "pause")
            case .loading:
                return ("Остановить загрузку", "stop.circle")
            case .paused:
                return ("Продолжить", "play")
            case .failed:
                return ("Повторить", "arrow.clockwise")
            case .idle:
                return ("Воспроизвести", "play")
            }
        }()
        Button {
            lightHaptic()
            player.activate(track, within: queue, using: library)
        } label: {
            Label(primary.title, systemImage: primary.icon)
        }

        Button {
            lightHaptic()
            player.playNext(track, using: library)
        } label: {
            Label("Воспроизвести следующим", systemImage: "text.insert")
        }

        if let station {
            Button {
                lightHaptic()
                station()
            } label: {
                Label("Станция", systemImage: "dot.radiowaves.left.and.right")
            }
        }

        if let artist {
            Button {
                lightHaptic()
                artist()
            } label: {
                Label("Исполнитель", systemImage: "person.crop.circle")
            }
        }

        if let togglePin {
            Button {
                lightHaptic()
                togglePin()
            } label: {
                Label(isPinned ? "Открепить" : "Закрепить вверху", systemImage: isPinned ? "pin.slash" : "pin")
            }
        }

        if player.isOffline(track) {
            if player.isAutomatic(track) {
                Button {
                    lightHaptic()
                    player.pin(track)
                } label: {
                    Label("Хранить постоянно", systemImage: "checkmark.circle")
                }
            }
            Button {
                lightHaptic()
                player.requestRemoval(track)
            } label: {
                Label("Убрать с устройства", systemImage: "minus.circle")
            }
        } else if player.downloadingIDs.contains(track.id) {
            Button {
                lightHaptic()
                player.cancelDownload(track)
            } label: {
                Label("Отменить загрузку", systemImage: "xmark.circle")
            }
        } else {
            Button {
                lightHaptic()
                Task { await player.download(track, using: library) }
            } label: {
                Label("Сохранить на устройство", systemImage: "arrow.down.circle")
            }
        }

        if let delete {
            Button(role: .destructive) {
                lightHaptic()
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
                    lightHaptic()
                    Task { await library.save(track) }
                } label: {
                    Label("Повторить добавление в архив", systemImage: "arrow.clockwise")
                }
            case .idle:
                Button {
                    lightHaptic()
                    Task { await library.save(track) }
                } label: {
                    Label("Добавить в архив", systemImage: "plus")
                }
            }
        }
    }
}
