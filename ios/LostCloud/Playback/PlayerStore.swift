import AVFoundation
import Combine
import Foundation
import MediaPlayer
import UIKit

@MainActor
final class PlayerStore: ObservableObject {
    typealias RepeatMode = PlaybackRepeatMode

    let presence = PlaybackPresence()
    let rowState = PlaybackRowState()
    let clock = PlaybackClock()
    let sleepTimer = SleepTimerController()
    let offline: OfflineAudioStore
    let sessionStore = PlaybackSessionStore()
    let feedback = AppFeedback()

    @Published private(set) var current: Track? {
        didSet {
            let has = current != nil
            if presence.hasCurrent != has { presence.hasCurrent = has }
            let id = current?.id
            if rowState.currentID != id { rowState.currentID = id }
            let activeServer = has ? serverURL : nil
            if rowState.currentServer != activeServer { rowState.currentServer = activeServer }
        }
    }
    @Published var phase: PlaybackPhase = .idle {
        didSet {
            if rowState.phase != phase { rowState.phase = phase }
            let nowPlaying = (phase == .playing)
            if isPlaying != nowPlaying { isPlaying = nowPlaying }
            if phase != oldValue {
                updateLoadingIndicatorSchedule()
            }
        }
    }
    @Published var showsLoadingIndicator = false {
        didSet {
            if rowState.showsLoadingIndicator != showsLoadingIndicator {
                rowState.showsLoadingIndicator = showsLoadingIndicator
            }
        }
    }
    @Published private(set) var isPlaying = false {
        didSet {
            if rowState.isPlaying != isPlaying { rowState.isPlaying = isPlaying }
        }
    }
    var elapsed: Double = 0 {
        didSet {
            if elapsed == 0 || abs(clock.elapsed - elapsed) >= 0.20 {
                clock.elapsed = elapsed
            }
        }
    }
    @Published var duration: Double = 0
    @Published private(set) var queue: [Track] = []
    @Published private(set) var manualQueueEntries: [QueueEntry<Track>] = []
    @Published private(set) var upcomingSourceEntries: [QueueEntry<Track>] = []
    @Published private(set) var historyEntries: [QueueEntry<Track>] = []
    @Published private(set) var isShowingNextCycleInUpcoming = false

    @Published var shuffle = false {
        didSet {
            guard !isRestoring, shuffle != oldValue else { return }
            queueState.setShuffle(shuffle)
            handleQueueStructureMutation()
        }
    }
    @Published var repeatMode: RepeatMode = .off {
        didSet {
            guard !isRestoring, repeatMode != oldValue else { return }
            queueState.setRepeatMode(repeatMode)
            handleQueueStructureMutation()
        }
    }
    @Published var fadeCurves = FadeCurves.load() {
        didSet {
            if let data = try? JSONEncoder().encode(fadeCurves) {
                UserDefaults.standard.set(data, forKey: FadeCurves.key)
            }
        }
    }
    @Published var crossfadeSeconds: Double {
        didSet {
            let clamped = PlaybackSettings.clampCrossfade(crossfadeSeconds)
            if crossfadeSeconds != clamped {
                crossfadeSeconds = clamped
                return
            }
            guard clamped != oldValue else { return }
            UserDefaults.standard.set(clamped, forKey: PlaybackSettings.crossfadeKey)
            if let activeDeck { scheduleFadeBoundary(for: activeDeck) }
        }
    }
    var preloadEnabled: Bool { preloadCount > 0 }
    @Published var preloadCount: Int {
        didSet {
            guard preloadCount != oldValue else { return }
            UserDefaults.standard.set(preloadCount, forKey: PlaybackSettings.preloadCountKey)
            if preloadEnabled {
                refreshLookahead()
            } else {
                preloadTask?.cancel()
                preloadTask = nil
                if let standby = standbyDeck, !isOffline(standby.track) {
                    standby.teardown()
                    standbyDeck = nil
                }
                prunePreloadStreams(keeping: [])
            }
        }
    }
    @Published var errorMessage: String?

    // Cached O(1) swipe neighbors refreshed whenever queue structure changes.
    private(set) var nextSwipeTrack: Track?
    private(set) var previousSwipeTrack: Track?

    // MARK: - Scoped Forwarding Accessors

    var sleepTimerOption: SleepTimerOption { sleepTimer.option }
    var sleepTimerLabel: String? { sleepTimer.label }
    var isSleepTimerActive: Bool { sleepTimer.isActive }
    var offlineIDs: Set<String> { offline.offlineIDs }
    var offlineTracks: [Track] { offline.offlineTracks }
    var downloadingIDs: Set<String> { offline.downloadingIDs }
    var automaticBytes: Int64 { offline.automaticBytes }

    /// Exact playback clock for display; reading it does not publish or persist updates.
    var displayPosition: Double {
        guard pendingSeek == nil, let deck = activeDeck, deck.player.currentItem != nil else { return elapsed }
        let value = deck.player.currentTime().seconds
        return value.isFinite ? max(0, value) : elapsed
    }

    // MARK: - Internal Engine State (shared across PlayerStore extensions)

    var activeDeck: PlaybackDeck?
    var standbyDeck: PlaybackDeck?
    var outgoingDeck: PlaybackDeck?
    private(set) var equalizerNeedsTap = false

    var fadeTimer: DispatchSourceTimer?
    var fadeStartedAt: TimeInterval = 0
    var fadeDuration: Double = 0
    var outgoingStartVolume: Float = 1.0
    var fadeIsCrossfade = false

    var loadingIndicatorTask: Task<Void, Never>?
    var loadingIndicatorGeneration: UUID?
    var preloadTask: Task<Void, Never>?
    var deferredStartTask: Task<Void, Never>?
    var lastTrackStartWall: TimeInterval = 0
    var recovery = PlaybackRecovery()
    var nowPlayingWorkItem: DispatchWorkItem?
    var preloadStreams: [String: AudioStream] = [:]
    var preloadWaiters: [String: [UUID: CheckedContinuation<Void, Never>]] = [:]
    var preloadFailedIDs: Set<String> = []

    var audioEndpoint: URL?
    var serverURL: URL?
    var queueState = PlaybackQueueState<Track>()
    var intent: PlaybackIntent = .paused
    var wantsPlayback: Bool { intent == .play }
    var reachedEnd = false
    var itemGeneration = UUID()
    var pendingSeek: PlaybackSeek?
    var artwork: MPMediaItemArtwork?
    var artworkTask: Task<Void, Never>?
    var restoredPosition: Double?
    var lastSavedSecond = -1
    var isRestoring = false

    var notifications: [NSObjectProtocol] = []
    var remoteTargets: [(MPRemoteCommand, Any)] = []
    weak var library: LibraryStore?
    var librarySubscription: AnyCancellable?
    var savingRemoteTrackIDs: Set<String> = []

    // MARK: - Lifecycle

    init(server: URL) {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: PlaybackSettings.crossfadeKey) != nil {
            crossfadeSeconds = PlaybackSettings.clampCrossfade(defaults.double(forKey: PlaybackSettings.crossfadeKey))
        } else {
            crossfadeSeconds = PlaybackSettings.defaultCrossfade
        }
        preloadCount = PlaybackSettings.savedPreloadCount(in: defaults)
        offline = OfflineAudioStore(server: server)
        serverURL = server

        bindSubControllers()
        applySavedEqualizer()
        installNotifications()
        installRemoteCommands()
    }

    deinit {
        loadingIndicatorTask?.cancel()
        artworkTask?.cancel()
        preloadTask?.cancel()
        deferredStartTask?.cancel()
        nowPlayingWorkItem?.cancel()
        fadeTimer?.cancel()
        for waiters in preloadWaiters.values {
            for continuation in waiters.values {
                continuation.resume()
            }
        }
        activeDeck?.teardown()
        standbyDeck?.teardown()
        outgoingDeck?.teardown()
        for observer in notifications { NotificationCenter.default.removeObserver(observer) }
        for (command, target) in remoteTargets { command.removeTarget(target) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func bindSubControllers() {
        sleepTimer.onVolumeChange = { [weak self] gain in
            guard let self, self.fadeTimer == nil, self.wantsPlayback else { return }
            self.activeDeck?.player.volume = gain
        }
        sleepTimer.onExpire = { [weak self] in
            guard let self else { return }
            self.stopOutgoingFade(restoreActiveVolume: false)
            self.pause()
            self.activeDeck?.player.volume = 1.0
            if let activeDeck = self.activeDeck {
                self.scheduleFadeBoundary(for: activeDeck)
            }
        }
        sleepTimer.onOptionChange = { [weak self] in
            guard let self else { return }
            if let activeDeck = self.activeDeck {
                self.scheduleFadeBoundary(for: activeDeck)
            }
            self.refreshLookahead()
        }

        offline.onStateSync = { [weak self] offlineIDs, downloadingIDs in
            guard let self else { return }
            if self.rowState.offlineIDs != offlineIDs { self.rowState.offlineIDs = offlineIDs }
            if self.rowState.downloadingIDs != downloadingIDs { self.rowState.downloadingIDs = downloadingIDs }
        }
        offline.onTrackBecameOffline = { [weak self] trackID in
            self?.offlineDidBecomeAvailable(trackID: trackID)
        }
        offline.onTrackRemoved = { [weak self] trackID in
            guard let self else { return }
            if self.preloadStreams.removeValue(forKey: trackID) != nil {
                self.resumePreloadWaiters(for: trackID)
            }
            if self.standbyDeck?.track.id == trackID {
                self.standbyDeck?.teardown()
                self.standbyDeck = nil
            }
        }
        offline.onError = { [weak self] message in
            self?.errorMessage = message
        }
        offline.protectedTrackIDs = { [weak self] in
            guard let self else { return [] }
            return Set([self.current?.id, self.standbyDeck?.track.id].compactMap { $0 })
        }
    }

    func switchServer(to server: URL) {
        guard serverURL != server else { return }
        feedback.undoRemoval()
        feedback.dismiss()
        sleepTimer.clear(restoreVolume: false)
        pause()
        stopOutgoingFade(restoreActiveVolume: false)
        itemGeneration = UUID()
        pendingSeek = nil
        restoredPosition = nil
        loadingIndicatorTask?.cancel()
        loadingIndicatorTask = nil
        loadingIndicatorGeneration = nil
        showsLoadingIndicator = false
        artworkTask?.cancel()
        preloadTask?.cancel()
        preloadTask = nil
        deferredStartTask?.cancel()
        deferredStartTask = nil
        sessionStore.cancelPending()
        nowPlayingWorkItem?.cancel()
        nowPlayingWorkItem = nil
        prunePreloadStreams(keeping: [])
        preloadFailedIDs.removeAll()
        activeDeck?.teardown()
        activeDeck = nil
        standbyDeck?.teardown()
        standbyDeck = nil
        savingRemoteTrackIDs.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        queueState.clear()
        artwork = nil
        errorMessage = nil
        duration = 0
        elapsed = 0
        reachedEnd = false
        serverURL = server
        audioEndpoint = nil
        syncQueueOutputs()
        phase = .idle
        offline.reset(for: server)
        updateNowPlaying()
    }

    // MARK: - Equalizer DSP Control

    func applyEqualizer(enabled: Bool, gains: [Int]) {
        let needsTap = enabled && gains.count == 5 && gains.contains { $0 != 0 }
        if needsTap {
            LCSetEqualizer(Int32(gains[0]), Int32(gains[1]), Int32(gains[2]), Int32(gains[3]), Int32(gains[4]))
        } else {
            LCSetEqualizer(0, 0, 0, 0, 0)
        }
        guard equalizerNeedsTap != needsTap else { return }
        equalizerNeedsTap = needsTap
        for deck in [activeDeck, standbyDeck, outgoingDeck].compactMap({ $0 }) {
            updateEqualizerTap(on: deck)
        }
    }

    func applySavedEqualizer() {
        let defaults = UserDefaults.standard
        let enabled = defaults.bool(forKey: EqualizerSettings.enabledKey)
        let gains = EqualizerSettings.decode(defaults.string(forKey: EqualizerSettings.gainsKey) ?? "") ?? [0, 0, 0, 0, 0]
        applyEqualizer(enabled: enabled, gains: gains)
    }

    // MARK: - Unified Playback Actions

    func activate(_ track: Track, within tracks: [Track], using store: LibraryStore) {
        if serverURL == store.serverURL, current?.id == track.id {
            if audioEndpoint == nil {
                audioEndpoint = store.url("/api/audio")
            }
            activateCurrent()
            return
        }
        play(track, within: tracks, using: store)
    }

    func activateCurrent() {
        guard current != nil else { return }
        switch phase {
        case .loading, .playing: pause()
        case .paused, .idle: resume(.manual)
        case .failed: retryCurrent()
        }
    }

    func retryCurrent() {
        guard queueState.current != nil, audioEndpoint != nil else { return }
        let position = (elapsed > 0 && !reachedEnd) ? elapsed : nil
        errorMessage = nil
        startCurrentEntry(allowStandbyPromotion: false, autoplay: true, seekPosition: position)
    }

    func play(_ track: Track, within tracks: [Track], using store: LibraryStore) {
        switchServer(to: store.serverURL)
        audioEndpoint = store.url("/api/audio")
        serverURL = store.serverURL
        preloadFailedIDs.removeAll()
        var newQueue = tracks
        let index: Int
        if let found = newQueue.firstIndex(where: { $0.id == track.id }) {
            index = found
            newQueue[found] = track
        } else {
            newQueue.insert(track, at: 0)
            index = 0
        }
        queueState.setQueue(items: newQueue, startIndex: index, shuffle: shuffle, repeatMode: repeatMode)
        syncQueueOutputs()
        startCurrentEntry(allowStandbyPromotion: true, autoplay: true)
    }

    func playNext(_ track: Track, using store: LibraryStore) {
        if serverURL != store.serverURL {
            switchServer(to: store.serverURL)
        }
        audioEndpoint = store.url("/api/audio")
        serverURL = store.serverURL
        let startedFromEmpty = queueState.playNext(track)
        syncQueueOutputs()
        if startedFromEmpty {
            preloadFailedIDs.removeAll()
            startCurrentEntry(allowStandbyPromotion: false, autoplay: true)
        } else {
            handleQueueStructureMutation()
        }
    }

    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimer.set(option, hasCurrentTrack: current != nil)
    }

    // MARK: - Queue Editing & Direct Navigation

    func jumpToQueueEntry(_ entryID: UUID) {
        if queueState.current?.entryID == entryID {
            activateCurrent()
            return
        }
        guard queueState.jumpToEntry(id: entryID) != nil else { return }
        syncQueueOutputs()
        startCurrentEntry(allowStandbyPromotion: true, autoplay: true)
    }

    func moveManualQueue(fromOffsets source: IndexSet, toOffset destination: Int) {
        mutateQueue { $0.moveManual(fromOffsets: source, toOffset: destination) }
    }

    func removeManualQueue(atOffsets offsets: IndexSet) {
        mutateQueue { $0.removeManual(atOffsets: offsets) }
    }

    func removeManualQueue(entryID: UUID) {
        mutateQueue { $0.removeManual(entryID: entryID) }
    }

    func clearManualQueue() {
        mutateQueue { $0.clearManual() }
    }

    func moveUpcomingSource(fromOffsets source: IndexSet, toOffset destination: Int) {
        mutateQueue { $0.moveUpcomingSource(fromOffsets: source, toOffset: destination) }
    }

    func removeUpcomingSource(atOffsets offsets: IndexSet) {
        mutateQueue { $0.removeUpcomingSource(atOffsets: offsets) }
    }

    func removeUpcomingSource(entryID: UUID) {
        mutateQueue { $0.removeUpcomingSource(entryID: entryID) }
    }

    private func mutateQueue(_ body: (inout PlaybackQueueState<Track>) -> Void) {
        let beforeVersion = queueState.version
        body(&queueState)
        guard queueState.version != beforeVersion else { return }
        handleQueueStructureMutation()
    }

    func handleQueueStructureMutation() {
        syncQueueOutputs()
        refreshLookahead()
        if let activeDeck { scheduleFadeBoundary(for: activeDeck) }
        persistPlayback()
        persistQueueSnapshot()
        scheduleNowPlayingUpdate()
    }

    func syncQueueOutputs() {
        let nextCurrent = queueState.current?.item
        if current != nextCurrent { current = nextCurrent }

        let nextQueue = queueState.sourceEntries.map(\.item)
        if queue != nextQueue { queue = nextQueue }

        let nextManual = queueState.manualQueue
        if manualQueueEntries != nextManual { manualQueueEntries = nextManual }

        let nextUpcoming = queueState.upcomingSourceEntries
        if upcomingSourceEntries != nextUpcoming { upcomingSourceEntries = nextUpcoming }

        let nextHistory = queueState.history
        if historyEntries != nextHistory { historyEntries = nextHistory }

        let showingNext = queueState.isShowingNextCycleInUpcoming
        if isShowingNextCycleInUpcoming != showingNext { isShowingNextCycleInUpcoming = showingNext }

        nextSwipeTrack = queueState.peekManualForward()?.item
        previousSwipeTrack = queueState.peekPrevious()?.item
    }

    // MARK: - Transport Controls

    func toggle() {
        if phase == .failed {
            retryCurrent()
            return
        }
        if wantsPlayback {
            pause()
        } else {
            resume(.manual)
        }
    }

    func next() {
        advance(automatically: false, autoplay: isPlaying || wantsPlayback)
    }

    func previous() {
        guard current != nil else { return }
        if elapsed > 3 {
            seek(0)
            return
        }
        if queueState.stepBackward() != nil {
            let shouldAutoplay = isPlaying || wantsPlayback
            syncQueueOutputs()
            startCurrentEntry(allowStandbyPromotion: true, autoplay: shouldAutoplay)
        } else {
            seek(0)
        }
    }

    func swipeNeighbor(forward: Bool) -> Track? {
        guard current != nil else { return nil }
        return forward ? nextSwipeTrack : previousSwipeTrack
    }

    func swipeToNeighbor(forward: Bool) {
        guard swipeNeighbor(forward: forward) != nil else { return }
        let wasPlaying = isPlaying || wantsPlayback
        if forward {
            advance(automatically: false, autoplay: wasPlaying)
        } else if queueState.stepBackward() != nil {
            syncQueueOutputs()
            startCurrentEntry(allowStandbyPromotion: true, autoplay: wasPlaying)
        }
    }

    func seek(_ seconds: Double) {
        guard (activeDeck?.player.currentItem != nil || restoredPosition != nil), seconds.isFinite else { return }
        stopOutgoingFade(restoreActiveVolume: true)
        let target = min(1_000_000_000, max(0, duration > 0 ? min(seconds, duration) : seconds))
        reachedEnd = duration > 0 && target >= duration
        elapsed = target
        persistPlayback()
        if restoredPosition != nil {
            restoredPosition = target
            updateNowPlaying()
            return
        }
        guard let deck = activeDeck else { return }
        // A newly restored item may still be loading. Hold the requested
        // position until the status observer can submit the seek.
        guard deck.player.currentItem?.status == .readyToPlay else {
            pendingSeek = .waitingForItem
            monitorPlayback(on: deck)
            updateNowPlaying()
            return
        }
        let token = UUID()
        let generation = itemGeneration
        pendingSeek = .seeking(token)
        monitorPlayback(on: deck)
        deck.player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak deck] finished in
            Task { @MainActor [weak self, weak deck] in
                guard let self, let deck, self.activeDeck === deck,
                      self.pendingSeek == .seeking(token), self.itemGeneration == generation else { return }
                self.pendingSeek = nil
                guard finished, deck.player.currentItem?.status == .readyToPlay else {
                    self.recoverPlayback(on: deck)
                    return
                }
                let position = deck.player.currentTime().seconds
                if position.isFinite { self.elapsed = max(0, position) }
                self.monitorPlayback(on: deck)
                self.updateNowPlaying()
            }
        }
        updateNowPlaying()
    }

    // MARK: - Restoration & Persistence

    func restore(using store: LibraryStore) {
        guard current == nil else { return }
        let server = store.serverURL
        switchServer(to: server)
        audioEndpoint = store.url("/api/audio")
        let checkpoint = sessionStore.checkpointData()
        if let preview = PlaybackQueueState<Track>.restore(
            sessionData: nil, checkpointData: checkpoint, server: server.absoluteString, resourceKey: \.id
        ) {
            installRestoredQueue(preview)
        }

        let generation = itemGeneration
        let version = queueState.version
        let initialPosition = elapsed
        sessionStore.loadRestoredSession(
            for: server, checkpointData: checkpoint, libraryTracks: store.tracks
        ) { [weak self] restored in
            guard !Task.isCancelled, let self, self.serverURL == server,
                  self.itemGeneration == generation, self.queueState.version == version else { return }
            // A resume or seek can race the file read. Only expand the matching
            // queue in that case, without rewinding or replacing a live deck.
            let interacted = self.activeDeck != nil || self.wantsPlayback || self.elapsed != initialPosition
            let matches = self.current?.id == restored.state.current?.item.id &&
                (restored.migratedFromLegacy || (restored.state.version == version &&
                    restored.state.current?.entryID == self.queueState.current?.entryID))
            guard !interacted || matches else { return }
            self.installRestoredQueue(restored, preserveTransport: matches)
            if restored.migration != .none {
                self.persistPlayback()
                self.persistQueueSnapshot()
            }
        }
    }

    private func installRestoredQueue(_ restored: RestoredQueueSession<Track>, preserveTransport: Bool = false) {
        guard let track = restored.state.current?.item else { return }
        let previous = current
        isRestoring = true
        queueState = restored.state
        shuffle = restored.state.shuffle
        repeatMode = restored.state.repeatMode
        syncQueueOutputs()
        isRestoring = false

        if preserveTransport, let activeDeck {
            scheduleFadeBoundary(for: activeDeck)
            refreshLookahead()
        } else {
            duration = Self.validDuration(track.duration) ?? 0
            if !preserveTransport { elapsed = max(0, restored.position) }
            reachedEnd = duration > 0 && elapsed >= duration
            if reachedEnd { elapsed = duration }
            restoredPosition = elapsed
            if !preserveTransport {
                itemGeneration = UUID()
                intent = .paused
                phase = .paused
            }
        }
        if !preserveTransport || previous != track { loadArtwork(for: track, generation: itemGeneration) }
        updateNowPlaying()
    }

    func persistQueueSnapshot(immediate: Bool = false) {
        guard !isRestoring, let server = serverURL, queueState.current != nil else { return }
        sessionStore.persistQueueSnapshot(
            server: server,
            makeSnapshot: { [weak self] in
                guard let self, self.serverURL == server else { return nil }
                let tracks = self.library?.serverURL == server ? self.library?.tracks : nil
                return PlaybackSessionStore.SnapshotInput(state: self.queueState, libraryTracks: tracks ?? [])
            },
            immediate: immediate
        )
    }

    func flushPendingSnapshotIfNeeded() {
        guard sessionStore.hasPendingSnapshot else { return }
        persistQueueSnapshot(immediate: true)
    }

    func persistPlayback() {
        guard let server = serverURL else { return }
        sessionStore.persistCheckpoint(queueState.makeCheckpoint(server: server.absoluteString, position: max(0, elapsed)))
    }

    // MARK: - Offline Audio & Share Facade

    func isOffline(_ track: Track) -> Bool { offline.isOffline(track) }
    func isAutomatic(_ track: Track) -> Bool { offline.isAutomatic(track) }
    func offlineArtworkURL(for track: Track) -> URL? { offline.offlineArtworkURL(for: track) }
    func pin(_ track: Track) { offline.pin(track) }
    func cancelDownload(_ track: Track) { offline.cancelDownload(track) }
    func removeOffline(_ track: Track) { offline.removeOffline(track) }

    func clearAutomatic() {
        offline.clearAutomatic(protecting: activeDeck?.track.id)
    }

    func download(_ track: Track, using store: LibraryStore) async {
        let server = store.serverURL
        switchServer(to: server)
        await offline.awaitIndexLoad()
        guard !Task.isCancelled, store.serverURL == server, serverURL == server else { return }
        if isOffline(track) { offline.pin(track); return }
        if await offline.requestPinWhileDownloading(track.id) { return }
        if offline.pinnedStreams[track.id] != nil { return }

        let candidates = [activeDeck, standbyDeck].compactMap { deck -> AudioStream? in
            guard let deck, deck.track.id == track.id else { return nil }
            return deck.stream
        }
        let stream = candidates.first(where: { $0.acceptsSave }) ?? preloadStreams[track.id]
        if let stream, stream.acceptsSave {
            offline.registerPinnedStream(stream, for: track.id)
            stream.warm()
            return
        }
        await offline.save(track, endpoint: store.url("/api/audio"), server: store.serverURL, received: nil, automaticOverride: false)
    }

    func shareAudioFile(_ track: Track, using store: LibraryStore) async throws -> URL {
        let local = offline.offlineAudioURL(for: track.id)
        let endpoint = store.url("/api/audio")
        return try await AudioShareExporter.export(track: track, localAudioURL: local, audioEndpoint: endpoint)
    }

    func artworkURLs(for track: Track) -> (local: URL?, remote: URL?) {
        let local = offlineArtworkURL(for: track)
        let currentArtwork = library?.track(withID: track.id)?.artworkURL ?? track.artworkURL
        let remote = (library?.serverURL ?? serverURL).flatMap {
            APIQueryBuilder.resolveRemoteURL(currentArtwork, relativeTo: $0)
        }
        return (local, remote)
    }

    static func validDuration(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    private func updateLoadingIndicatorSchedule() {
        loadingIndicatorTask?.cancel()
        loadingIndicatorTask = nil
        guard phase == .loading else {
            loadingIndicatorGeneration = nil
            if showsLoadingIndicator { showsLoadingIndicator = false }
            return
        }
        if showsLoadingIndicator { showsLoadingIndicator = false }
        let generation = itemGeneration
        loadingIndicatorGeneration = generation
        loadingIndicatorTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.itemGeneration == generation, self.phase == .loading else { return }
            self.showsLoadingIndicator = true
        }
    }
}
